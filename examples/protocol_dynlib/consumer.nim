import sigils/[core, selectors]
import counter

type Observer = ref object of Agent
  value: int

proc record(observer: Observer, value: int) {.slot.} =
  observer.value = value

let a = newCounter()
let b = newCounter().withProtocol(CountingByTens)
let observer = Observer()
connect(a, changed, observer, record)
doAssert a.hasAdopted(CounterProtocol)
doAssert a.increment(2) == 2
doAssert observer.value == 2
doAssert a.increment(3) == 5
doAssert b.increment(7) == 70
doAssert observer.value == 5
