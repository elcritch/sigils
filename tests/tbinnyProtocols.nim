import std/unittest
import sigils/[binny, selectors]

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
