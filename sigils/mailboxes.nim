## Shared FIFO storage for scheduler messages. Ordinary sends never wait for
## capacity; trySend provides an explicit bounded admission policy.
import std/[assertions, deques, locks]
import ./private/[isolation, sharedptrs]
export isolation, sharedptrs.isNil

when defined(nimony):
  {.feature: "untyped".} # The deque operations require defaultable items.

type
  MailboxData[T] = object
    lock: Lock
    available: Cond
    items: Deque[T]
    capacity: int
  Mailbox*[T] = object
    owner: SharedPtr[MailboxData[T]]

proc `=destroy`[T](data: var MailboxData[T]) =
  `=destroy`(data.items)
  deinitCond(data.available)
  deinitLock(data.lock)

when defined(nimony):
  proc `=wasMoved`[T](data: var MailboxData[T]) {.error.}

proc data[T](mailbox: Mailbox[T]): ptr MailboxData[T] {.inline.} =
  addr mailbox.owner[]

proc newMailbox*[T](capacity = 1_000): Mailbox[T] =
  if capacity <= 0:
    raiseAssert("mailbox capacity must be positive")
  result = Mailbox[T](owner: newSharedPtr(MailboxData[T]))
  initLock(result.data[].lock)
  initCond(result.data[].available)
  result.data[].capacity = capacity
  result.data[].items = initDeque[T]()

proc enqueue[T](data: ptr MailboxData[T], value: sink Isolated[T]): bool =
  when defined(nimony):
    let before = data.items.len
  data.items.addLast(extract(value))
  when defined(nimony):
    # Nimony's deque can decline growth if the allocation fails.
    if data.items.len == before:
      return false
  signal(data.available)
  true

proc send*[T](mailbox: Mailbox[T], value: sink Isolated[T]) =
  withLock mailbox.data[].lock:
    if not enqueue(mailbox.data, value):
      raiseAssert("mailbox could not grow")

proc trySend*[T](mailbox: Mailbox[T], value: sink Isolated[T]): bool =
  withLock mailbox.data[].lock:
    result = mailbox.data[].items.len < mailbox.data[].capacity and
      enqueue(mailbox.data, value)

proc tryRecv*[T](mailbox: Mailbox[T], value: var T): bool =
  withLock mailbox.data[].lock:
    result = mailbox.data[].items.len > 0
    if result:
      value = mailbox.data[].items.popFirst()

proc recv*[T](mailbox: Mailbox[T]): T =
  withLock mailbox.data[].lock:
    while mailbox.data[].items.len == 0:
      wait(mailbox.data[].available, mailbox.data[].lock)
    result = mailbox.data[].items.popFirst()

proc peek*[T](mailbox: Mailbox[T]): int =
  withLock mailbox.data[].lock:
    result = mailbox.data[].items.len
