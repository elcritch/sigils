import std/assertions

when defined(nimony):
  {.feature: "lenientnils".}
  import std/rawthreads
  import sigils/nimony/[mailboxes, sharedptrs]
else:
  import sigils/mailboxes
  import threading/smartptrs

type Counted = object
  destructions: ptr int

proc `=destroy`(item: Counted) =
  if item.destructions != nil:
    inc item.destructions[]

proc `=wasMoved`(item: var Counted) =
  item.destructions = nil

proc `=copy`(dst: var Counted, src: Counted) {.error.}
proc `=dup`(src: Counted): Counted {.error.}

block isolationTransfer:
  var source = unsafeIsolate(@["first", "second"])
  var taken = move(source)
  let items = extract(taken)
  assert items == @["first", "second"]
  assert extract(taken).len == 0
  assert extract(source).len == 0

block sharedIdentity:
  var empty = default(SharedPtr[int])
  assert empty.isNil and empty.isUniqueRef
  var owner = newSharedPtr(12)
  assert owner.isUniqueRef
  assert $owner == "(val: 12)" and $empty == "nil"
  block:
    var alias = owner
    let address = addr owner[]
    assert addr(alias[]) == address
    assert not owner.isUniqueRef
    empty = move(alias)
    assert alias.isNil
    empty[] = isolate(42)
    assert owner[] == 42
    empty = default(SharedPtr[int])
  assert owner.isUniqueRef

block finalOwner:
  var firstDrops, secondDrops = 0
  block:
    var first = newSharedPtr(unsafeIsolate(Counted(
        destructions: addr firstDrops)))
    var second = newSharedPtr(unsafeIsolate(Counted(
        destructions: addr secondDrops)))
    second = first
    assert secondDrops == 1 and not first.isUniqueRef
    first = default(SharedPtr[Counted])
    assert firstDrops == 0 and second.isUniqueRef
    second[] = unsafeIsolate(Counted(destructions: addr secondDrops))
    assert firstDrops == 1 and secondDrops == 1
  assert firstDrops == 1 and secondDrops == 2

block fullMailbox:
  var queuedDrops, rejectedDrops = 0
  block:
    let mailbox = newMailbox[Counted](1)
    let queued = mailbox.trySend(unsafeIsolate(Counted(
        destructions: addr queuedDrops)))
    let rejected = mailbox.trySend(unsafeIsolate(Counted(
        destructions: addr rejectedDrops)))
    assert queued and not rejected
    assert queuedDrops == 0 and rejectedDrops == 1
  assert queuedDrops == 1 and rejectedDrops == 1

proc dropCopies(slot: ptr SharedPtr[Counted]) =
  let owner = move(slot[])
  for i in 0 ..< 1_000:
    let alias = owner
    assert not owner.isUniqueRef and alias[].destructions != nil

when defined(nimony):
  proc releaseOnWorker(arg: pointer) {.nimcall.} =
    dropCopies(cast[ptr SharedPtr[Counted]](arg))
else:
  proc releaseOnWorker(slot: ptr SharedPtr[Counted]) {.thread.} =
    dropCopies(slot)

block finalOwnerOnWorker:
  var drops = 0
  var slots = default(array[4, SharedPtr[Counted]])
  block:
    let owner = newSharedPtr(unsafeIsolate(Counted(destructions: addr drops)))
    for slot in slots.mitems:
      slot = owner
  when defined(nimony):
    var workers {.noinit.}: array[4, RawThread]
    try:
      for i in 0 ..< workers.len:
        workers[i].create(releaseOnWorker, addr slots[i])
    except ErrorCode:
      panic("failed to start shared pointer worker")
    for worker in workers.mitems:
      worker.join()
  else:
    var workers: array[4, Thread[ptr SharedPtr[Counted]]]
    for i in 0 ..< workers.len:
      createThread(workers[i], releaseOnWorker, addr slots[i])
    joinThreads(workers)
  assert drops == 1
  for slot in slots:
    assert slot.isNil

when defined(nimony):
  type Aligned = object
    value {.align: 64.}: uint64
  let aligned = newSharedPtr(Aligned)
  let address = addr aligned[].value
  assert cast[uint](address) mod 64 == 0

  type Item = ref object
    value: int
  let aliased = Item(value: 2)
  when compiles(isolate(aliased)) or compiles(newSharedPtr(aliased)):
    {.error: "an aliased reference requires explicit unsafe isolation".}

when defined(sigilsTestCopyIsolation):
  # Ownership lowering must reject a second live owner on both compilers.
  var first = unsafeIsolate(@["one"])
  var second = first
  assert extract(first).len == extract(second).len
