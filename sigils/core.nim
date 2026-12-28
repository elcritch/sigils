import private/typeidentity
import std/locks

import signals
import slots
import agents
import actors

when defined(sigilsDebug):
  from system/ansi_c import c_raise

export signals, slots, agents

method callMethod*(
    ctx: Agent, req: sink SigilRequest, slot: AgentProc
): SigilResponse {.base, gcsafe, effectsOf: slot.} =
  ## Route a sigil request.
  debugPrint "callMethod: normal: ",
    $ctx.unsafeWeakRef().asAgent(),
    " slot: ",
    repr(slot)

  if slot.isNil:
    let msg = $req.procName & " is not a registered sigil method."
    let err = SigilError(code: METHOD_NOT_FOUND, msg: msg)
    result = wrapResponseError(req.origin, err)
  else:
    slot(ctx, req.params)
    let res = rpcPack(true)

    result = SigilResponse(kind: Response, id: req.origin.int, result: res)

when not sigilsSlotEnvDisabled:
  method callMethod*(
      ctx: Agent, req: sink SigilRequest, subscription: Subscription
  ): SigilResponse {.base, gcsafe.} =
    ## Route a sigil request through a static slot or an env-backed closure slot.
    if subscription.envSlot.isNil:
      {.cast(gcsafe).}:
        result = ctx.callMethod(ensureMove(req), subscription.packedSlot)
    else:
      {.cast(gcsafe).}:
        subscription.envSlot(ctx, req.params, subscription.env)
      let res = rpcPack(true)
      result = SigilResponse(kind: Response, id: req.origin.int, result: res)

binnyNamedTypesDeclaredIn(sigilsTypeSourceRoot & "core.nim", ["AgentSlotError"]):
  type
    AgentSlotError* = object of CatchableError


proc checkSlotResponse(res: SigilResponse) =
  when defined(nimscript) or defined(useJsonSerde):
    discard
  elif sigilsCborSerdeEnabled:
    discard
  else:
    variantMatch case res.result.payload as u
    of SigilError:
      raise newException(AgentSlotError, $u.code & " msg: " & u.msg)
    else:
      discard

proc deliverSubscription*(
    sub: Subscription, req: sink SigilRequest, consumes = false
): SigilResponse =
  var ownedReq = ensureMove(req)
  if consumes:
    ownedReq.params.markConsumedDelivery()
  if not sub.endpoint.isNil:
    if not sub.endpoint.isAlive:
      return
    if not sub.endpoint[].dispatchSubscription.isNil:
      when not sigilsSlotEnvDisabled:
        return sub.endpoint[].dispatchSubscription(
          sub.endpoint, ensureMove(ownedReq), sub.packedSlot, sub.envSlot, sub.env
        )
      else:
        return sub.endpoint[].dispatchSubscription(
          sub.endpoint, ensureMove(ownedReq), sub.packedSlot, nil, nil
        )
    if not sub.endpoint[].dispatch.isNil:
      return sub.endpoint[].dispatch(sub.endpoint, ensureMove(ownedReq),
          sub.packedSlot)
  when sigilsSlotEnvDisabled:
    result = sub.tgt[].callMethod(ensureMove(ownedReq), sub.packedSlot)
  else:
    result = sub.tgt[].callMethod(ensureMove(ownedReq), sub)

type
  SubscriptionVisitor = proc(
    sub: Subscription, isLast: bool, context: pointer
  ) {.nimcall, gcsafe.}
    ## Delivers one subscription. `context` points at the caller's delivery state.

  LocalPayloadPacker = proc(
    args: pointer, consume: bool, mode: CloneMode
  ): SigilParams {.nimcall, gcsafe.}

  PackedDelivery = object
    req: ptr SigilRequest
    consumeLast: bool

  LocalDelivery = object
    procName: SigilName
    origin: SigilId
    args: pointer
    pack: LocalPayloadPacker

proc forEachSubscription(
    obj: Agent, sig: SigilName, visit: SubscriptionVisitor, context: pointer
) {.noinline, gcsafe.} =
  ## Visit `obj`'s subscriptions to `sig`, flagging the final one.
  # The only expansion of the getSubscriptions iterator on the delivery paths.
  var
    pendingSubscription: Subscription
    hasPendingSubscription = false
  for subscription in obj.getSubscriptions(sig):
    # Snapshot the lookahead before the pending slot can mutate the source sequence.
    var nextSubscription = subscription
    if hasPendingSubscription:
      visit(pendingSubscription, false, context)
    # Release the previous snapshot when nextSubscription goes out of scope.
    swap(pendingSubscription, nextSubscription)
    hasPendingSubscription = true
  if hasPendingSubscription:
    visit(pendingSubscription, true, context)

proc forEachSubscription(
    subs: openArray[Subscription], visit: SubscriptionVisitor, context: pointer
) {.noinline, gcsafe.} =
  ## Visit a snapshot of subscriptions, flagging the final one.
  for i in 0 ..< subs.len:
    visit(subs[i], i == subs.high, context)

proc actorSubscriptions(actor: AgentActor, sig: SigilName): seq[Subscription] =
  ## Snapshot an actor's subscriptions to `sig` under its lock.
  actor.ensureActorReady()
  withLock actor.lock:
    for sub in actor.getSubscriptions(sig):
      result.add(sub)

