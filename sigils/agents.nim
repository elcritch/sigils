import std/[hashes, options, sets, strformat, tables]
import std/[atomics, isolation, locks]

import thetos/sharedptr
import protocol
import weakrefs
import debugs
import private/typeidentity

when (NimMajor, NimMinor, NimPatch) < (2, 2, 0):
  {.passc: "-fpermissive".}
  {.passl: "-fpermissive".}

when defined(nimscript):
  import std/json
  import ../runtime/jsonutils_lite
  export json
elif defined(useJsonSerde):
  import std/json
  import std/jsonutils
  export json
else:
  import svariant

export sets, options, svariant, weakrefs, protocol
export sharedptr

when defined(sigilsDebugPrint):
  import std/terminal
export strformat
export debugs

const
  sigilsSlotEnvEnabled* =
    sigilsClosuresEnabled or defined(sigilsSlotEnv)
  sigilsSlotEnvDisabled* =
    (not sigilsSlotEnvEnabled) or defined(sigilsNoSlotEnv) or
    defined(sigilsNoClosureSlotEnv)
  sigilsSubscriptionBinarySearchThreshold {.intdefine.} = 16

binnyNamedTypesDeclaredIn(sigilsTypeSourceRoot & "agents.nim",
    ["AgentObj", "Agent", "AgentCloneDefect", "SlotEnv"]):
  type
    AgentProc* = proc(context: Agent, params: SigilParams) {.nimcall.}
    LocalAgentProc* = proc(context: Agent, params: pointer) {.nimcall.}
    LocalAgentCloneProc* =
      proc(context: Agent, params: pointer, mode: CloneMode) {.nimcall.}
    LocalSlotCloneInfo* = object
      ## Compile-time marker for generated per-field local clone overloads.
      discard

    SigilLocalCall*[S, A] = object
      source*: S
      procName*: SigilName
      origin*: SigilId
      args*: A

    SignalDescriptor*[A] = object
      ## A generated signal name paired with its argument tuple type.
      name*: SigilName

    SlotEnv* = ref object of RootObj
      ## Owned environment for receiver-bound closure slots.

    SlotConnectionState* = ref object
      alive*: bool
      source*: WeakRef[Agent]

    EnvAgentProc* = proc(context: Agent, params: SigilParams,
        env: SlotEnv) {.nimcall.}

    AgentEndpoint* = SharedPtr[AgentDelivery]
    AgentDelivery* = object
      ## Stable identity shared by deliveries, never a strong cross-thread Agent ref.
      lock*: Lock
      alive*: Atomic[bool]
      handles*: int # protected by lock
      target*: WeakRef[Agent]
      dispatch*: proc(
        endpoint: AgentEndpoint, req: sink SigilRequest, slot: AgentProc
      ): SigilResponse {.nimcall, gcsafe.}
      dispatchSubscription*: proc(
        endpoint: AgentEndpoint,
        req: sink SigilRequest,
        slot: AgentProc,
        envSlot: EnvAgentProc,
        env: SlotEnv,
      ): SigilResponse {.nimcall, gcsafe.}
      scheduler*: pointer
      remote*: AgentEndpoint
      owner*: AgentEndpoint

    Subscription* = object
      tgt*: WeakRef[Agent]
      endpoint*: AgentEndpoint
      packedSlot*: AgentProc
      directSlot*: LocalAgentProc
      directSlotClone*: LocalAgentCloneProc
      cloneMode*: CloneMode
      when not sigilsSlotEnvDisabled:
        envSlot*: EnvAgentProc
        env*: SlotEnv
        connectionState*: SlotConnectionState

    AgentObj = object of RootObj
      delivery*: AgentEndpoint
      subcriptions*: seq[tuple[signal: SigilName, subscription: Subscription]]
        ## agents listening to me
      listening*: HashSet[WeakRef[Agent]] ## agents I'm listening to
      when defined(sigilsDebug) or defined(debug) or defined(sigilsDebugPrint):
        freedByThread*: int
      when defined(sigilsDebug):
        debugName*: string

    Agent* = ref object of AgentObj

    AgentCloneDefect* = object of Defect

    AgentProcTy*[S] = AgentProc
    LocalAgentProcTy*[S] = LocalAgentProc

    Signal*[S] = AgentProcTy[S]
    SignalTypes* = distinct object
    LocalSignalTypes* = distinct object

