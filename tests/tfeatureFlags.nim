import std/[strutils, unittest]

import sigils/agents

suite "compile feature flags":
  test "sigil names use Nim strings unless stack strings are requested":
    when defined(sigilsSigilNameStack) or
        defined(sigils.sigNameAsStackString) or
        defined(feature.sigils.sigNameAsStackString) or
        defined(features.sigils.sigNameAsStackString):
      check sigilsSigilNameStackEnabled
      check not sigilsSigilNameStringEnabled
      check SigilName is StackString[48]
    else:
      check sigilsSigilNameStringEnabled
      check not sigilsSigilNameStackEnabled
      check SigilName is string
      let longName = repeat('x', sigilsMaxSignalLength + 1)
      check toSigilName(longName) == longName
    check $sig"featureName" == "featureName"

  test "signal names compare only their active bytes in string order":
    static:
      doAssert sig"changed" == sig"changed"
      doAssert compareSigilName(sig"change", sig"changed") < 0
    let names = ["", "a", "a\0", "a\0b", "a\0c", "aa", "z", "é",
        repeat('x', 47) & "a", repeat('x', 48)]
    for left in names:
      for right in names:
        let
          a = toSigilName(left)
          b = toSigilName(right)
        check (a == b) == (left == right)
        check (compareSigilName(a, b) < 0) == (left < right)
        check (compareSigilName(a, b) == 0) == (left == right)
    when sigilsSigilNameStackEnabled:
      var shortened = toSigilName("changed")
      shortened.setLen(6, writeZerosOnTruncate = false)
      check shortened == sig"change"
      check compareSigilName(shortened, sig"change") == 0

  test "closure aliases":
    when defined(sigilsClosures) or defined(sigils.closures) or
        defined(features.sigils.closures):
      check sigilsClosuresEnabled
      check sigilsSlotEnvEnabled
      check not sigilsSlotEnvDisabled
    else:
      check not sigilsClosuresEnabled
      check not sigilsSlotEnvEnabled
      check sigilsSlotEnvDisabled

  test "IPC leaves global CBOR serde selection unchanged":
    when defined(sigilsCborSerde):
      check sigilsCborSerdeEnabled
    else:
      check not sigilsCborSerdeEnabled
