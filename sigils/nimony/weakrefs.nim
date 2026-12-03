{.feature: "lenientnils".}
import std/hashes

type
  WeakRefTarget = ref object
    address: pointer

  WeakRefOwner* = object
    target: WeakRefTarget

  WeakRef*[T] = object
    target: WeakRefTarget

proc `=destroy`(owner: WeakRefOwner) =
  if owner.target != nil:
    owner.target.address = nil
    `=destroy`(owner.target)

proc `=wasMoved`(owner: var WeakRefOwner) =
  `=wasMoved`(owner.target)

proc `=copy`(dst: var WeakRefOwner, src: WeakRefOwner) {.error.}
proc `=dup`(src: WeakRefOwner): WeakRefOwner {.error.}

proc invalidate*(owner: var WeakRefOwner) =
  if owner.target != nil:
    owner.target.address = nil
    owner.target = nil

proc weakRef*[T](owner: var WeakRefOwner, address: pointer,
    create: bool): WeakRef[T] =
  if owner.target == nil and create:
    owner.target = WeakRefTarget(address: address)
  WeakRef[T](target: owner.target)

proc isNil*[T](weak: WeakRef[T]): bool =
  weak.target == nil or weak.target.address == nil

proc `[]`*[T](weak: WeakRef[T]): T =
  ## Acquire a strong reference for a synchronous call.
  if weak.isNil:
    panic("cannot dereference a dead agent")
  let target = cast[T](weak.target.address)
  target

proc `==`*[T](left, right: WeakRef[T]): bool =
  left.target == right.target

proc hash*[T](weak: WeakRef[T]): Hash =
  hash(cast[uint](weak.target))

proc toPtr*[T](weak: WeakRef[T]): pointer =
  if weak.target == nil:
    return nil
  weak.target.address

proc toKind*[T, U](weak: WeakRef[T], kind: typedesc[U]): WeakRef[U] =
  WeakRef[U](target: weak.target)