# Bind the base hook before using Agent in any operation that generates hooks.
proc `=destroy`*(agentObj: AgentObj) {.forbids: [DestructorUnsafe].}

proc `=destroy`*(delivery: var AgentDelivery) =
  `=destroy`(delivery.remote)
  `=destroy`(delivery.owner)
  deinitLock(delivery.lock)

type SubscriptionEntry* = tuple[signal: SigilName, subscription: Subscription]

var endpointInitLock: Lock
initLock(endpointInitLock)

proc endpoint*(agent: Agent): AgentEndpoint {.gcsafe, raises: [].} =
  withLock endpointInitLock:
    if agent.delivery.isNil:
      agent.delivery = newSharedPtr(unsafeIsolate(AgentDelivery(
          target: agent.unsafeWeakRef())))
      initLock(agent.delivery[].lock)
      agent.delivery[].alive.store(true, moRelease)
    result = agent.delivery

proc isAlive*(endpoint: AgentEndpoint): bool {.inline.} =
  not endpoint.isNil and endpoint[].alive.load(moAcquire)

proc hasDispatcher*(endpoint: AgentEndpoint): bool {.inline.} =
  not endpoint.isNil and
    (not endpoint[].dispatch.isNil or not endpoint[].dispatchSubscription.isNil)

proc `$`*(endpoint: AgentEndpoint): string =
  ## Avoid inspecting native locks or recursively following remote endpoints.
  "AgentEndpoint(alive: " & $endpoint.isAlive() & ")"

proc closeEndpoint*(agent: Agent) =
  if not agent.delivery.isNil:
    withLock agent.delivery[].lock:
      agent.delivery[].alive.store(false, moRelease)

proc prepareSubscription*(subscription: Subscription): Subscription =
  result = subscription
  if result.endpoint.isNil and not result.tgt.isNil:
    result.endpoint = result.tgt[].endpoint()

proc clone*[T: Agent](value: T): T {.gcsafe.} =
  ## Agents have identity and cannot be deep-cloned implicitly. Agent subtypes
  ## that support independent duplication must provide a more specific overload.
  if value.isNil:
    return nil
  raise newException(
    AgentCloneDefect,
    "deep cloning an Agent requires an explicit clone overload",
  )

proc invalidateConnectionState*(subscription: Subscription) {.inline.} =
  when not sigilsSlotEnvDisabled:
    if not subscription.connectionState.isNil:
      subscription.connectionState.alive = false

when defined(nimscript):
  proc getSigilId*(a: Agent): SigilId =
    a.debugId

  var lastUId {.compileTime.}: int = 1
else:
  proc getSigilId*[T: Agent](a: WeakRef[T]): SigilId =
    cast[SigilId](a.toPtr())

  proc getSigilId*(a: Agent): SigilId =
    cast[SigilId](cast[pointer](a))

proc `$`*[T: Agent](obj: WeakRef[T]): string =
  result = "Weak["
  when defined(sigilsDebug):
    if obj.isNil:
      result &= "nil"
    else:
      result &= obj[].debugName
    result &= "; "
  result &= $(T)
  result &= "]"
  result &= "(0x"
  if obj.isNil:
    result &= "nil"
  else:
    result &= obj.toPtr().repr
  result &= ")"

proc removeSubscriptionAt(subs: var seq[SubscriptionEntry], idx: int) =
  subs[idx].subscription.invalidateConnectionState()
  when nimvm:
    subs.delete(idx)
  else:
    # Keep the removed entry alive until the sequence is valid again. Relocate
    # the tail in order, then clear its duplicate last slot without releasing
    # the endpoint, signal name or closure now owned by the preceding slot.
    let last = subs.high
    let removed {.used.} = move(subs[idx])
    if idx < last:
      moveMem(addr subs[idx], addr subs[idx + 1],
          (last - idx) * sizeof(SubscriptionEntry))
      wasMoved(subs[last])
    subs.setLen(last)

