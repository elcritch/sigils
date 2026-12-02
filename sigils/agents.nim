import weakrefs

when defined(nimony):
  {.feature: "lenientnils".}
  import std/[assertions, hashes]
  import ./private/sigilnames
  export sigilnames, weakrefs

  type
    LocalAgentInvocation* = tuple[receiver, args: pointer]
    LocalAgentProc* = proc(call: LocalAgentInvocation) {.nimcall.}
    PackedParams = object
    DeliveryCloneMode = object
    PackedSlotEnv = object
else:
  import std/[hashes, options, sets, strformat, tables]
  import std/[atomics, isolation, locks]

  import threading/smartptrs
  import protocol
  import debugs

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
  export smartptrs

  when defined(sigilsDebugPrint):
    import std/terminal
  export strformat
  export debugs

const sigilsSubscriptionBinarySearchThreshold {.intdefine.} = 16

when not defined(nimony):
  const
    sigilsSlotEnvEnabled* =
      sigilsClosuresEnabled or defined(sigilsSlotEnv)
    sigilsSlotEnvDisabled* =
      (not sigilsSlotEnvEnabled) or defined(sigilsNoSlotEnv) or
      defined(sigilsNoClosureSlotEnv)

  type
    LocalSlotCloneInfo* = object
      ## Compile-time marker for generated per-field local clone overloads.
      discard

    SlotEnv* = ref object of RootObj
      ## Owned environment for receiver-bound closure slots.

    ConnectionState[A] = ref object
      alive*: bool
      source*: WeakRef[A]

    PackedParams = SigilParams
    DeliveryCloneMode = CloneMode
    PackedSlotEnv = SlotEnv

    AgentDeliveryState[A, P, E] = object
      ## Stable identity shared by deliveries, never a strong cross-thread Agent ref.
      lock*: Lock
      alive*: Atomic[bool]
      handles*: int # protected by lock
      target*: WeakRef[A]
      dispatch*: proc(
        endpoint: SharedPtr[AgentDeliveryState[A, P, E]],
            req: sink SigilRequest,
        slot: P
      ): SigilResponse {.nimcall, gcsafe.}
      dispatchSubscription*: proc(
        endpoint: SharedPtr[AgentDeliveryState[A, P, E]],
        req: sink SigilRequest,
        slot: P,
        envSlot: E,
        env: SlotEnv,
      ): SigilResponse {.nimcall, gcsafe.}
      scheduler*: pointer
      remote*: SharedPtr[AgentDeliveryState[A, P, E]]
      owner*: SharedPtr[AgentDeliveryState[A, P, E]]

type
  DirectSlot = proc(context: Agent, params: pointer) {.nimcall.}
  PackedSlot = proc(context: Agent, params: PackedParams) {.nimcall.}
  DirectCloneSlot = proc(context: Agent, params: pointer,
      mode: DeliveryCloneMode) {.nimcall.}
  PackedEnvSlot = proc(context: Agent, params: PackedParams,
      env: PackedSlotEnv) {.nimcall.}

  SigilLocalCall*[S, A] = object
    source*: S
    procName*: SigilName
    origin*: SigilId
    args*: A
    when defined(nimony):
      key: pointer

  SignalDescriptor*[A] = object
    ## A generated signal name paired with its argument tuple type.
    name*: SigilName
    when defined(nimony):
      key: pointer

  Subscription* = object
    tgt*: WeakRef[Agent]
    when not defined(nimony):
      endpoint*: SharedPtr[AgentDeliveryState[Agent, PackedSlot, PackedEnvSlot]]
      packedSlot*: PackedSlot
    when defined(nimony):
      directSlot*: LocalAgentProc
      signalKey: pointer
      active: ref bool
    else:
      directSlot*: DirectSlot
      directSlotClone*: DirectCloneSlot
      cloneMode*: CloneMode
      when not sigilsSlotEnvDisabled:
        envSlot*: PackedEnvSlot
        env*: SlotEnv
        connectionState*: ConnectionState[Agent]

  AgentObj = object of RootObj
    when not defined(nimony):
      delivery*: SharedPtr[AgentDeliveryState[Agent, PackedSlot, PackedEnvSlot]]
    subcriptions*: seq[tuple[signal: SigilName, subscription: Subscription]]
      ## agents listening to me
    when defined(nimony):
      lifetime: WeakRefOwner
    else:
      listening*: HashSet[WeakRef[Agent]] ## agents I'm listening to
      when defined(sigilsDebug) or defined(debug) or defined(sigilsDebugPrint):
        freedByThread*: int
      when defined(sigilsDebug):
        debugName*: string

  Agent* = ref object of AgentObj

