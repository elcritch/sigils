import private/typeidentity
import std/locks
import std/options
import threading/channels
import std/atomics

import isolateutils
import agents
import core
import threadBase

export isolateutils
export threadBase

binnyNamedTypesDeclaredIn(sigilsTypeSourceRoot & "threadDefault.nim", ["SigilThreadDefault"]):
  type
    SigilThreadDefault* = object of SigilThread
      inputs*: SigilChan
      thr*: Thread[ptr SigilThreadDefault]

    SigilThreadDefaultPtr* = ptr SigilThreadDefault

method send*(
    thread: SigilThreadDefaultPtr, msg: sink ThreadSignal,
        blocking: BlockingKinds
) {.gcsafe.} =
  var prepared = ensureMove(msg)
  prepared.prepareDelivery()
  var msg = isolateRuntime(move(prepared))
  case blocking
  of Blocking:
    thread.inputs.send(msg)
    debugQueuePrint "queue:thread inputs size: ", $thread.inputs.peek(),
      " thread: ", $getThreadId(thread.toSigilThread()[])
  of NonBlocking:
    let sent = thread.inputs.trySend(msg)
    if not sent:
      raise newException(MessageQueueFullError, "could not send!")
    debugQueuePrint "queue:thread inputs size: ", $thread.inputs.peek(),
      " thread: ", $getThreadId(thread.toSigilThread()[])
  thread.toSigilThread().notifyMessageEnqueued()

method recv*(
    thread: SigilThreadDefaultPtr, msg: var ThreadSignal,
        blocking: BlockingKinds
): bool {.gcsafe.} =
  case blocking
  of Blocking:
    msg = thread.inputs.recv()
    return true
  of NonBlocking:
    result = thread.inputs.tryRecv(msg)

method setTimer*(
    thread: SigilThreadDefaultPtr, timer: SigilTimer
) {.gcsafe.} =
  raise newException(AssertionDefect, "not implemented for this thread type!")

proc newSigilThread*(): ptr SigilThreadDefault =
  result = cast[ptr SigilThreadDefault](allocShared0(sizeof(
      SigilThreadDefault)))
  result[] = SigilThreadDefault() # important!
  result[].agent = SigilThreadAgent()
  result[].inputs = newSigilChan()
  result[].signaledLock.initLock()
  result[].threadId.store(-1, moRelaxed)
  result[].running.store(true, moRelaxed)

proc startLocalThreadDefault*() =
  if not hasLocalSigilThread():
    var st = newSigilThread()
    st[].threadId.store(getThreadId(), moRelaxed)
    setLocalSigilThread(st)

if getStartSigilThreadProc().isNil:
  setStartSigilThreadProc(startLocalThreadDefault)

method poll*(
    thread: SigilThreadDefaultPtr, blocking: BlockingKinds = Blocking
): bool {.gcsafe, discardable.} =
  var sig: ThreadSignal
  case blocking
  of Blocking:
    discard thread.recv(sig, Blocking)
    thread.exec(sig)
    result = true
  of NonBlocking:
    if thread.recv(sig, NonBlocking):
      thread.exec(sig)
      result = true

proc runThread*(thread: SigilThreadDefaultPtr) {.thread.} =
  {.cast(gcsafe).}:
    when defined(sigilsDebugPrint):
      pcnt.inc
      pidx = pcnt
    doAssert not hasLocalSigilThread()
    setLocalSigilThread(thread)
    thread[].threadId.store(getThreadId(), moRelaxed)
    debugPrint "Sigil worker thread waiting!"
    thread.runForever()

proc start*(thread: SigilThreadDefaultPtr) =
  if thread[].exceptionHandler.isNil:
    thread[].exceptionHandler = defaultExceptionHandler
  createThread(thread[].thr, runThread, thread)

proc join*(thread: SigilThreadDefaultPtr) =
  doAssert not thread.isNil()
  thread[].thr.joinThread()

proc peek*(thread: SigilThreadDefaultPtr): int =
  result = thread[].inputs.peek()