type RetainedSlotEnvironments* = object
  first: SlotEnv
  additional: seq[SlotEnv]

proc retainSubscriptionEnvironment*(subscription: Subscription,
    retained: var RetainedSlotEnvironments) {.inline, gcsafe, raises: [].} =
  ## Release captured objects after subscription scans and actor locks finish.
  when not sigilsSlotEnvDisabled:
    if not subscription.env.isNil:
      if retained.first.isNil:
        retained.first = subscription.env
      else:
        retained.additional.add(subscription.env)

proc removeSubscriptionsForRetaining*(self: Agent, subscriber: WeakRef[Agent],
    retained: var RetainedSlotEnvironments) {.gcsafe, raises: [].} =
  debugPrint "   removeSubscriptionsFor:agent: ", " self:id: ",
      $self.unsafeWeakRef()
  for idx in countdown(self.subcriptions.len() - 1, 0):
    debugPrint "   removeSubscriptionsFor subs sig: ", $self.subcriptions[idx].signal
    if self.subcriptions[idx].subscription.tgt == subscriber:
      self.subcriptions[idx].subscription.retainSubscriptionEnvironment(retained)
      self.subcriptions.removeSubscriptionAt(idx)

method removeSubscriptionsFor*(
    self: Agent, subscriber: WeakRef[Agent]
) {.base, gcsafe, raises: [].} =
  var retained: RetainedSlotEnvironments
  defer: reset(retained)
  self.removeSubscriptionsForRetaining(subscriber, retained)

method unregisterSubscriber*(
    self: Agent, listener: WeakRef[Agent]
) {.base, gcsafe, raises: [].} =
  debugPrint "\tunregisterSubscriber: ", $listener, " from self: ",
      self.unsafeWeakRef()
  debugPrint &"   unregisterSubscriber:agent: self: {$self.unsafeWeakRef()}"
  assert listener in self.listening
  self.listening.excl(listener)

template unsubscribeFrom*(self: WeakRef[Agent], listening: HashSet[WeakRef[Agent]]) =
  ## unsubscribe myself from agents I'm subscribed (listening) to
  debugPrint "   unsubscribeFrom:cnt: ", $listening.len(), " self: {$self}"
  # Removing a subscription can release its closure environment, and with it other
  # sources. Those unregister from `listening` as they are destroyed, so walk a
  # snapshot and skip the ones that are already gone.
  var sources = newSeqOfCap[WeakRef[Agent]](listening.len())
  for agent in listening:
    sources.add(agent)
  for agent in sources:
    if agent in listening:
      agent[].removeSubscriptionsFor(self)

template removeSubscriptions*(
    agent: WeakRef[Agent], subcriptions: seq[tuple[signal: SigilName,
        subscription: Subscription]]
) =
  ## remove myself from agents listening to me
  var tgts: HashSet[WeakRef[Agent]] = initHashSet[WeakRef[Agent]](
      subcriptions.len())
  for idx in 0 ..< subcriptions.len():
    subcriptions[idx].subscription.invalidateConnectionState()
    tgts.incl(subcriptions[idx].subscription.tgt)

  for tgt in tgts:
    tgt[].unregisterSubscriber(agent)

proc destroyAgent*(agentObj: AgentObj) {.forbids: [DestructorUnsafe].} =
  let agent: WeakRef[Agent] = unsafeWeakRef(cast[Agent](addr(agentObj)))
  agent[].closeEndpoint()

  debugPrint &"destroy: agent: ",
    &" pt: {$agent}",
    &" freedByThread: {agentObj.freedByThread}",
    &" subs: {agent[].subcriptions.len()}",
    &" subTo: {agent[].listening.len()}"
  # debugPrint "destroy agent: ", getStackTrace().replace("\n", "\n\t")
  when defined(debug) or defined(sigilsDebug):
    assert agentObj.freedByThread == 0
    agent[].freedByThread = getThreadId()

  agent.removeSubscriptions(agentObj.subcriptions)
  agent.unsubscribeFrom(agentObj.listening)

  `=destroy`(agent[].subcriptions)
  `=destroy`(agent[].listening)
  `=destroy`(agent[].delivery)
  debugPrint "\tfinished destroy: agent: ", " pt: ", $agent
  when defined(sigilsDebug):
    `=destroy`(agent[].debugName)