proc deliverPackedSubscription(
    sub: Subscription, isLast: bool, context: pointer
) {.nimcall, gcsafe.} =
  let delivery = cast[ptr PackedDelivery](context)
  let consumes = isLast and delivery.consumeLast
  {.cast(gcsafe).}:
    var subReq =
      if consumes:
        move(delivery.req[])
      else:
        delivery.req[].clone(sub.cloneMode)
    let res = deliverSubscription(sub, ensureMove(subReq), consumes)
    checkSlotResponse(res)

proc callSlotsPacked(obj: Agent, req: var SigilRequest, consumeLast: bool) =
  # Copy the name: the final delivery may move the request.
  let procName = req.procName
  var delivery = PackedDelivery(req: addr req, consumeLast: consumeLast)
  if obj of AgentActor:
    let subs = AgentActor(obj).actorSubscriptions(procName)
    forEachSubscription(subs, deliverPackedSubscription, addr delivery)
  else:
    obj.forEachSubscription(procName, deliverPackedSubscription, addr delivery)

proc packLocalPayload[A](
    args: pointer, consume: bool, mode: CloneMode
): SigilParams {.nimcall, gcsafe.} =
  let payload = cast[ptr A](args)
  if consume:
    result = rpcPack(move(payload[]))
  else:
    result = rpcPack(payload[].cloneForDelivery(mode))

proc deliverLocalSubscription(
    sub: Subscription, isLast: bool, context: pointer
) {.nimcall, gcsafe.} =
  let delivery = cast[ptr LocalDelivery](context)
  {.cast(gcsafe).}:
    if not sub.directSlot.isNil and not sub.endpoint.hasDispatcher():
      if sub.endpoint.isNil or sub.endpoint.isAlive:
        if isLast or sub.directSlotClone.isNil:
          sub.directSlot(sub.tgt[], delivery.args)
        else:
          sub.directSlotClone(sub.tgt[], delivery.args, sub.cloneMode)
    else:
      var req = SigilRequest(
        kind: Request, procName: delivery.procName, origin: delivery.origin,
        params: delivery.pack(delivery.args, isLast, sub.cloneMode),
      )
      let res = deliverSubscription(sub, ensureMove(req), isLast)
      checkSlotResponse(res)

method callSlots*(obj: Agent, req: sink SigilRequest) {.base, gcsafe.} =
  var ownedReq = ensureMove(req)
  obj.callSlotsPacked(ownedReq, consumeLast = true)

method callSlotsCopy*(obj: Agent, req: SigilRequest) {.base, gcsafe.} =
  ## Dispatch a reusable packed request without consuming its payload.
  var ownedReq = req
  obj.callSlotsPacked(ownedReq, consumeLast = false)

proc emitLocalPayload(
    obj: Agent, procName: SigilName, origin: SigilId, args: pointer,
    pack: LocalPayloadPacker
) {.noinline, gcsafe.} =
  ## Deliver a borrowed local payload. Shared by every local signal type.
  # A sole local slot needs no lookahead snapshot. Borrow its entry only until
  # the call: a slot may disconnect itself or destroy the receiver, so nothing
  # in this entry may be read after invoking it. Actors and proxy dispatch keep
  # the owning snapshots used by the general delivery path.
  if not (obj of AgentActor) and obj.subcriptions.len == 1:
    let entry {.cursor.} = obj.subcriptions[0]
    if entry.signal == procName or entry.signal == AnySigilName:
      let sub {.cursor.} = entry.subscription
      if not sub.directSlot.isNil and not sub.endpoint.hasDispatcher():
        if sub.endpoint.isNil or sub.endpoint.isAlive:
          {.cast(gcsafe).}:
            sub.directSlot(sub.tgt[], args)
        return
  # The shared dispatcher consumes this borrowed pointer synchronously. Queued
  # deliveries receive an owned SigilParams, never the stack pointer.
  var delivery =
    LocalDelivery(procName: procName, origin: origin, args: args, pack: pack)
  if obj of AgentActor:
    let subs = AgentActor(obj).actorSubscriptions(procName)
    forEachSubscription(subs, deliverLocalSubscription, addr delivery)
  else:
    obj.forEachSubscription(procName, deliverLocalSubscription, addr delivery)

proc callSlotsLocal*[A](
    obj: Agent, procName: SigilName, origin: SigilId, args: var A
) {.inline, gcsafe.} =
  ## Deliver `args` to `obj`'s local subscriptions. Slots may move from `args`.
  emitLocalPayload(obj, procName, origin, addr args, packLocalPayload[A])

proc emit*(call: (Agent | WeakRef[Agent], SigilRequest)) =
  var (obj, req) = call
  when obj is WeakRef[Agent]:
    obj[].callSlotsCopy(req)
  else:
    obj.callSlotsCopy(req)

proc emit*[T: Agent, A](call: sink SigilLocalCall[T, A]) =
  # Slots move from the owned argument tuple in place; `call` is destroyed once.
  Agent(call.source).callSlotsLocal(call.procName, call.origin, call.args)

proc emit*[T: Agent, A](call: sink SigilLocalCall[WeakRef[T], A]) =
  Agent(call.source[]).callSlotsLocal(call.procName, call.origin, call.args)
