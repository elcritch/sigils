import std/unittest
import sigils/[binny, selectors]

type
  LocalAgent = ref object of DynamicAgent
  OpaqueHandle = distinct pointer

protocol LocalProtocol:
  method localValue(): int

suite "Binny protocol facade":
  test "generated signals retain known agent subtypes":
    check protocolSignalSource(LocalAgent) is LocalAgent

  test "opaque signal sources use DynamicAgent":
    check protocolSignalSource(OpaqueHandle) is DynamicAgent

  test "the local contract remains available with the optional module imported":
    check LocalProtocol.requirements.len == 1
