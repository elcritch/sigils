import std/unittest
import sigils/[binny, selectors]

type
  LocalAgent = ref object of DynamicAgent
  OpaqueHandle = distinct pointer

protocol LocalProtocol:
  method localValue(): int

exportProtocols(LocalProtocol)

suite "Binny protocol facade":
  test "generated signals retain known agent subtypes":
    check protocolSignalSource(LocalAgent) is LocalAgent

  test "opaque signal sources use DynamicAgent":
    check protocolSignalSource(OpaqueHandle) is DynamicAgent

  test "exportProtocols leaves the local contract available":
    check LocalProtocol.requirements.len == 1
