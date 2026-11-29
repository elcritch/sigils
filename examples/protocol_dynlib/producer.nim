import sigils/[binny, core, selectors]
import ./counterprotocol
export counterprotocol

protocol Counting of CounterProtocol:
  method increment(self: Counter, amount: int): int =
    self.value += amount
    emit self.changed(self.value)
    self.value

proc newCounter*(): DynamicAgent =
  Counter().withProtocol(Counting)

exportProtocols(CounterProtocol)
