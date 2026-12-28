import private/typeidentity
import std/sets
import std/isolation
import std/options
import std/locks
import std/syncio
import std/tables
import threading/channels
import std/atomics

import thetos/sharedptr
import isolateutils
import agents
import actors
import core

export sharedptr, isolation, channels
export actors
export isolateutils

const SigilTimerRepeat* = -1

binnyNamedTypesDeclaredIn(sigilsTypeSourceRoot & "threadBase.nim", ["MessageQueueFullError", "UnableToSubscribe"]):
  type
    MessageQueueFullError* = object of CatchableError
    UnableToSubscribe* = object of CatchableError

binnyNamedTypesDeclaredIn(sigilsTypeSourceRoot & "threadBase.nim", ["SigilThreadEvent", "SigilTimer", "SigilThreadAgent", "SigilThread"]):
  type
    SigilThreadEvent* = ref object of Agent

    SigilTimer* = ref object of SigilThreadEvent
      duration*: Duration
      count*: int = SigilTimerRepeat # -1 for repeat forever, N > 0 for N times


    BlockingKinds* {.pure.} = enum
      Blocking
      NonBlocking

    SigilThreadAgent* = ref object of Agent

    SigilThreadWakeCallback* = proc() {.closure, gcsafe, raises: [].}
      ## Thread-safe, nonblocking notification called after a scheduler enqueue.

    SigilThread* = object of RootObj
      threadId*: Atomic[int]

      signaledLock*: Lock
      signaled*: HashSet[WeakRef[AgentActor]]

      references*: Table[WeakRef[Agent], Agent]
      agent*: SigilThreadAgent
      exceptionHandler*: proc(e: ref Exception) {.gcsafe, nimcall.}
      when defined(sigilsDebug):
        debugName*: string
      running*: Atomic[bool]
      toCancel*: HashSet[SigilTimer]
      wakeCallbacks: seq[SigilThreadWakeCallback]
      hasWakeCallbacks: Atomic[bool]

    SigilThreadPtr* = ptr SigilThread

proc timeout*(timer: SigilTimer) {.signal.}

proc started*(tp: SigilThreadAgent) {.signal.}

proc getThreadId*(thread: SigilThread): int =
  addr(thread.threadId)[].load(moRelaxed)

proc repr*(obj: SigilThread): string =
  when defined(sigilsDebug):
    let dname = "name: " & obj.debugName & ", "
  else:
    let dname = ""

  result =
    fmt"SigilThread(id: {$getThreadId(obj)}, {dname}signaled: {$obj.signaled.len} agent: {$obj.agent.unsafeWeakRef} )"

proc `=destroy`*(thread: var SigilThread) =
  # SigilThread
  thread.running.store(false, moRelaxed)

proc notifyMessageEnqueued*(thread: SigilThreadPtr) {.inline, gcsafe, raises: [].} =
  ## Scheduler implementation hook called after publishing a destination-queue
  ## message. Registered callbacks run synchronously on the sending thread.
  if thread.hasWakeCallbacks.load(moAcquire):
    withLock thread.signaledLock:
      for index in 0 ..< thread.wakeCallbacks.len:
        thread.wakeCallbacks[index]()

proc addWakeCallback*(
    thread: SigilThreadPtr,
    callback: SigilThreadWakeCallback,
) =
  ## Retain a notification callback and wake it once immediately.
  ##
  ## The immediate call ensures that work queued before registration is not
  ## stranded. Callbacks subsequently run after every successful enqueue, on
  ## whichever thread performed that enqueue. They must return promptly, must
  ## not raise, and must synchronize any captured mutable state. A callback must
  ## not re-enter the same scheduler or mutate its wake-callback registrations.
  if thread.isNil:
    raise newException(ValueError, "Sigils thread must not be nil")
  if callback.isNil:
    raise newException(ValueError, "wake callback must not be nil")

  withLock thread.signaledLock:
    thread.wakeCallbacks.add(callback)
    thread.hasWakeCallbacks.store(true, moRelease)
    callback()

