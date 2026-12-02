import sigils/[signals, slots, core]
from ./localSignalCounters import Counter, remember

proc changed(source: Counter[int], value: string) {.signal.} = discard

proc connectText*(source: Counter[int], target: Counter[string]) =
  connect(source, changed, target, remember)

proc emitText*(source: Counter[int], value: string) =
  emit source.changed(value)
