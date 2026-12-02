when defined(nimony):
  {.feature: "lenientnils".}

import std/assertions
import sigils
import ./fixtures/localSignalCounters

when defined(nimony):
  import ./fixtures/localTextSignals

proc renamed(source: Counter[int], first, second: string) {.signal.} = discard
proc combined(target: Counter[string], left, right: string) {.slot.} =
  target.values.add(left & right)

proc ignored(target: Counter[int], value: string) {.slot.} =
  discard

type
  Monitor = ref object of Agent
    source: Counter[int]
    removed, added: Counter[int]

proc rewire(target: Monitor, value: int) {.slot.} =
  when defined(nimony):
    assert target.removed.values.len == 0, "rewire runs before the removed slot"
  disconnect(target.source, changed, target.removed, remember)
  assert not connected(target.source, changed, target.removed, remember),
    "disconnected slot disappeared from the live table"
  connect(target.source, changed, target.added, remember)

type
  ReceiverOwner = ref object of Agent
    when defined(nimony):
      receiver: nil SelfRemoving
    else:
      receiver: SelfRemoving
    calls: int

  SelfRemovingObj = object of Agent
    owner: ptr ReceiverOwner
    text: string

  SelfRemoving = ref SelfRemovingObj

var receiverDestructions {.threadvar.}: int

proc `=destroy`(target: var SelfRemovingObj) =
  destroyAgent(target)
  target.text = ""
  inc receiverDestructions

when defined(nimony):
  proc `=wasMoved`(target: var SelfRemovingObj) {.error.}

proc releaseSelf(target: SelfRemoving, value: int) {.slot.} =
  let owner = target.owner[]
  owner.receiver = nil
  assert receiverDestructions == 0, "the running slot keeps its receiver alive"
  owner.calls += target.text.len + value

block genericFanout:
  let source = Counter[int]()
  let first = Counter[int]()
  let second = Counter[int]()
  let unrelated = Counter[int]()
  connect(source, changed, first, remember)
  connect(source, changed, first, remember)
  connect(source, changed, second, remember)
  connect(source, reset, first, clear)
  assert connected(source, changed, first, remember), "registration is visible"
  assert not connected(unrelated, changed, first, remember), "registration is source-local"
  let call = source.changed(42)
  assert first.values.len == 0, "constructing a signal call does not emit it"
  emit call
  assert first.values == @[42] and second.values == @[42], "fanout deduplicates connections"
  emit source.reset()
  assert first.values.len == 0 and second.values == @[42], "reset reaches only its receiver"
  disconnect(source, changed, second, remember)
  disconnect(source, changed, second, remember)
  assert not connected(source, changed, second, remember), "repeated disconnect is safe"
  emit source.changed(7)
  assert first.values == @[7] and second.values == @[42], "disconnected slot receives no updates"

  when compiles(connect(source, changed, first, ignored)):
    {.error: "connect accepted mismatched payloads".}
  when compiles(connect(source, changed, first, clear)):
    {.error: "connect accepted mismatched arity".}

block groupedParameters:
  let source = Counter[int]()
  let receiver = Counter[string]()
  connect(source, renamed, receiver, combined)
  emit source.renamed("Nim", "ony")
  assert receiver.values == @["Nimony"], "grouped arguments preserve their order"

when defined(nimony):
  block sameNameAcrossModules:
    let source = Counter[int]()
    let numbers = Counter[int]()
    let text = Counter[string]()
    connect(source, changed, numbers, remember)
    connectText(source, text)
    emit source.changed(42)
    assert numbers.values == @[42] and text.values.len == 0,
      "int payload reaches only its matching slot"
    emitText(source, "second")
    assert numbers.values == @[42] and text.values == @["second"],
      "string payload reaches only its matching slot"

    let descriptor = changed(Counter[int])
    when compiles(SignalDescriptor[(string, )](name: descriptor.name,
        key: descriptor.key)):
      {.error: "signal identity must stay attached to its payload type".}

block reentrantChanges:
  let source = Counter[int]()
  let added = Counter[int]()
  let removed = Counter[int]()
  let monitor = Monitor(source: source, added: added, removed: removed)
  connect(source, changed, monitor, rewire)
  connect(source, changed, removed, remember)
  emit source.changed(1)
  assert added.values.len == 0, "new slot starts on the next emission"
  let previousCalls = removed.values.len
  when defined(nimony):
    assert previousCalls == 0, "disconnected slot is skipped during emission"
  emit source.changed(2)
  assert added.values == @[2] and removed.values.len == previousCalls,
    "next emission uses updated slots"

block receiverLifetime:
  let source = Counter[int]()
  block:
    let receiver = Counter[int]()
    connect(source, changed, receiver, remember)
    emit source.changed(4)
    assert receiver.values == @[4], "live scoped receiver sees the signal"
  emit source.changed(5)

  var owner = ReceiverOwner()
  block:
    let receiver = SelfRemoving(owner: addr owner, text: "alive")
    owner.receiver = receiver
    connect(source, changed, receiver, releaseSelf)
  emit source.changed(2)
  assert owner.receiver == nil and owner.calls == 7, "the slot finishes after releasing its owner"
  assert receiverDestructions == 1, "receiver is destroyed after the slot returns"
  emit source.changed(20)
  assert owner.calls == 7, "later emissions skip the destroyed receiver"
