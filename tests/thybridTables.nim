import std/unittest
import sigils/[hybridTables, protocol]

suite "hybrid selector table":
  test "top lookup distinguishes a default value from a missing stack":
    var table: HybridSigilTable[int]
    let key = toSigilName("stack")
    table.putValues(key, @[42, 0])
    var index: int
    for count in [0, 32]:
      for i in 0 ..< count:
        table.putValues(toSigilName("other" & $i), @[i])
      check table.topValue(key, index) == 0
      check index == 1
      check table.topValue(toSigilName("missing"), index) == 0
      check index == -1

  test "every key stays readable after promotion":
    var table: HybridSigilTable[int]
    for index in 0 ..< 32:
      table.putValues(toSigilName("largePayload" & $index), @[index + 1])

    for index in 0 ..< 32:
      let key = toSigilName("largePayload" & $index)
      check table.containsKey(key)
      check table.valuesLen(key) == 1
      check table.valuesCopy(key) == @[index + 1]
      check table.topValue(key) == index + 1

    let missing = toSigilName("missing")
    check not table.containsKey(missing)
    check table.valuesLen(missing) == 0
    check table.valuesCopy(missing).len == 0
    check table.topValue(missing) == 0
