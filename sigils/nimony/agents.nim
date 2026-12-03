{.feature: "lenientnils".}

import std/hashes
import ./[sigilnames, weakrefs]

export sigilnames, weakrefs

const sigilsSubscriptionBinarySearchThreshold {.intdefine.} = 16

type
  LocalAgentInvocation* = tuple[receiver, args: pointer]
  LocalAgentProc* = proc(call: LocalAgentInvocation) {.nimcall.}

  SigilLocalCall*[S, A] = object
    source*: S
    procName*: SigilName
    origin*: SigilId
    args*: A
    key: pointer

  SignalDescriptor*[A] = object
    ## A generated signal name paired with its argument tuple type.
    name*: SigilName
    key: pointer

  Subscription* = object
    tgt*: WeakRef[Agent]
    directSlot*: LocalAgentProc
    signalKey: pointer
    active: ref bool

  AgentObj = object of RootObj
    subcriptions*: seq[SubscriptionEntry]
    lifetime: WeakRefOwner

  Agent* = ref object of AgentObj
  SubscriptionEntry* = tuple[signal: SigilName, subscription: Subscription]

proc invalidateConnectionState*(subscription: Subscription) {.inline.} =
  if subscription.active != nil:
    subscription.active[] = false

proc getSigilId*[T: Agent](a: WeakRef[T]): SigilId =
  cast[SigilId](a.toPtr())

proc getSigilId*(a: Agent): SigilId =
  cast[SigilId](cast[pointer](a))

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
  hash(int(a.getSigilId()))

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

proc sameSubscription*(a, b: Subscription): bool =
  a.tgt == b.tgt and a.signalKey == b.signalKey and a.directSlot == b.directSlot

proc addSubscriptionSorted*(
    subs: var seq[SubscriptionEntry], sig: SigilName, subscription: Subscription
): bool {.gcsafe, raises: [].} =
  var idx = lowerBoundSubscription(subs, sig)
  while idx < subs.len and subs[idx].signal == sig:
    if subs[idx].subscription.sameSubscription(subscription):
      return false
    idx.inc()
  var entry = subscription
  new(entry.active)
  entry.active[] = true
  subs.add((sig, entry))
  var last = subs.len - 1
  while last > idx:
    swap(subs[last], subs[last - 1])
    dec last
  true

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
  let first = lowerBoundSubscription(agent.subcriptions, sig)
  var idx = upperBoundSubscription(agent.subcriptions, sig)
  while idx > first:
    dec idx
    if agent.subcriptions[idx].subscription.sameSubscription(subscription):
      agent.subcriptions[idx].subscription.invalidateConnectionState()
      agent.subcriptions.delete(idx)
