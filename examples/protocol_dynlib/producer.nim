import sigils/[actors, binny, core, selectors]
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

proc requestReset*(source: DynamicAgent) =
  emit source.resetRequested()

exportProtocolImplementation(CountingByTens, countingByTensImplementation)
