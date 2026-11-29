import sigils/[core, selectors]
import counter
import counter_contract as contract

static:
  doAssert not declared(counter.HiddenCounterProtocol)
  doAssert not declared(counter.CounterDetails)
  doAssert not declared(contract.CounterSettings)
  doAssert not declared(contract.CountingByTens)
  doAssert declared(counter.increment)

type Observer = ref object of Agent
  value: int

proc record(observer: Observer, value: int) {.slot.} =
  observer.value = value

proc clearValue(observer: Observer) {.slot.} =
  observer.value = 0

let a = newCounter()
let b = newCounter().withProtocol(CountingByTens)
let observer = Observer()
connect(a, changed, observer, record)
doAssert a.hasAdopted(CounterProtocol)
doAssert unsafeAddr(counter.CounterProtocol) == unsafeAddr(
    contract.CounterProtocol)
doAssert a.increment(2) == 2
doAssert observer.value == 2
doAssert a.increment(3) == 5
doAssert b.increment(7) == 70
doAssert observer.value == 5
let adjusted = a.adjust(@[CounterAdjustment(amount: 3), CounterAdjustment(amount: 1)])
doAssert adjusted.get().amount == 9

let settings = newCounterSettings()
settings.retainedValue = 24
doAssert settings.retainedValue() == 24
doAssert settings.description() == "24"
doAssert CounterSettings.hasRequirement(toSigilName("tracksChanges"))
doAssert retainedValue().name == toSigilName("CounterSettings.retainedValue")

connectProtocol(a, settings, CounterSettings)
requestReset(a)
doAssert settings.retainedValue() == 0
disconnectProtocol(a, settings, CounterSettings)
settings.retainedValue = 12
requestReset(a)
doAssert settings.retainedValue() == 12

let localObserver = Observer(value: 15)
connectProtocol(a, localObserver, CounterSettings)
requestReset(a)
doAssert localObserver.value == 0
disconnectProtocol(a, localObserver, CounterSettings)
localObserver.value = 15
requestReset(a)
doAssert localObserver.value == 15
