## Synchronous, thread-local signals and slots on Nimony.

{.feature: "untyped", feature: "lenientnils".}

import ./agents
export agents

type
  EmptyArgs = object

  SlotDescriptor*[R, A] = object
    invoke: LocalAgentProc

proc makeSlot[R, A](invoke: LocalAgentProc): SlotDescriptor[R, A] =
  SlotDescriptor[R, A](invoke: invoke)

proc localSubscription*[R, A](signal: SignalDescriptor[A], target: R,
    slot: SlotDescriptor[R, A], create: bool): Subscription =
  unsafeLocalSubscription(signal, target.unsafeWeakRef(create).toKind(Agent), slot.invoke)

template expandSignal(
    declaration, emptyArgs, descriptor, callType, signalFactory,
        callFactory: untyped
): untyped {.plugin: "nimonyslots".}
template expandSlot(declaration, emptyArgs, descriptor, invocation,
    slotFactory: untyped):
    untyped {.plugin: "nimonyslots".}

template signal*(declaration: untyped): untyped =
  expandSignal(declaration, EmptyArgs, SignalDescriptor, SigilLocalCall,
      unsafeSignalDescriptor, initLocalCall)

template slot*(declaration: untyped): untyped =
  expandSlot(declaration, EmptyArgs, SlotDescriptor, LocalAgentInvocation, makeSlot)

proc connectLocal[R, A](source: Agent, signal: SignalDescriptor[A], target: R,
    slot: SlotDescriptor[R, A]) =
  if source == nil or Agent(target) == nil:
    panic("connect requires live agents")
  source.addSubscription(signal.name, localSubscription(signal, target, slot,
      create = true))

proc connectedLocal[R, A](source: Agent, signal: SignalDescriptor[A],
    target: R, slot: SlotDescriptor[R, A]): bool =
  if source == nil or Agent(target) == nil:
    return false
  source.hasSubscription(signal.name, localSubscription(signal, target, slot,
      create = false))

proc disconnectLocal[R, A](source: Agent, signal: SignalDescriptor[A],
    target: R, slot: SlotDescriptor[R, A]) =
  if source != nil and Agent(target) != nil:
    source.delSubscription(signal.name, localSubscription(signal, target,
        slot, create = false))

template connect*(source: typed, signal: untyped, target: typed,
    slot: untyped) =
  connectLocal(Agent(source), signal(typeof(source)), target, slot(typeof(target)))

template connected*(source: typed, signal: untyped, target: typed,
    slot: untyped): bool =
  connectedLocal(Agent(source), signal(typeof(source)), target, slot(typeof(target)))

template disconnect*(source: typed, signal: untyped, target: typed,
    slot: untyped) =
  disconnectLocal(Agent(source), signal(typeof(source)), target, slot(typeof(target)))

proc emit*[S, A](call: sink SigilLocalCall[S, A]) =
  ## Deliver synchronously in connection order, skipping expired subscriptions.
  let source = call.source
  if Agent(source) == nil or not call.hasSignalIdentity:
    panic("emit requires a signal from a live agent")
  Agent(source).pruneSubscriptions()
  # The snapshot preserves delivery order while slots change live connections.
  let snapshot = Agent(source).subcriptions
  let args = cast[pointer](unsafeAddr call.args)
  for sub in snapshot.getSubscriptions(call.procName):
    if sub.matchesSignal(call) and sub.isConnected:
      # The thunk retains the concrete receiver type for correct destruction.
      sub.directSlot((receiver: sub.tgt.toPtr(), args: args))