when not defined(nimony):
  type
    AgentProc* = PackedSlot
    LocalAgentProc* = DirectSlot
    LocalAgentCloneProc* = DirectCloneSlot
    SlotConnectionState* = ConnectionState[Agent]
    EnvAgentProc* = PackedEnvSlot
    AgentDelivery* = AgentDeliveryState[Agent, PackedSlot, PackedEnvSlot]
    AgentEndpoint* = SharedPtr[AgentDelivery]
    AgentCloneDefect* = object of Defect

    AgentProcTy*[S] = AgentProc
    LocalAgentProcTy*[S] = LocalAgentProc

    Signal*[S] = AgentProcTy[S]
    SignalTypes* = distinct object
    LocalSignalTypes* = distinct object

type SubscriptionEntry* = tuple[signal: SigilName, subscription: Subscription]

when not defined(nimony):
  proc `=destroy`*(delivery: var AgentDelivery) =
    `=destroy`(delivery.remote)
    `=destroy`(delivery.owner)
    deinitLock(delivery.lock)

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
  when defined(nimony):
    if subscription.active != nil:
      subscription.active[] = false
  elif not sigilsSlotEnvDisabled:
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

when not defined(nimony):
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

  method removeSubscriptionsFor*(
      self: Agent, subscriber: WeakRef[Agent]
  ) {.base, gcsafe, raises: [].} =
    debugPrint "   removeSubscriptionsFor:agent: ", " self:id: ",
        $self.unsafeWeakRef()
    ## Route's an rpc request.
    for idx in countdown(self.subcriptions.len() - 1, 0):
      debugPrint "   removeSubscriptionsFor subs sig: ", $self.subcriptions[idx].signal
      if self.subcriptions[idx].subscription.tgt == subscriber:
        self.subcriptions[idx].subscription.invalidateConnectionState()
        self.subcriptions.delete(idx)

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
    for agent in listening:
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

when defined(nimony):
  proc unsafeSignalDescriptor*[A](name: SigilName,
      key: pointer): SignalDescriptor[A] =
    ## Associate a generated signal identity with its payload type.
    SignalDescriptor[A](name: name, key: key)

  proc initLocalCall*[S, A](source: S, signal: SignalDescriptor[A],
      args: sink A): SigilLocalCall[S, A] =
    SigilLocalCall[S, A](source: source, procName: signal.name, key: signal.key,
      origin: Agent(source).getSigilId(), args: args)

  proc unsafeLocalSubscription*[A](signal: SignalDescriptor[A],
      target: WeakRef[Agent], slot: LocalAgentProc): Subscription =
    ## The generated slot must accept the receiver and payload represented here.
    Subscription(tgt: target, signalKey: signal.key, directSlot: slot)

  proc hasSignalIdentity*[S, A](call: SigilLocalCall[S, A]): bool =
    call.key != nil

  proc matchesSignal*[S, A](sub: Subscription, call: SigilLocalCall[S, A]): bool =
    sub.signalKey == call.key

  proc unsafeWeakRef*[T](agent: T, create = true): WeakRef[T] =
    let address = cast[pointer](agent)
    weakRef[T](Agent(agent).lifetime, address, create)

  proc destroyAgent*(agent: var AgentObj) =
    ## Release the connection state from a custom Agent destructor.
    agent.lifetime.invalidate()
    agent.subcriptions = @[]

  proc isConnected*(sub: Subscription): bool =
    sub.active != nil and sub.active[] and not sub.tgt.isNil

proc hash*(a: Agent): Hash =
  when defined(nimony):
    hash(int(a.getSigilId()))
  else:
    hash(a.getSigilId())

when not defined(nimony):
  method hasConnections*(self: Agent): bool {.base, gcsafe, raises: [].} =
    self.subcriptions.len() != 0 or self.listening.len() != 0

func useLinearSubscriptionScan(subsLen: int): bool {.inline.} =
  sigilsSubscriptionBinarySearchThreshold > 0 and
    subsLen < sigilsSubscriptionBinarySearchThreshold