proc `=destroy`*(agentObj: AgentObj) {.forbids: [DestructorUnsafe].} =
  destroyAgent(agentObj)

template toAgentObj*[T: Agent](agent: T): AgentObj =
  Agent(agent)[]

proc hash*(a: Agent): Hash =
  hash(a.getSigilId())

method hasConnections*(self: Agent): bool {.base, gcsafe, raises: [].} =
  self.subcriptions.len() != 0 or self.listening.len() != 0

func useLinearSubscriptionScan(subsLen: int): bool {.inline.} =
  sigilsSubscriptionBinarySearchThreshold > 0 and
    subsLen < sigilsSubscriptionBinarySearchThreshold

proc lowerBoundSubscription(
    subs: seq[SubscriptionEntry], sig: SigilName
): int {.inline, gcsafe, raises: [].} =
  var
    lo = 0
    hi = subs.len
  while lo < hi:
    let mid = (lo + hi) shr 1
    if compareSigilName(subs[mid].signal, sig) < 0:
      lo = mid + 1
    else:
      hi = mid
  lo

proc upperBoundSubscription(
    subs: seq[SubscriptionEntry], sig: SigilName
): int {.inline, gcsafe, raises: [].} =
  var
    lo = 0
    hi = subs.len
  while lo < hi:
    let mid = (lo + hi) shr 1
    if compareSigilName(subs[mid].signal, sig) <= 0:
      lo = mid + 1
    else:
      hi = mid
  lo

iterator subscriptionsForSignal(
    subs: seq[SubscriptionEntry], sig: SigilName
): lent Subscription =
  var idx = lowerBoundSubscription(subs, sig)
  while idx < subs.len and subs[idx].signal == sig:
    yield subs[idx].subscription
    idx.inc()

iterator subscriptionsForSignalLinear(
    subs: seq[SubscriptionEntry], sig: SigilName
): lent Subscription =
  for item in subs.items():
    if item.signal == sig or item.signal == AnySigilName:
      yield item.subscription

iterator getSubscriptions*(obj: Agent, sig: SigilName): lent Subscription =
  if useLinearSubscriptionScan(obj.subcriptions.len):
    for sub in subscriptionsForSignalLinear(obj.subcriptions, sig):
      yield sub
  elif sig == AnySigilName or (obj.subcriptions.len > 0 and
      compareSigilName(obj.subcriptions[0].signal, AnySigilName) > 0):
    # A sorted sequence starting after the wildcard cannot contain it.
    for sub in subscriptionsForSignal(obj.subcriptions, sig):
      yield sub
  elif compareSigilName(AnySigilName, sig) <= 0:
    for sub in subscriptionsForSignal(obj.subcriptions, AnySigilName):
      yield sub
    for sub in subscriptionsForSignal(obj.subcriptions, sig):
      yield sub
  else:
    for sub in subscriptionsForSignal(obj.subcriptions, sig):
      yield sub
    for sub in subscriptionsForSignal(obj.subcriptions, AnySigilName):
      yield sub

iterator getSubscriptions*(obj: WeakRef[Agent],
                           sig: SigilName): lent Subscription =
  for sub in obj[].getSubscriptions(sig):
    yield sub

proc asAgent*[T: Agent](obj: WeakRef[T]): WeakRef[Agent] =
  result = WeakRef[Agent](pt: obj.pt)

proc asAgent*[T: Agent](obj: T): Agent =
  result = obj

proc nativeSignalAgent[T](obj: T): Agent {.inline.} =
  let nativeRef = RootRef(obj)
  if not nativeRef.isNil:
    if not (nativeRef of Agent):
      raise newException(ObjectConversionDefect, "expected a Sigils agent")
    result = Agent(nativeRef)

template signalAgent*(obj: typed): untyped =
  ## Use an agent directly or resolve the opaque reference to that agent.
  when typeof(obj) is Agent:
    obj
  else:
    nativeSignalAgent(obj)

