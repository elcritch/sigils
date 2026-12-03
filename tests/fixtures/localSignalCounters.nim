when defined(nimony):
  import sigils/nimony/core
else:
  import sigils/[agents, slots]

type Counter*[T] = ref object of Agent
  values*: seq[T]

proc changed*[T](source: Counter[T], value: T) {.signal.} = discard
proc reset*[T](source: Counter[T]) {.signal.} = discard
proc remember*[T](target: Counter[T], value: T) {.slot.} =
  target.values.add value

proc clear*[T](target: Counter[T]) {.slot.} =
  target.values = @[]
