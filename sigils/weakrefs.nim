when defined(nimony):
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

else:
  import std/[hashes, isolation]

  type DestructorUnsafe* = object ## input/output effect

  type WeakRef*[T] {.acyclic.} = object
    ## type alias descring a weak ref that *must* be cleaned up
    ## when it's actual object is set to be destroyed
    when defined(sigilsWeakRefPointer):
      pt*: pointer
    else:
      pt* {.cursor.}: T

  proc `=destroy`*[T](obj: WeakRef[T]) =
    discard

  proc `=copy`*[T](dst: var WeakRef[T], src: WeakRef[T]) =
    dst.pt = src.pt

  proc `==`*[T](x, y: WeakRef[T]): bool =
    x.pt == y.pt

  proc `[]`*[T](r: WeakRef[T]): lent T {.inline.} =
    when defined(sigilsWeakRefPointer):
      cast[ptr T](unsafeAddr r.pt)[]
    else:
      r.pt

  template isNil*[T](r: WeakRef[T]): bool =
    r.pt == nil

  proc unsafeWeakRef*[T: ref](obj: T): WeakRef[T] =
    when defined(sigilsWeakRefPointer):
      result = WeakRef[T](pt: cast[pointer](obj))
    else:
      let pt: WeakRef[pointer] = WeakRef[pointer](pt: cast[pointer](obj))
      result = cast[WeakRef[T]](pt)

  proc unsafeWeakRef*[T](obj: ptr T): WeakRef[T] =
    when defined(sigilsWeakRefPointer):
      result = WeakRef[T](pt: cast[pointer](obj))
    else:
      let pt: WeakRef[pointer] = WeakRef[pointer](pt: cast[pointer](obj))
      result = cast[WeakRef[T]](pt)

  proc unsafeWeakRef*[T](obj: WeakRef[T]): WeakRef[T] =
    result = obj

  proc verifyUniqueSkip*(tp: typedesc[WeakRef]) =
    discard

  proc toPtr*[T](obj: WeakRef[T]): pointer =
    result = cast[pointer](obj.pt)

  proc toKind*[T, U](obj: WeakRef[T], tp: typedesc[U]): WeakRef[U] =
    cast[WeakRef[U]](obj)

  proc hash*[T](obj: WeakRef[T]): Hash =
    result = hash cast[pointer](obj.pt)

  template withRef*[T: ref](obj: WeakRef[T], name, blk: untyped) =
    block:
      var `name` {.inject.} = obj[]
      `blk`

  template withRef*[T: ref](obj: T, name, blk: untyped) =
    block:
      var `name` {.inject.} = obj
      `blk`

  proc isolate*[T](obj: WeakRef[T]): Isolated[WeakRef[T]] =
    result = unsafeIsolate(obj)

  proc `$`*[T](obj: WeakRef[T]): string =
    result = "Weak[" & $(T) & "]"
    result &= "(0x"
    result &= obj.toPtr().repr
    result &= ")"

  when true:
    when defined(gcOrc):
      const
        rcMask = 0b1111
        rcShift = 4 # shift by rcShift to get the reference counter
    else:
      const
        rcMask = 0b111
        rcShift = 3 # shift by rcShift to get the reference counter

    type
      RefHeader = object
        rc: int
        when defined(gcOrc):
          rootIdx: int
            # thanks to this we can delete potential cycle roots
            # in O(1) without doubly linked lists

      Cell = ptr RefHeader

    template head[T](p: ref T): Cell =
      cast[Cell](cast[int](cast[pointer](p)) -% sizeof(RefHeader))

    template count(x: Cell): int =
      (x.rc shr rcShift)

    proc unsafeGcCount*[T](x: ref T): int =
      ## get the current gc count for ARC or ORC
      ## unsafe! Only intended for testing purposes!
      ## use `isUniqueRef` if you want to check a ref is unique
      if x.isNil:
        0
      else:
        x.head().count() + 1 # count of 0 means 1 ref, -1 is 0
