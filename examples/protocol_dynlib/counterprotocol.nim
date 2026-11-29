import sigils/selectors

type Counter* = ref object of DynamicAgent
  value*: int

protocol CounterProtocol:
  method increment*(amount: int): int
  proc changed*(counter: Counter, value: int) {.signal.}
