import sigils/selectors

type CounterAdjustment* = object
  amount*: int

protocol CounterDetails:
  method tracksChanges*(): bool {.optional.}
  proc resetRequested*(source: DynamicAgent) {.signal.}
