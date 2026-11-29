import std/unittest
import sigils/[binny, selectors]

protocol LocalProtocol:
  method localValue(): int

suite "Binny protocol facade":
  test "the local contract remains available with the optional module imported":
    check LocalProtocol.requirements.len == 1