proc clearWakeCallbacks*(thread: SigilThreadPtr) =
  ## Remove all wake callbacks after any callback in progress has returned.
  ##
  ## Stop producers before clearing callbacks if later sends must continue to
  ## wake an external event queue.
  if thread.isNil:
    return
  withLock thread.signaledLock:
    thread.hasWakeCallbacks.store(false, moRelease)
    thread.wakeCallbacks.setLen(0)

proc signal*(thread: SigilThreadPtr, obj: WeakRef[AgentActor]) =
  withLock thread.signaledLock:
    thread.signaled.incl(obj)

method send*(
    thread: SigilThreadPtr, msg: sink ThreadSignal,
        blocking: BlockingKinds = Blocking
) {.base, gcsafe.} =
  raise newException(AssertionDefect, "this should never be called!")

method markReady*(
    thread: SigilThreadPtr, actor: WeakRef[AgentActor]
) {.base, gcsafe.} =
  thread.signal(actor)
  thread.send(ThreadSignal(kind: Trigger))

method recv*(
    thread: SigilThreadPtr, msg: var ThreadSignal, blocking: BlockingKinds
): bool {.base, gcsafe.} =
  raise newException(AssertionDefect, "this should never be called!")

method setTimer*(
    thread: SigilThreadPtr, timer: SigilTimer
) {.base, gcsafe.} =
  raise newException(AssertionDefect, "this should never be called!")

method poll*(
    thread: SigilThreadPtr, blocking: BlockingKinds = Blocking
): bool {.base, gcsafe, discardable.} =
  raise newException(AssertionDefect, "this should never be called!")

proc isRunning*(thread: SigilThreadPtr): bool =
  thread.running.load(moRelaxed)

proc setRunning*(thread: SigilThreadPtr, state: bool, immediate = false) =
  if immediate:
    thread[].running.store(state, moRelaxed)
  else:
    thread.send(ThreadSignal(kind: Exit))

proc gcCollectReferences(thread: SigilThreadPtr) =
  var derefs: HashSet[WeakRef[Agent]]
  for agent in thread.references.keys():
    let endpoint = agent[].endpoint()
    withLock endpoint[].lock:
      if endpoint[].handles == 0 and not agent[].hasConnections():
        endpoint[].alive.store(false, moRelease)
        derefs.incl(agent)

  for agent in derefs:
    debugPrint "\tderef cleanup: ", agent.unsafeWeakRef()
    thread.references.del(agent)

