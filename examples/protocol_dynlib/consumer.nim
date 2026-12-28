import sigils/[actors, core, selectors, threads]
import std/strutils
import counter
import counter_contract as contract

static:
  doAssert not declared(counter.HiddenCounterProtocol)
  doAssert not declared(counter.CounterDetails)
  doAssert not declared(contract.CounterSettings)
  doAssert not declared(contract.CountingByTens)
  doAssert declared(counter.increment)
  doAssert typeof(SignalTypes.changed(Counter)) is (int,)
  doAssert typeof(SignalTypes.changed(TextCounter)) is (string,)

type Observer = ref object of Agent
  value: int
  text: string

proc record(observer: Observer, value: int) {.slot.} =
  observer.value = value

proc clearValue(observer: Observer) {.slot.} =
  observer.value = 0

proc recordText(observer: Observer, value: string) {.slot.} =
  observer.text = value

proc saveValue(observer: Counter, value: int) {.slot.} =
  observer.retainedValue = value

proc manuallyChanged(source: Observer, value: int) {.signal.}
proc ping(source: Agent) {.signal.}

let source = newSignalSource()
doAssert source of AgentActor
doAssert not AgentActor(source).ready
emit source.ping()
doAssert AgentActor(source).ready

let a = newCounter()
let b: DynamicAgent = newCounter()
discard b.withProtocol(CountingByTens)
let observer = Observer()

block exceptionBridge:
  let checked = newCounter()
  let checkedObserver = Observer()
  connect(checked, changed, checkedObserver, record)
  doAssert checkedIncrement(checked, 2) == 2
  doAssert checkedObserver.value == 2
  for _ in 0 .. 2:
    try:
      discard checkedIncrement(checked, -1)
      doAssert false, "expected ValueError"
    except ValueError as error:
      doAssert error.msg == "increment must be nonnegative"
    doAssert checkedObserver.value == 2
  try:
    discard checkedIncrement(default(Counter), 1)
    doAssert false, "expected ValueError"
  except ValueError as error:
    doAssert error.msg == "counter must not be nil"
  try:
    discard requireHiddenValue(checked)
    doAssert false, "expected UnhandledSelectorError"
  except UnhandledSelectorError as error:
    doAssert error.msg == "unhandled selector: hiddenValue"
  try:
    requireHiddenAdoption(checked)
    doAssert false, "expected ProtocolConformanceError"
  except ProtocolConformanceError as error:
    doAssert error.msg == "cannot adopt protocol HiddenCounterProtocol; " &
      "missing required selector: hiddenValue"
  try:
    rejectSharedMove()
    doAssert false, "expected IsolationError"
  except IsolationError as error:
    doAssert error.msg.startsWith("agent must be unique")
  doAssert checkedIncrement(checked, 3) == 5
  doAssert checkedObserver.value == 5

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

connect(a, changed, settings, saveValue)
discard a.increment(1)
doAssert settings.retainedValue() == 10
disconnect(a, changed, settings, saveValue)
discard a.increment(1)
doAssert settings.retainedValue() == 10

let manualSource = Observer()
connect(manualSource, manuallyChanged, settings, saveValue)
emit manualSource.manuallyChanged(16)
doAssert settings.retainedValue() == 16
disconnect(manualSource, manuallyChanged, settings, saveValue)

let textSource = newTextCounter()
connect(textSource, changed, observer, recordText)
emit textSource.changed("Ten")
doAssert observer.text == "Ten"
