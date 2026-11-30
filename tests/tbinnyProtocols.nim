import std/unittest
import sigils/[binny, core, selectors]

type
  NativeSignalAgent = ref object of Agent
  BaseHandle = distinct RootRef
  MiddleHandle = distinct RootRef
  DerivedHandle = distinct RootRef
  SignalObserver = ref object of Agent
    count: int
    text: string

template binnyOpaqueBaseType(_: typedesc[MiddleHandle]): typedesc =
  BaseHandle

template binnyOpaqueBaseType(_: typedesc[DerivedHandle]): typedesc =
  MiddleHandle

proc inheritedEvent(source: BaseHandle, count: int) {.signal.}
proc changedEvent(source: BaseHandle, count: int) {.signal.}
proc changedEvent(source: MiddleHandle, text: string) {.signal.}

proc recordCount(observer: SignalObserver, count: int) {.slot.} =
  observer.count = count

proc recordText(observer: SignalObserver, text: string) {.slot.} =
  observer.text = text

protocol LocalProtocol:
  method localValue(): int

suite "Binny protocol facade":
  test "the local contract remains available with the optional module imported":
    check LocalProtocol.requirements.len == 1

  test "a native reference without an agent cannot be used for signals":
    type
      NativeObject = ref object of RootObj
      OpaqueHandle = distinct RootRef

    let value = OpaqueHandle(RootRef(NativeObject()))
    expect ObjectConversionDefect:
      discard signalAgent(value)

  test "opaque descendants use the nearest declaration of an inherited signal":
    let
      agent = NativeSignalAgent()
      source = DerivedHandle(RootRef(agent))
      observer = SignalObserver()

    source.connect(inheritedEvent, observer, recordCount)
    source.connect(changedEvent, observer, recordText)
    emit BaseHandle(RootRef(agent)).inheritedEvent(3)
    emit MiddleHandle(RootRef(agent)).changedEvent("ready")

    check observer.count == 3
    check observer.text == "ready"
    check not compiles(source.connect(changedEvent, observer, recordCount))