proc exec*(thread: SigilThreadPtr, sig: sink ThreadSignal) {.gcsafe.} =
  var sig = ensureMove(sig)
  debugPrint "\nthread got request: ", $sig.kind
  case sig.kind
  of Exit:
    debugPrint "\t threadExec:exit: ", $getThreadId()
    thread.running.store(false, moRelaxed)
  of Move:
    debugPrint "\t threadExec:move: ",
      $sig.item.unsafeWeakRef(), " refcount: ", $sig.item.unsafeGcCount()
    var item = move sig.item
    thread.references[item.unsafeWeakRef()] = move item
  of AddSub:
    debugPrint "\t threadExec:subscribe: ",
      " src: ", $sig.add.src,
      " tgt: ", $sig.add.tgt,
      " srcExists: ", sig.add.src in thread.references
    if sig.add.src.isNil:
      raise newException(UnableToSubscribe, "unable to subscribe nil" &
                                            " src: " & $sig.add.src &
                                            " to " & $sig.add.tgt)
    if sig.add.src in thread.references and sig.add.tgt in thread.references:
      sig.add.src[].addSubscription(sig.add.name, sig.add.tgt[], sig.add.fn)
    else:
      raise newException(UnableToSubscribe, "unable to subscribe to missing" &
                                            " src: " & $sig.add.src &
                                            " to " & $sig.add.tgt)
    thread.gcCollectReferences()
  of DelSub:
    debugPrint "\t threadExec:subscribe: ",
      " src: ", $sig.del.src,
      " tgt: ", $sig.del.tgt,
      " srcExists: ", sig.del.src in thread.references
    if sig.del.src.isNil:
      raise newException(UnableToSubscribe, "unable to unsubscribe nil" &
                                            " del: " & $sig.del.src &
                                            " to " & $sig.del.tgt)
    if sig.del.src in thread.references and sig.del.tgt in thread.references:
      sig.del.src[].delSubscription(sig.del.name, sig.del.tgt, sig.del.fn)
    else:
      raise newException(UnableToSubscribe, "unable to subscribe to missing" &
                                            " src: " & $sig.del.src &
                                            " to " & $sig.del.tgt)
    thread.gcCollectReferences()
  of Release:
    thread.gcCollectReferences()
  of Deref:
    debugPrint "\t threadExec:deref: ", $sig.deref.unsafeWeakRef()
    if thread.references.contains(sig.deref):
      debugPrint "\t threadExec:run:deref: ", $sig.deref.unsafeWeakRef()
      sig.deref[].closeEndpoint()
      thread.references.del(sig.deref)
    withLock thread.signaledLock:
      thread.signaled.excl(cast[WeakRef[AgentActor]](sig.deref))
    thread.gcCollectReferences()
  of Call:
    if sig.endpoint.isNil or sig.endpoint.isAlive:
      {.cast(gcsafe).}:
        discard sig.tgt[].callMethod(ensureMove(sig.req), sig.slot)
  of Trigger:
    debugPrint "Triggering"
    var signaled: HashSet[WeakRef[AgentActor]]
    withLock thread.signaledLock:
      signaled = move thread.signaled
    var remaining = signaled
    try:
      for actor in signaled:
        var sig: ThreadSignal
        while actor[].inbox.tryRecv(sig):
          thread.exec(move(sig))
        remaining.excl(actor)
    finally:
      if remaining.len > 0:
        withLock thread.signaledLock:
          for actor in remaining:
            thread.signaled.incl(actor)
        thread.send(ThreadSignal(kind: Trigger))

proc runForever*(thread: SigilThreadPtr) {.gcsafe.} =
  emit thread.agent.started()
  while thread.isRunning():
    try:
      discard thread.poll()
    except CatchableError as e:
      if thread.exceptionHandler.isNil:
        raise e
      else:
        thread.exceptionHandler(e)
    except Defect as e:
      if thread.exceptionHandler.isNil:
        raise e
      else:
        thread.exceptionHandler(e)
    except Exception as e:
      if thread.exceptionHandler.isNil:
        raise e
      else:
        thread.exceptionHandler(e)

proc pollAll*(thread: SigilThreadPtr, blocking: BlockingKinds = NonBlocking): int {.discardable.} =
  var sig: ThreadSignal
  result = 0
  while thread.poll(blocking):
    result.inc()

proc defaultExceptionHandler*(e: ref Exception) {.raises: [].} =
  try:
    stderr.writeLine("Sigil thread unhandled exception: ", e.msg, " ", e.name)
    stderr.writeLine("Sigil thread unhandled stack trace: ", e.getStackTrace())
  except IOError:
    discard

proc setExceptionHandler*(
    thread: var SigilThread,
    handler: proc(e: ref Exception) {.gcsafe, nimcall.}
) =
  thread.exceptionHandler = handler

type SigilThreadProc* = proc() {.nimcall, gcsafe.}

var startSigilThreadProc: SigilThreadProc
var localSigilThread {.threadVar.}: ptr SigilThread

proc toSigilThread*[R: SigilThread](t: ptr R): ptr SigilThread =
  cast[ptr SigilThread](t)

proc hasLocalSigilThread*(): bool =
  not localSigilThread.isNil

proc setLocalSigilThread*[R: ptr SigilThread](thread: R) =
  localSigilThread = thread.toSigilThread()

proc setStartSigilThreadProc*(cb: SigilThreadProc) =
  startSigilThreadProc = cb

proc getStartSigilThreadProc*(): SigilThreadProc =
  startSigilThreadProc

