import sigils/selectors
import ./counterparts as parts
export parts.CounterAdjustment

type Counter* = ref object of DynamicAgent
  value*: int

protocol CounterProtocol:
  method increment*(amount: int): int
  method adjust*(adjustment: parts.CounterAdjustment): int {.optional.}
  proc changed*(counter: Counter, value: int) {.signal.}

protocol CounterSettings {.selectorScope: protocol,
    setterStyle: nim.} from Counter:
  includes parts.CounterDetails
  property retainedValue -> int {.field: value.}

  method description*(self: Counter): string =
    $self.value

  proc clearValue*(self: Counter) {.slotFor: resetRequested.} =
    self.value = 0

protocol HiddenCounterProtocol:
  method hiddenValue*(): int