method hasSubscription*(
    obj: Agent, sig: SigilName
): bool {.base, gcsafe, raises: [].} =
  if useLinearSubscriptionScan(obj.subcriptions.len):
    for item in obj.subcriptions:
      if item.signal == sig:
        return true
    return false

  let idx = lowerBoundSubscription(obj.subcriptions, sig)
  idx < obj.subcriptions.len() and obj.subcriptions[idx].signal == sig

method hasSubscription*(
    obj: Agent, sig: SigilName, tgt: WeakRef[Agent]
): bool {.base, gcsafe, raises: [].} =
  if useLinearSubscriptionScan(obj.subcriptions.len):
    for item in obj.subcriptions:
      if item.signal == sig and item.subscription.tgt == tgt:
        return true
    return false

  var idx = lowerBoundSubscription(obj.subcriptions, sig)
  while idx < obj.subcriptions.len() and obj.subcriptions[idx].signal == sig:
    if obj.subcriptions[idx].subscription.tgt == tgt:
      return true
    idx.inc()

template hasSubscription*(obj: Agent, sig: SigilName, tgt: Agent): bool =
  let tgtRef = tgt.unsafeWeakRef().toKind(Agent)
  hasSubscription(obj, sig, tgtRef)

method hasSubscription*(
    obj: Agent, sig: SigilName, tgt: WeakRef[Agent], slot: AgentProc
): bool {.base, gcsafe, raises: [].} =
  if useLinearSubscriptionScan(obj.subcriptions.len):
    for item in obj.subcriptions:
      if item.signal == sig and item.subscription.tgt == tgt and
          item.subscription.packedSlot == slot:
        return true
    return false

  var idx = lowerBoundSubscription(obj.subcriptions, sig)
  while idx < obj.subcriptions.len() and obj.subcriptions[idx].signal == sig:
    if obj.subcriptions[idx].subscription.tgt == tgt and
        obj.subcriptions[idx].subscription.packedSlot == slot:
      return true
    idx.inc()

template hasSubscription*(obj: Agent,
                          sig: SigilName,
                          tgt: Agent,
                          slot: AgentProc): bool =
  let tgtRef = tgt.unsafeWeakRef().toKind(Agent)
  hasSubscription(obj, sig, tgtRef, slot)

proc hasCallable(subscription: Subscription): bool =
  when sigilsSlotEnvDisabled:
    not subscription.packedSlot.isNil or not subscription.directSlot.isNil
  else:
    not subscription.packedSlot.isNil or not subscription.directSlot.isNil or
      not subscription.envSlot.isNil

proc sameHandler(a, b: Subscription): bool =
  if a.packedSlot.isNil and b.packedSlot.isNil:
    result = a.directSlot == b.directSlot
  else:
    result = a.packedSlot == b.packedSlot
  when not sigilsSlotEnvDisabled:
    result = result and a.envSlot == b.envSlot and a.env == b.env

proc sameSubscription*(a, b: Subscription): bool =
  a.tgt == b.tgt and sameHandler(a, b)

proc mergeDeliveryMetadata(dest: var Subscription,
    source: Subscription) {.inline.} =
  ## Merge generated delivery paths without changing logical handler identity.
  if dest.packedSlot.isNil:
    dest.packedSlot = source.packedSlot
  if dest.directSlot.isNil:
    dest.directSlot = source.directSlot
  if dest.directSlotClone.isNil:
    dest.directSlotClone = source.directSlotClone
  when not sigilsSlotEnvDisabled:
    if dest.envSlot.isNil:
      dest.envSlot = source.envSlot
    if dest.connectionState.isNil:
      dest.connectionState = source.connectionState
    if dest.env.isNil:
      dest.env = source.env

method hasSubscription*(
    obj: Agent, sig: SigilName, subscription: Subscription
): bool {.base, gcsafe, raises: [].} =
  if useLinearSubscriptionScan(obj.subcriptions.len):
    for item in obj.subcriptions:
      if item.signal == sig and item.subscription.sameSubscription(subscription):
        return true
    return false

  var idx = lowerBoundSubscription(obj.subcriptions, sig)
  while idx < obj.subcriptions.len() and obj.subcriptions[idx].signal == sig:
    if obj.subcriptions[idx].subscription.sameSubscription(subscription):
      return true
    idx.inc()

