## Synchronous, thread-local signals for Nimony.

{.feature: "untyped", feature: "lenientnils".}

type
  Receiver = ref object
    # A connection keeps this token alive independently of the Agent.
    address: pointer

  ReceiverLifetime = object
    receiver: Receiver

  SlotInvocation = tuple[receiver: pointer, args: pointer]
  EmptyArgs = object

  SlotProc = proc(call: SlotInvocation) {.nimcall.}

  Subscription = ref object
    signal: pointer
    receiver: Receiver
    slot: SlotProc
    connected: bool

  AgentObj = object of RootObj
    lifetime: ReceiverLifetime
    subscriptions: seq[Subscription]

  Agent* = ref object of AgentObj

  SignalDescriptor*[A] = object
    # Each signal declaration has a unique address per specialization.
    key: pointer

  SlotDescriptor*[R, A] = object
    invoke: SlotProc

  SigilLocalCall*[A] = object
    source: Agent
    signal: SignalDescriptor[A]
    args: A

proc `=destroy`(lifetime: ReceiverLifetime) =
  if lifetime.receiver != nil:
    lifetime.receiver.address = nil
    `=destroy`(lifetime.receiver)

proc `=wasMoved`(lifetime: var ReceiverLifetime) =
  `=wasMoved`(lifetime.receiver)

proc `=copy`(dest: var ReceiverLifetime, source: ReceiverLifetime) {.error.}
proc `=dup`(source: ReceiverLifetime): ReceiverLifetime {.error.}

proc destroyAgent*(agent: var AgentObj) =
  ## Release the connection state from a custom Agent destructor.
  if agent.lifetime.receiver != nil:
    agent.lifetime.receiver.address = nil
    agent.lifetime.receiver = nil
  agent.subscriptions = @[]

proc makeSignal[A](key: pointer): SignalDescriptor[A] =
  SignalDescriptor[A](key: key)

proc makeSlot[R, A](invoke: SlotProc): SlotDescriptor[R, A] =
  SlotDescriptor[R, A](invoke: invoke)

proc makeCall[S, A](source: S, signal: SignalDescriptor[A],
    args: sink A): SigilLocalCall[A] =
  SigilLocalCall[A](source: Agent(source), signal: signal, args: args)

template expandSignal(
    declaration, emptyArgs, descriptor, callType, signalFactory,
        callFactory: untyped
): untyped {.plugin: "private/nimonyslots".}
template expandSlot(declaration, emptyArgs, descriptor, invocation,
    slotFactory: untyped): untyped
    {.plugin: "private/nimonyslots".}

template signal*(declaration: untyped): untyped =
  expandSignal(declaration, EmptyArgs, SignalDescriptor, SigilLocalCall,
      makeSignal, makeCall)

template slot*(declaration: untyped): untyped =
  expandSlot(declaration, EmptyArgs, SlotDescriptor, SlotInvocation, makeSlot)

proc isConnected(sub: Subscription): bool =
  sub.connected and sub.receiver.address != nil

proc pruneSubscriptions(source: Agent) =
  var kept = 0
  for index in 0..<source.subscriptions.len:
    if source.subscriptions[index].isConnected:
      if kept != index:
        source.subscriptions[kept] = source.subscriptions[index]
      inc kept
  source.subscriptions.setLen(kept)

proc findSubscription(source: Agent, key: pointer, target: Agent,
    slot: SlotProc): Subscription =
  if source != nil and target != nil and target.lifetime.receiver != nil:
    for index in 0..<source.subscriptions.len:
      let sub = source.subscriptions[index]
      if sub.isConnected and sub.signal == key and
          sub.receiver == target.lifetime.receiver and sub.slot == slot:
        return sub
  nil

proc connectSlot[R, A](source: Agent, signal: SignalDescriptor[A], receiver: R,
    slot: SlotDescriptor[R, A]) =
  let target = Agent(receiver)
  if source == nil or target == nil or signal.key == nil or slot.invoke == nil:
    panic("connect requires live agents and declared signals and slots")
  source.pruneSubscriptions()
  if findSubscription(source, signal.key, target, slot.invoke) != nil:
    return
  if target.lifetime.receiver == nil:
    target.lifetime.receiver = Receiver(address: cast[pointer](target))
  source.subscriptions.add Subscription(
    signal: signal.key, receiver: target.lifetime.receiver, slot: slot.invoke,
    connected: true)

proc hasSlot[R, A](source: Agent, signal: SignalDescriptor[A], target: R,
    slot: SlotDescriptor[R, A]): bool =
  findSubscription(source, signal.key, Agent(target), slot.invoke) != nil

proc disconnectSlot[R, A](source: Agent, signal: SignalDescriptor[A], target: R,
    slot: SlotDescriptor[R, A]) =
  let sub = findSubscription(source, signal.key, Agent(target), slot.invoke)
  if sub != nil:
    sub.connected = false
    source.pruneSubscriptions()

template connect*(source: typed, signal: untyped, target: typed,
    slot: untyped) =
  ## Connect matching payload types. Connecting the same slot twice is idempotent.
  connectSlot(Agent(source), signal(typeof(source)), target, slot(typeof(target)))

template connected*(source: typed, signal: untyped, target: typed,
    slot: untyped): bool =
  hasSlot(Agent(source), signal(typeof(source)), target, slot(typeof(target)))

template disconnect*(source: typed, signal: untyped, target: typed,
    slot: untyped) =
  disconnectSlot(Agent(source), signal(typeof(source)), target, slot(typeof(target)))

proc emit*[A](call: sink SigilLocalCall[A]) =
  ## Deliver in connection order. Disconnected or destroyed receivers are skipped.
  ## Connections made during delivery take effect on the next emission.
  let source = call.source
  if source == nil or call.signal.key == nil:
    panic("emit requires a signal from a live agent")
  source.pruneSubscriptions()
  # Snapshot the order. The shared entries still reflect disconnects.
  var snapshot: seq[Subscription] = @[]
  for index in 0..<source.subscriptions.len:
    let sub = source.subscriptions[index]
    if sub.signal == call.signal.key:
      snapshot.add sub
  let args = unsafeAddr call.args
  for sub in snapshot:
    if sub.isConnected:
      sub.slot((receiver: sub.receiver.address, args: cast[pointer](args)))
