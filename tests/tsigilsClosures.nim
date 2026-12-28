import sigils/agents

when not sigilsClosuresEnabled:
  {.error: "tests/tsigilsClosures.nim requires a sigils closures define".}

import std/[monotimes, os, unittest]

import sigils/core
import sigils/closures
import sigils/threads

import tclosures

type ClosureFlagCounter = ref object of Agent
  value: int
  avg: int

type ClosureFlagSource = ref object of Agent
  destroyed: ptr bool

type ClosureActor = ref object of AgentActor
  value: int

proc `=destroy`(source: var typeof(ClosureFlagSource()[])) =
  if not source.destroyed.isNil:
    source.destroyed[] = true
  destroyAgent(source)

proc valueChanged(self: ClosureFlagCounter, value: int) {.signal.}
proc valueChanged(self: ClosureFlagSource, value: int) {.signal.}
proc valueChanged(self: ClosureActor, value: int) {.signal.}
proc valueChanged(self: Agent, value: int) {.signal.}
proc trigger(self: AgentProxy[ClosureActor], value: int) {.signal.}
proc trigger(self: ClosureActor, value: int) {.slot.} =
  emit self.valueChanged(value)

suite "agent closure slots (-d:sigilsClosures)":
  test "same-thread actor endpoints preserve receiver closure environments":
    let source = ClosureFlagCounter()
    let receiver = ClosureActor()
    let offset = 7
    getCurrentSigilThread().attachActor(receiver)
    let conn = connectTo(source, valueChanged, receiver) do(
      self: ClosureActor, value: int
    ):
      self.value = value + offset
    emit source.valueChanged(5)
    check receiver.value == 12
    check conn.disconnect()

  test "moving a closure receiver fails before changing its connections":
    let thread = newSigilThread()
    thread.start()
    defer:
      thread.setRunning(false)
      thread.join()
    let source = ClosureFlagCounter()
    var receiver = ClosureActor()
    let offset = 9
    let conn = connectTo(source, valueChanged, receiver) do(
      self: ClosureActor, value: int
    ):
      self.value = value + offset
    expect ValueError:
      discard receiver.moveToThread(thread)
    require not receiver.isNil
    emit source.valueChanged(4)
    check receiver.value == 13
    check conn.disconnect()

  test "moving a closure source preserves its environment and disconnect handle":
    let thread = newSigilThread()
    thread.start()
    defer:
      thread.setRunning(false)
      thread.join()
    var source = ClosureActor()
    let receiver = ClosureFlagCounter()
    let offset = 11
    let conn = connectTo(source, valueChanged, receiver) do(
      self: ClosureFlagCounter, value: int
    ):
      self.value = value + offset
    let proxy = source.moveToThread(thread)
    connectThreaded(proxy, trigger, proxy, trigger)
    emit proxy.trigger(6)
    let deadline = getMonoTime() + initDuration(seconds = 5)
    while receiver.value != 17 and getMonoTime() < deadline:
      discard getCurrentSigilThread().pollAll()
      sleep(1)
    check receiver.value == 17
    check conn.disconnect()
    check not conn.disconnect()

  test "receiver-bound closure slot captures state and mutates target":
    var
      a = ClosureFlagCounter()
      b = ClosureFlagCounter(value: 100)
      offset = 10

    let conn = connectTo(a, valueChanged, b) do(self: ClosureFlagCounter, val: int):
      self.value = val + offset

    emit a.valueChanged(5)
    check b.value == 15

    check conn.disconnect()
    check not conn.disconnect()

    emit a.valueChanged(7)
    check b.value == 15

  test "receiver-bound closure slots keep separate environments":
    var
      a = ClosureFlagCounter()
      b = ClosureFlagCounter()
      first = 2
      second = 3

    let conn1 = connectTo(a, valueChanged, b) do(self: ClosureFlagCounter,
        val: int):
      self.value += val * first

    let conn2 = connectTo(a, valueChanged, b) do(self: ClosureFlagCounter,
        val: int):
      self.avg += val * second

    emit a.valueChanged(4)

    check b.value == 8
    check b.avg == 12

    check conn1.disconnect()
    emit a.valueChanged(5)
    check b.value == 8
    check b.avg == 27
    check conn2.disconnect()

  test "disconnect after source destruction does not dereference weak source":
    var
      sourceDestroyed = false
      target = ClosureFlagCounter()
      conn: SlotConnection

    block:
      let source = ClosureFlagSource(destroyed: addr sourceDestroyed)
      conn = connectTo(source, valueChanged, target) do(
          self: ClosureFlagCounter, val: int):
        self.value = val

    GC_fullCollect()
    check sourceDestroyed
    check not conn.disconnect()

  test "destroying a receiver can free the sources it listens to":
    proc buildChain(receiver: ClosureFlagCounter,
        count: int): ClosureFlagCounter =
      # Each connection owns the next source, so dropping one connection frees
      # the rest of the chain.
      result = ClosureFlagCounter()
      var source = result
      for index in 1 ..< count:
        let next = ClosureFlagCounter()
        closureScope:
          let owned = next
          discard connectTo(source, valueChanged, receiver) do(
              self: ClosureFlagCounter, value: int
          ):
            self.value = value + ord(owned.isNil)
        source = next
      discard connectTo(source, valueChanged, receiver) do(
          self: ClosureFlagCounter, value: int
      ):
        self.value = value

    # The order of the sources follows their addresses, so try several chains.
    for count in 2 .. 12:
      for attempt in 1 .. 20:
        var receiver = ClosureFlagCounter()
        let first = buildChain(receiver, count)
        check receiver.listening.len == count
        receiver = nil
        check not first.hasConnections()

  test "destroying a plain agent unregisters it from its receiver":
    let receiver = ClosureFlagCounter()
    var source = Agent()
    let conn = connectTo(source, valueChanged, receiver) do(
        self: ClosureFlagCounter, value: int
    ):
      self.value = value
    check receiver.listening.len == 1
    source = nil
    check receiver.listening.len == 0
    check not conn.disconnect()

  test "receiver teardown can remove another subscription from the same source":
    proc connectBoth(source, receiver: ClosureFlagCounter) =
      let owned = ClosureFlagCounter()
      discard connectTo(source, valueChanged, owned) do(
          self: ClosureFlagCounter, value: int
      ):
        self.value = value
      discard connectTo(source, valueChanged, receiver) do(
          self: ClosureFlagCounter, value: int
      ):
        self.value = value + owned.value

    let source = ClosureFlagCounter()
    var receiver = ClosureFlagCounter()
    connectBoth(source, receiver)
    check source.subcriptions.len == 2
    receiver = nil
    check source.subcriptions.len == 0

  test "actor teardown releases captured receivers outside its lock":
    proc connectBoth(source: ClosureActor, receiver: ClosureFlagCounter) =
      let owned = ClosureFlagCounter()
      discard connectTo(source, valueChanged, owned) do(
          self: ClosureFlagCounter, value: int
      ):
        self.value = value
      discard connectTo(source, valueChanged, receiver) do(
          self: ClosureFlagCounter, value: int
      ):
        self.value = value + owned.value

    let source = ClosureActor()
    var receiver = ClosureFlagCounter()
    connectBoth(source, receiver)
    check source.subcriptions.len == 2
    receiver = nil
    check source.subcriptions.len == 0

  test "actor disconnect releases captured receivers outside its lock":
    proc connectBoth(source: ClosureActor, receiver: ClosureFlagCounter) =
      let owned = ClosureFlagCounter()
      discard connectTo(source, valueChanged, owned) do(
          self: ClosureFlagCounter, value: int
      ):
        self.value = value
      discard connectTo(source, valueChanged, receiver) do(
          self: ClosureFlagCounter, value: int
      ):
        self.value = value + owned.value

    let source = ClosureActor()
    let receiver = ClosureFlagCounter()
    connectBoth(source, receiver)
    source.delSubscription(signalName(valueChanged), receiver, AgentProc(nil))
    check source.subcriptions.len == 0
    check receiver.listening.len == 0

  test "multiple removed closures retain their captured receivers":
    proc connectAll(source: ClosureActor, receiver: ClosureFlagCounter) =
      let first = ClosureFlagCounter()
      let second = ClosureFlagCounter()
      discard connectTo(source, valueChanged, first) do(
          self: ClosureFlagCounter, value: int
      ):
        self.value = value
      discard connectTo(source, valueChanged, second) do(
          self: ClosureFlagCounter, value: int
      ):
        self.value = value
      discard connectTo(source, valueChanged, receiver) do(
          self: ClosureFlagCounter, value: int
      ):
        self.value = value + first.value
      discard connectTo(source, valueChanged, receiver) do(
          self: ClosureFlagCounter, value: int
      ):
        self.avg = value + second.value

    let source = ClosureActor()
    var receiver = ClosureFlagCounter()
    connectAll(source, receiver)
    check source.subcriptions.len == 4
    receiver = nil
    check source.subcriptions.len == 0