proc addSubscriptionSorted*(
    subs: var seq[SubscriptionEntry], sig: SigilName, subscription: Subscription
): bool {.gcsafe, raises: [].} =
  var idx = lowerBoundSubscription(subs, sig)
  while idx < subs.len and subs[idx].signal == sig:
    if subs[idx].subscription.sameSubscription(subscription):
      # Delivery-specific entry points are optimizations of the same logical
      # handler. Merge in place: reconnecting a reactive dependency must not
      # copy its endpoint and closure ownership just to retain the same paths.
      subs[idx].subscription.mergeDeliveryMetadata(subscription)
      return false
    idx.inc()
  subs.insert((sig, subscription), idx)
  true

method addListener*(obj: Agent, tgt: WeakRef[Agent]) {.base, gcsafe, raises: [].} =
  obj.listening.incl(tgt)

method delListener*(obj: Agent, tgt: WeakRef[Agent]) {.base, gcsafe, raises: [].} =
  obj.listening.excl(tgt)

method addSubscription*(
    obj: Agent, sig: SigilName, subscription: Subscription
) {.base, gcsafe, raises: [].} =
  doAssert not obj.isNil(), "agent is nil!"
  assert subscription.hasCallable

  if addSubscriptionSorted(obj.subcriptions, sig,
      subscription.prepareSubscription()):
    subscription.tgt[].addListener(obj.unsafeWeakRef().asAgent())

method updateSubscriptionDelivery*(
    obj: Agent, sig: SigilName, subscription: Subscription
) {.base, gcsafe, raises: [].} =
  ## Add generated move/clone paths after the legacy virtual connection hook.
  for item in obj.subcriptions.mitems:
    if item.signal == sig and item.subscription.sameSubscription(subscription):
      item.subscription.mergeDeliveryMetadata(subscription)
      return

method addSubscription*(
    obj: Agent, sig: SigilName, tgt: WeakRef[Agent], slot: AgentProc
) {.base, gcsafe, raises: [].} =
  addSubscription(obj, sig, Subscription(tgt: tgt, packedSlot: slot))

method addSubscription*(
    obj: Agent,
    sig: SigilName,
    tgt: WeakRef[Agent],
    slot: AgentProc,
    directSlot: LocalAgentProc
) {.base, gcsafe, raises: [].} =
  addSubscription(obj, sig, Subscription(tgt: tgt, packedSlot: slot,
      directSlot: directSlot))

template addSubscription*(
    obj: Agent,
    sig: SigilName,
    tgt: Agent,
    slot: AgentProc
): void =
  let tgtRef = tgt.unsafeWeakRef().toKind(Agent)
  addSubscription(obj, sig, tgtRef, slot)

template addSubscription*(
    obj: Agent,
    sig: SigilName,
    tgt: Agent,
    slot: AgentProc,
    directSlot: LocalAgentProc
): void =
  let tgtRef = tgt.unsafeWeakRef().toKind(Agent)
  addSubscription(obj, sig, tgtRef, slot, directSlot)

when sigilsSigilNameStackEnabled:
  template addSubscription*(
      obj: Agent,
      sig: IndexableChars,
      tgt: Agent | WeakRef[Agent],
      slot: AgentProc
  ): void =
    let tgtRef = tgt.unsafeWeakRef().toKind(Agent)
    addSubscription(obj, sig.toSigilName(), tgtRef, slot)

  template addSubscription*(
      obj: Agent,
      sig: IndexableChars,
      tgt: Agent | WeakRef[Agent],
      slot: AgentProc,
      directSlot: LocalAgentProc
  ): void =
    let tgtRef = tgt.unsafeWeakRef().toKind(Agent)
    addSubscription(obj, sig.toSigilName(), tgtRef, slot, directSlot)

var printConnectionsSlotNames* = initTable[pointer, string]()

