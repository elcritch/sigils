{.feature: "lenientnils".}

import std/assertions
import sigils
import ./fixtures/counters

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
  disconnect(target.source, changed, target.removed, remember)
  connect(target.source, changed, target.added, remember)

type
  ReceiverOwner = ref object of Agent
    receiver: nil SelfRemoving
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

proc `=wasMoved`(target: var SelfRemovingObj) {.error.}

proc releaseSelf(target: SelfRemoving, value: int) {.slot.} =
  let owner = target.owner[]
  owner.receiver = nil
  assert receiverDestructions == 0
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
  assert connected(source, changed, first, remember)
  assert not connected(unrelated, changed, first, remember)
  let call = source.changed(42)
  assert first.values.len == 0
  emit call
  assert first.values == @[42] and second.values == @[42]
  emit source.reset()
  assert first.values.len == 0 and second.values == @[42]
  disconnect(source, changed, second, remember)
  disconnect(source, changed, second, remember)
  assert not connected(source, changed, second, remember)
  emit source.changed(7)
  assert first.values == @[7] and second.values == @[42]

  when compiles(connect(source, changed, first, ignored)):
    {.error: "connect accepted mismatched payloads".}
  when compiles(connect(source, changed, first, clear)):
    {.error: "connect accepted mismatched arity".}

block groupedParameters:
  let source = Counter[int]()
  let receiver = Counter[string]()
  connect(source, renamed, receiver, combined)
  emit source.renamed("Nim", "ony")
  assert receiver.values == @["Nimony"]

block reentrantChanges:
  let source = Counter[int]()
  let added = Counter[int]()
  let removed = Counter[int]()
  let monitor = Monitor(source: source, added: added, removed: removed)
  connect(source, changed, monitor, rewire)
  connect(source, changed, removed, remember)
  emit source.changed(1)
  assert added.values.len == 0 and removed.values.len == 0
  emit source.changed(2)
  assert added.values == @[2] and removed.values.len == 0

block receiverLifetime:
  let source = Counter[int]()
  block:
    let receiver = Counter[int]()
    connect(source, changed, receiver, remember)
    emit source.changed(4)
    assert receiver.values == @[4]
  emit source.changed(5)

  var owner = ReceiverOwner()
  block:
    let receiver = SelfRemoving(owner: addr owner, text: "alive")
    owner.receiver = receiver
    connect(source, changed, receiver, releaseSelf)
  emit source.changed(2)
  assert owner.receiver == nil and owner.calls == 7
  assert receiverDestructions == 1
  emit source.changed(20)
  assert owner.calls == 7