template getCurrentSigilThread*(): SigilThreadPtr =
  if not hasLocalSigilThread():
    doAssert not startSigilThreadProc.isNil, "startSigilThreadProc is not set!"
    startSigilThreadProc()
  doAssert hasLocalSigilThread()
  localSigilThread

## Timer API
proc timerMilliseconds*(timer: SigilTimer): int =
  ## Convert to the native-width interval required by selector/asyncdispatch APIs.
  ## Intervals below one millisecond become one; oversized intervals raise ValueError.
  let milliseconds = max(timer.duration.inMilliseconds(), 1)
  if milliseconds > int64(high(int)):
    raise newException(ValueError, "timer duration exceeds the native millisecond limit")
  int(milliseconds)

proc hasCancelTimer*(thread: SigilThreadPtr, timer: SigilTimer): bool =
  timer in thread.toCancel

proc cancelTimer*(thread: SigilThreadPtr, timer: SigilTimer) =
  thread.toCancel.incl(timer)

proc removeTimer*(thread: SigilThreadPtr, timer: SigilTimer) =
  thread.toCancel.excl(timer)

proc newSigilTimer*(duration: Duration, count: int = SigilTimerRepeat): SigilTimer =
  result = SigilTimer()
  result.duration = duration
  result.count = count

proc isRepeat*(timer: SigilTimer): bool =
  timer.count == SigilTimerRepeat

proc start*(timer: SigilTimer, ct: SigilThreadPtr = getCurrentSigilThread()) =
  ct.setTimer(timer)

proc cancel*(timer: SigilTimer, ct: SigilThreadPtr = getCurrentSigilThread()) =
  ct.cancelTimer(timer)

# The current actor is distinct from the current scheduler in a worker pool.
var executingActor* {.threadvar.}: AgentEndpoint

proc dispatchActor(
    endpoint: AgentEndpoint, req: sink SigilRequest, slot: AgentProc
): SigilResponse {.gcsafe.} =
  if not endpoint.isAlive:
    return
  let scheduler = cast[SigilThreadPtr](endpoint[].scheduler)
  if getCurrentSigilThread() == scheduler and
      (executingActor.isNil or executingActor[].target == endpoint[].target):
    {.cast(gcsafe).}:
      return endpoint[].target[].callMethod(ensureMove(req), slot)
  scheduler.send(
    ThreadSignal(
      kind: Call,
      tgt: endpoint[].target,
      endpoint: endpoint,
      req: ensureMove(req),
      slot: slot,
    )
  )

proc dispatchActorSubscription(
    endpoint: AgentEndpoint,
    req: sink SigilRequest,
    slot: AgentProc,
    envSlot: EnvAgentProc,
    env: SlotEnv,
): SigilResponse {.gcsafe.} =
  if not endpoint.isAlive:
    return
  let scheduler = cast[SigilThreadPtr](endpoint[].scheduler)
  if getCurrentSigilThread() == scheduler and
      (executingActor.isNil or executingActor[].target == endpoint[].target):
    {.cast(gcsafe).}:
      when not sigilsSlotEnvDisabled:
        if not envSlot.isNil:
          return endpoint[].target[].callMethod(
            ensureMove(req),
            Subscription(
              tgt: endpoint[].target, packedSlot: slot, envSlot: envSlot, env: env
            ),
          )
      return endpoint[].target[].callMethod(ensureMove(req), slot)

  if not envSlot.isNil:
    return wrapResponseError(
      req.origin,
      SigilError(
        code: INTERNAL_ERROR,
        msg: "receiver-bound closure slots cannot cross a thread boundary",
      ),
    )
  scheduler.send(
    ThreadSignal(
      kind: Call,
      tgt: endpoint[].target,
      endpoint: endpoint,
      req: ensureMove(req),
      slot: slot,
    )
  )

proc attachActor*(thread: SigilThreadPtr, actor: Agent) =
  let endpoint = actor.endpoint()
  endpoint[].scheduler = cast[pointer](thread)
  endpoint[].dispatch = dispatchActor
  endpoint[].dispatchSubscription = dispatchActorSubscription
