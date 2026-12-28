import sigils/[actors, binny, core, selectors, threads]
from ./counterparts import resetRequested
import ./counterprotocol
from ./alternate import nil
export counterprotocol except HiddenCounterProtocol, hiddenValue, increment

protocol Counting of CounterProtocol:
  method increment(self: Counter, amount: int): int =
    self.value += amount
    emit self.changed(self.value)
    self.value

  method adjust(self: Counter, adjustments: seq[CounterAdjustment]):
      Option[CounterAdjustment] =
    for adjustment in adjustments:
      self.value += adjustment.amount
    some(CounterAdjustment(amount: self.value))

protocol CountingByTens of CounterProtocol:
  method increment(self: Counter, amount: int): int =
    self.value += amount * 10
    self.value

proc countingByTensImplementation*(): ProtocolImplementation =
  CountingByTens.init()

proc newCounter*(): Counter =
  Counter().withProtocol(Counting)

proc newCounterSettings*(): Counter =
  Counter().withProto()

proc newTextCounter*(): TextCounter =
  TextCounter()

proc newSignalSource*(): Agent =
  AgentActor()

proc checkedIncrement*(counter: Counter, amount: int): int =
  if counter.isNil:
    raise newException(ValueError, "counter must not be nil")
  if amount < 0:
    raise newException(ValueError, "increment must be nonnegative")
  counter.value += amount
  emit counter.changed(counter.value)
  counter.value

proc requireHiddenValue*(counter: Counter): int =
  counter.hiddenValue()

proc requireHiddenAdoption*(counter: Counter) =
  discard counter.adopt(HiddenCounterProtocol)

proc rejectSharedMove*() =
  let worker = newSigilThread()
  var actor = AgentActor()
  let alias = actor
  discard actor.moveToThread(worker)
  doAssert not alias.isNil

proc requestReset*(source: DynamicAgent) =
  emit source.resetRequested()

exportProtocolImplementation(CountingByTens, countingByTensImplementation)