func lowerBoundSubscription(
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

func upperBoundSubscription(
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

iterator getSubscriptions*(subs: seq[SubscriptionEntry],
    sig: SigilName): lent Subscription =
  if useLinearSubscriptionScan(subs.len):
    for sub in subscriptionsForSignalLinear(subs, sig):
      yield sub
  elif sig == AnySigilName:
    for sub in subscriptionsForSignal(subs, sig):
      yield sub
  elif compareSigilName(AnySigilName, sig) <= 0:
    for sub in subscriptionsForSignal(subs, AnySigilName):
      yield sub
    for sub in subscriptionsForSignal(subs, sig):
      yield sub
  else:
    for sub in subscriptionsForSignal(subs, sig):
      yield sub
    for sub in subscriptionsForSignal(subs, AnySigilName):
      yield sub

when not defined(nimony):
  iterator getSubscriptions*(obj: Agent, sig: SigilName): lent Subscription =
    for sub in getSubscriptions(obj.subcriptions, sig):
      yield sub

when not defined(nimony):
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
  when defined(nimony):
    result = a.signalKey == b.signalKey and a.directSlot == b.directSlot
  else:
    if a.packedSlot.isNil and b.packedSlot.isNil:
      result = a.directSlot == b.directSlot
    else:
      result = a.packedSlot == b.packedSlot
    when not sigilsSlotEnvDisabled:
      result = result and a.envSlot == b.envSlot and a.env == b.env

proc sameSubscription*(a, b: Subscription): bool =
  a.tgt == b.tgt and sameHandler(a, b)

when not defined(nimony):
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
      when not defined(nimony):
        subs[idx].subscription.mergeDeliveryMetadata(subscription)
      return false
    idx.inc()
  when defined(nimony):
    var entry = subscription
    new(entry.active)
    entry.active[] = true
    subs.add((sig, entry))
    var last = subs.len - 1
    while last > idx:
      swap(subs[last], subs[last - 1])
      dec last
  else:
    subs.insert((sig, subscription), idx)
  true

proc removeMatchingSubscriptions(
    self: Agent, sig: SigilName, subscription: Subscription
): bool =
  result = false
  let first = lowerBoundSubscription(self.subcriptions, sig)
  var idx = upperBoundSubscription(self.subcriptions, sig)
  while idx > first:
    dec idx
    if self.subcriptions[idx].subscription.sameSubscription(subscription):
      self.subcriptions[idx].subscription.invalidateConnectionState()
      self.subcriptions.delete(idx)
      result = true

when defined(nimony):
  proc pruneSubscriptions*(agent: Agent) =
    var kept = 0
    for index in 0..<agent.subcriptions.len:
      if agent.subcriptions[index].subscription.isConnected:
        if kept != index:
          agent.subcriptions[kept] = agent.subcriptions[index]
        inc kept
    agent.subcriptions.setLen(kept)

  proc addSubscription*(agent: Agent, sig: SigilName,
      subscription: Subscription) =
    if subscription.tgt.isNil or subscription.signalKey == nil or
        subscription.directSlot == nil:
      panic("connect requires a live receiver and declared signal and slot")
    agent.pruneSubscriptions()
    discard addSubscriptionSorted(agent.subcriptions, sig, subscription)

  proc hasSubscription*(agent: Agent, sig: SigilName,
      subscription: Subscription): bool =
    var index = lowerBoundSubscription(agent.subcriptions, sig)
    while index < agent.subcriptions.len and agent.subcriptions[index].signal == sig:
      let candidate = agent.subcriptions[index].subscription
      if candidate.isConnected and candidate.sameSubscription(subscription):
        return true
      inc index
    false

  proc delSubscription*(agent: Agent, sig: SigilName,
      subscription: Subscription) =
    discard removeMatchingSubscriptions(agent, sig, subscription)

when not defined(nimony):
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

  method delSubscription*(
      self: Agent, sig: SigilName, tgt: WeakRef[Agent], slot: AgentProc
  ) {.base, gcsafe, raises: [].} =
    var
      subsFound: int
      subsDeleted: int

    if useLinearSubscriptionScan(self.subcriptions.len):
      for idx in countdown(self.subcriptions.len() - 1, 0):
        if self.subcriptions[idx].signal == sig and
            self.subcriptions[idx].subscription.tgt == tgt:
          subsFound.inc()
          if slot == nil or self.subcriptions[idx].subscription.packedSlot == slot:
            subsDeleted.inc()
            self.subcriptions[idx].subscription.invalidateConnectionState()
            self.subcriptions.delete(idx)
    else:
      let first = lowerBoundSubscription(self.subcriptions, sig)
      var idx = upperBoundSubscription(self.subcriptions, sig)
      while idx > first:
        idx.dec()
        if self.subcriptions[idx].signal == sig and
            self.subcriptions[idx].subscription.tgt == tgt:
          subsFound.inc()
          if slot == nil or self.subcriptions[idx].subscription.packedSlot == slot:
            subsDeleted.inc()
            self.subcriptions[idx].subscription.invalidateConnectionState()
            self.subcriptions.delete(idx)

    if subsFound == subsDeleted:
      tgt[].delListener(self.unsafeWeakRef().asAgent())

  method delSubscription*(
      self: Agent, sig: SigilName, subscription: Subscription
  ) {.base, gcsafe, raises: [].} =
    let deleted = removeMatchingSubscriptions(self, sig, subscription)
    if deleted and not procCall hasSubscription(self, sig, subscription.tgt):
      subscription.tgt[].delListener(self.unsafeWeakRef().asAgent())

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
            $item.subscription.tgt & " slot: " & slotDebugName(
                item.subscription)
      brightPrint fgMagenta, "\t listening:", ""
      for listening in agent.listening:
        brightPrint fgRed, "\t\t listen: ", $listening
