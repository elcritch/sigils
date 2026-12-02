when defined(nimony):
  {.feature: "untyped", feature: "lenientnils".}
  import agents
  import slots
  export agents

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

else:
  import std/[macros, options]
  import std/times

  import slots

  import agents

  export agents
  export times

  proc getSignalName*(signal: NimNode): NimNode =
    # echo "getSignalName: ", signal.treeRepr
    if signal.kind in [nnkClosedSymChoice, nnkOpenSymChoice]:
      result = newStrLitNode signal[0].strVal
    else:
      result = newStrLitNode signal.strVal
      # echo "getSignalName:result: ", result.treeRepr

  macro signalName*(signal: untyped): SigilName =
    let sig = getSignalName(`signal`)
    result = quote do: toSigilName(`sig`)

  proc splitNamesImpl(slot: NimNode): Option[(NimNode, NimNode)] =
    # echo "splitNamesImpl: ", slot.treeRepr
    if slot.kind == nnkCall and slot[0].kind == nnkDotExpr:
      return splitNamesImpl(slot[0])
    elif slot.kind == nnkCall:
      result = some (slot[1].copyNimTree, slot[0].copyNimTree)
    elif slot.kind == nnkDotExpr:
      result = some (slot[0].copyNimTree, slot[1].copyNimTree)
    # echo "splitNamesImpl:res: ", result.repr

  macro signalType*(s: untyped): auto =
    ## gets the type of the signal without
    ## the Agent proc type
    ##
    let p = s.getTypeInst
    # echo "\nsignalType: ", p.treeRepr
    # echo "signalType: ", p.repr
    # echo "signalType:orig: ", s.treeRepr
    if p.kind == nnkNone:
      error("cannot determine type of: " & repr(p), p)
    if p.kind == nnkSym and p.repr == "none":
      error("cannot determine type of: " & repr(p), p)
    let obj =
      if p.kind == nnkProcTy:
        p[0]
      else:
        p[0]
    # echo "signalType:p0: ", obj.repr
    result = nnkTupleConstr.newNimNode()
    for arg in obj[2 ..^ 1]:
      result.add arg[1]

  proc getAgentProcTy*[T](tp: AgentProcTy[T]): T =
    discard

  type
    SignalHandle = concept value
      value is distinct
      RootRef(value) is RootRef
    SignalEndpoint = Agent | SignalHandle

  template checkSignalTypes*[T; A: SignalEndpoint](
      a: A,
      signal: typed,
      b: typed,
      slot: Signal[T],
      acceptVoidSlot: static bool = false,
  ): void =
    block:
      ## statically verify signal / slot types match
      template signalPayload(sourceType: typedesc): untyped =
        mixin binnyOpaqueBaseType
        when compiles(binnyOpaqueBaseType(sourceType)) and
            not compiles(SignalTypes.`signal`(sourceType)):
          signalPayload(binnyOpaqueBaseType(sourceType))
        else:
          SignalTypes.`signal`(sourceType)

      var signalType {.used, inject.}: typeof(signalPayload(typeof(a)))
      var slotType {.used, inject.}: typeof(getAgentProcTy(slot))
      when acceptVoidSlot and slotType is tuple[]:
        discard
      elif compiles(signalType = slotType):
        discard # don't need compile check when compiles
      else:
        signalType = slotType # let the compiler show the type mismatches

  template connect*[T; A, B: SignalEndpoint](
      a: A,
      signal: typed,
      b: B,
      slot: Signal[T],
      acceptVoidSlot: static bool = false,
  ): void =
    ## Connect `b` to receive events from `a`. Both endpoints can be agents
    ## or handles that can be implicitly converted to agents.
    ##
    runnableExamples:
      type
        Updater* = ref object of Agent

        Counter* = ref object of Agent
          value: int

      proc valueChanged*(tp: Counter, val: int) {.signal.}

      proc setValue*(self: Counter, value: int) {.slot.} =
        echo "setValue! ", value
        if self.value != value:
          self.value = value

      var
        a = Updater.new()
        a = Counter.new()
      connect(a, valueChanged, b, setValue)
      emit a.valueChanged(137) #=> prints "setValue! 137"

    block:
      checkSignalTypes(a, signal, b, slot, acceptVoidSlot)
      signalAgent(a).addSubscription(signalName(signal), signalAgent(b), slot)

  template connect*[A, B: SignalEndpoint](
      a: A,
      signal: typed,
      b: B,
      slot: untyped,
      acceptVoidSlot: static bool = false,
  ): void =
    block:
      let packedAgentSlot = `slot`(typeof(b))
      let directAgentSlot: LocalAgentProc =
        when compiles(`slot`(LocalSignalTypes, typeof(b))):
          `slot`(LocalSignalTypes, typeof(b))
        else:
          nil
      checkSignalTypes(a, signal, b, packedAgentSlot, acceptVoidSlot)
      let sourceAgent = signalAgent(a)
      let targetAgent = signalAgent(b)
      sourceAgent.addSubscription(
        signalName(signal), targetAgent, packedAgentSlot, directAgentSlot
      )
      when compiles(`slot`(LocalSignalTypes, typeof(b), LocalSlotCloneInfo)):
        # Preserve the legacy virtual hook above. Only sink slots have additional
        # metadata to install; ordinary/repeated reactive connections need no scan.
        sourceAgent.updateSubscriptionDelivery(
          signalName(signal),
          Subscription(
            tgt: targetAgent.unsafeWeakRef().toKind(Agent),
            packedSlot: packedAgentSlot,
            directSlot: directAgentSlot,
            directSlotClone: `slot`(LocalSignalTypes, typeof(b),
                LocalSlotCloneInfo),
          ),
        )

  template connected*(a: SignalEndpoint, signal: typed): bool =
    if signalAgent(a).hasSubscription(signalName(signal)):
      echo "CONNECTED: "
      true
    else:
      false

  template connected*[A, B: SignalEndpoint](
      a: A,
      signal: typed,
      b: B,
  ): bool =
    let sn = signalName(signal).toSigilName()
    if signalAgent(a).hasSubscription(sn, signalAgent(b)):
      true
    else:
      false

  template connected*[A, B: SignalEndpoint](
      a: A,
      signal: typed,
      b: B,
      slots: untyped,
  ): bool =
    let agentSlot = `slots`(typeof(b))
    let sn = signalName(signal).toSigilName()
    if signalAgent(a).hasSubscription(sn, signalAgent(b), agentSlot):
      true
    else:
      false

  template disconnect*[T; A, B: SignalEndpoint](
      a: A,
      signal: typed,
      b: B,
      slot: Signal[T],
      acceptVoidSlot: static bool = false,
  ): void =
    ## disconnect
    block:
      signalAgent(a).delSubscription(signalName(signal), signalAgent(b), slot)

  template disconnect*[A, B: SignalEndpoint](
      a: A,
      signal: typed,
      b: B,
      slot: untyped,
  ): void =
    ## disconnect
    block:
      let agentSlot = `slot`(typeof(b))
      signalAgent(a).delSubscription(signalName(signal), signalAgent(b), agentSlot)

  template disconnect*[A, B: SignalEndpoint](
      a: A,
      signal: typed,
      b: B,
  ): void =
    ## disconnect
    block:
      signalAgent(a).delSubscription(signalName(signal), signalAgent(b), nil)
