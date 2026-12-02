## Mutable shared ownership. Each handle keeps the same allocation alive.
## Callers synchronize access to the payload.
when defined(nimony):
  import std/atomics
  import ./isolation

  type
    SharedCell[T] = object
      owners: int
      allocation: pointer
      value: T

    AlignmentProbe[T] = object
      prefix: byte
      cell: SharedCell[T]

    SharedPtr*[T] = object
      cell: nil ptr SharedCell[T]

  proc `=destroy`*[T](p: SharedPtr[T]) =
    let cell = p.cell
    if cell != nil and atomicFetchSub(cell.owners, 1, moAcquireRelease) == 1:
      `=destroy`(cell.value)
      dealloc(cell.allocation)

  proc `=wasMoved`*[T](p: var SharedPtr[T]) =
    p.cell = nil

  proc `=copy`*[T](dst: var SharedPtr[T], src: SharedPtr[T]) =
    let cell = src.cell
    if cell != nil:
      discard atomicFetchAdd(cell.owners, 1, moRelaxed)
    `=destroy`(dst)
    dst.cell = cell

  proc `=dup`*[T](p: SharedPtr[T]): SharedPtr[T] =
    let cell = p.cell
    if cell != nil:
      discard atomicFetchAdd(cell.owners, 1, moRelaxed)
    result = SharedPtr[T](cell: cell)

  proc allocCell[T](): ptr SharedCell[T] =
    # The padding before the cell gives its alignment, including any explicit
    # field alignment in T. Keep the allocator's original address for release.
    let alignment = sizeof(AlignmentProbe[T]) - sizeof(SharedCell[T])
    let raw = alloc0(sizeof(SharedCell[T]) + alignment - 1)
    if raw == nil:
      panic("cannot allocate a SharedPtr")
    let mask = uint(alignment - 1)
    let cell = cast[ptr SharedCell[T]]((cast[uint](raw) + mask) and not mask)
    cell.owners = 1
    cell.allocation = raw
    result = cell

  proc newSharedPtr*[T](kind: typedesc[T]): SharedPtr[T] =
    ## Allocate storage for in-place initialization before first use.
    SharedPtr[T](cell: allocCell[T]())

  proc initCell[T](value: sink T): SharedPtr[T] {.nodestroy.} =
    # This first write initializes raw storage and consumes value.
    let cell = allocCell[T]()
    cell.value = value
    result = SharedPtr[T](cell: cell)

  proc newSharedPtr*[T: HasDefault](value: sink Isolated[T]): SharedPtr[T] =
    initCell(extract(value))

  proc newSharedPtr*[T: IsolatableScalar](value: T): SharedPtr[T] =
    newSharedPtr(isolate(value))

  proc isNil*[T](p: SharedPtr[T]): bool {.inline.} =
    p.cell == nil

  proc isUniqueRef*[T](p: SharedPtr[T]): bool {.inline.} =
    let cell = p.cell
    cell == nil or atomicLoad(cell.owners, moAcquire) == 1

  proc `[]`*[T](p: SharedPtr[T]): var T {.inline.} =
    if p.cell == nil:
      panic("cannot dereference a nil SharedPtr")
    cast[ptr SharedCell[T]](p.cell).value

  proc `[]=`*[T: HasDefault](p: SharedPtr[T], value: sink Isolated[T]) =
    let dest = addr p[]
    dest[] = extract(value)

  proc `[]=`*[T: IsolatableScalar](p: SharedPtr[T], value: T) =
    `[]=`(p, isolate(value))

  proc `$`*[T](p: SharedPtr[T]): string {.untyped.} =
    if p.isNil: "nil" else: "(val: " & $p[] & ")"

else:
  import threading/smartptrs
  export smartptrs