when defined(sigilsDebugPrint):
  proc slotDebugName(subscription: Subscription): string =
    if not subscription.packedSlot.isNil:
      return printConnectionsSlotNames.getOrDefault(
        subscription.packedSlot, subscription.packedSlot.repr
      )
    if not subscription.directSlot.isNil:
      return subscription.directSlot.repr
    when not sigilsSlotEnvDisabled:
      if not subscription.envSlot.isNil:
        return subscription.envSlot.repr
    "nil"

iterator subscriptionIndicesReversed(obj: Agent, sig: SigilName): int =
  # Walk backwards so each match can be removed without shifting later visits.
  let linear = useLinearSubscriptionScan(obj.subcriptions.len)
  let past =
    if linear: obj.subcriptions.len
    else: upperBoundSubscription(obj.subcriptions, sig)
  for idx in countdown(past - 1, 0):
    if obj.subcriptions[idx].signal == sig:
      yield idx
    elif not linear:
      break

proc unlinkIfUnused(source: Agent, target: WeakRef[Agent]) =
  # The reverse link is shared by all signals from this source.
  for entry in source.subcriptions:
    if entry.subscription.tgt == target:
      return
  target[].delListener(source.unsafeWeakRef().asAgent())

method delSubscription*(
    self: Agent, sig: SigilName, tgt: WeakRef[Agent], slot: AgentProc
) {.base, gcsafe, raises: [].} =
  var deleted = false
  var retained: RetainedSlotEnvironments
  defer: reset(retained)
  for idx in self.subscriptionIndicesReversed(sig):
    if self.subcriptions[idx].subscription.tgt == tgt and
        (slot == nil or self.subcriptions[idx].subscription.packedSlot == slot):
      deleted = true
      self.subcriptions[idx].subscription.retainSubscriptionEnvironment(retained)
      self.subcriptions.removeSubscriptionAt(idx)

  if deleted:
    self.unlinkIfUnused(tgt)

method delSubscription*(
    self: Agent, sig: SigilName, subscription: Subscription
) {.base, gcsafe, raises: [].} =
  var deleted = false
  var retained: RetainedSlotEnvironments
  defer: reset(retained)
  for idx in self.subscriptionIndicesReversed(sig):
    if self.subcriptions[idx].subscription.sameSubscription(subscription):
      deleted = true
      self.subcriptions[idx].subscription.retainSubscriptionEnvironment(retained)
      self.subcriptions.removeSubscriptionAt(idx)

  if deleted:
    self.unlinkIfUnused(subscription.tgt)

template delSubscription*(
    obj: Agent, sig: SigilName, tgt: Agent, slot: AgentProc
): void =
  let tgtRef = tgt.unsafeWeakRef().toKind(Agent)
  delSubscription(obj, sig, tgtRef, slot)

when sigilsSigilNameStackEnabled:
  template delSubscription*(
      obj: Agent, sig: IndexableChars, tgt: WeakRef[Agent], slot: AgentProc
  ): void =
    delSubscription(obj, sig.toSigilName(), tgt, slot)

  template delSubscription*(
      obj: Agent, sig: IndexableChars, tgt: Agent, slot: AgentProc
  ): void =
    let tgtRef = tgt.unsafeWeakRef().toKind(Agent)
    delSubscription(obj, sig.toSigilName(), tgtRef, slot)

proc printConnections*(agent: Agent) =
  when defined(sigilsDebugPrint):
    if agent.isNil:
      brightPrint fgBlue, "connections for Agent: ", "nil"
      return
    when defined(sigilsDebug):
      if agent[].freedByThread != 0:
        brightPrint fgBlue,
          "connections for Agent: ",
          $agent.unsafeWeakRef(),
          " freedByThread: ",
          $agent[].freedByThread
        return
    brightPrint fgBlue, "connections for Agent: ", $agent.unsafeWeakRef()
    brightPrint fgMagenta, "\t subscribers:", ""
    for item in agent.subcriptions:
      brightPrint fgGreen, "\t\t:", $item.signal, ": => ",
          $item.subscription.tgt & " slot: " & slotDebugName(item.subscription)
    brightPrint fgMagenta, "\t listening:", ""
    for listening in agent.listening:
      brightPrint fgRed, "\t\t listen: ", $listening
