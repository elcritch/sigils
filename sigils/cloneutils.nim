import std/[macros, typetraits]

macro isCaseDiscriminant(value: typed, fieldName: static string): untyped =
  proc containsDiscriminant(node: NimNode): bool =
    if node.kind == nnkRecCase and node[0][0].eqIdent(fieldName):
      return true
    for child in node:
      if containsDiscriminant(child):
        return true
    if node.kind == nnkObjectTy and node[1].kind == nnkOfInherit:
      return containsDiscriminant(node[1][0].getTypeImpl)

  newLit(containsDiscriminant(value.getTypeInst.getTypeImpl))

type CloneMode* {.pure.} = enum
  Deep
  Rc

when defined(gcAtomicArc):
  const defaultCloneMode* = CloneMode.Rc
else:
  const defaultCloneMode* = CloneMode.Deep

proc cloneRc*[T](value: T): T {.inline, gcsafe.} =
  ## Copy value containers while retaining referenced objects.
  result = value

func deliveryCloneMode*(requested: CloneMode): CloneMode {.inline.} =
  ## Atomic ARC can safely retain reference lifetimes across a delivery boundary.
  when defined(gcAtomicArc):
    CloneMode.Rc
  else:
    requested

proc clone*[T](value: T): T {.gcsafe.} =
  ## Clone a value recursively, preserving value semantics for managed fields.
  ##
  ## Strings and sequences use Nim's normal value-copy semantics.
  ## References are cloned recursively instead of sharing their target. Objects
  ## are copied before visiting their fields so case-object discriminants select
  ## the same active branch in both values.
  mixin clone

  when T is distinct:
    type Base = distinctBase(T, false)
    result = T(clone(Base(value)))
  elif T is ref:
    if not value.isNil:
      new result
      result[] = clone(value[])
  elif T is seq:
    result = value
    for index in 0 ..< value.len:
      result[index] = clone(value[index])
  elif T is array:
    result = value
    for index in low(value) .. high(value):
      result[index] = clone(value[index])
  elif T is tuple or T is object:
    result = value
    for fieldName, resultField in fieldPairs(result):
      # The initial copy already selects the active case branch.
      when not isCaseDiscriminant(result, fieldName):
        resultField = clone(resultField)
  else:
    result = value

proc cloneForDelivery*[T](
    value: T, mode: CloneMode = defaultCloneMode
): T {.gcsafe.} =
  ## Clone a fanout payload according to the active memory manager.
  case deliveryCloneMode(mode)
  of CloneMode.Rc:
    result = cloneRc(value)
  of CloneMode.Deep:
    mixin clone
    result = clone(value)
