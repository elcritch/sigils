import std/assertions
import sigils
import ./fixtures/localSignalCounters

when defined(nimony):
  import std/rawthreads

type WorkerQueues = object
  requests: Mailbox[int]
  replies: Mailbox[seq[int]]

proc serve(queues: ptr WorkerQueues) =
  let source = Counter[int]()
  let receiver = Counter[int]()
  connect(source, changed, receiver, remember)
  while true:
    let value = queues.requests.recv()
    if value == 0:
      break
    emit source.changed(value)
  queues.replies.send(unsafeIsolate(move(receiver.values)))

when defined(nimony):
  proc worker(arg: pointer) {.nimcall.} =
    serve(cast[ptr WorkerQueues](arg))
else:
  proc worker(queues: ptr WorkerQueues) {.thread.} =
    serve(queues)

block roundTrip:
  var queues = WorkerQueues(requests: newMailbox[int](1),
                            replies: newMailbox[seq[int]](1))
  let first = queues.requests.trySend(isolate(1))
  let second = queues.requests.trySend(isolate(2))
  assert first and not second
  when defined(nimony):
    var thread {.noinit.}: RawThread
    try:
      thread.create(worker, addr queues)
    except ErrorCode:
      panic("failed to start mailbox worker")
  else:
    var thread: Thread[ptr WorkerQueues]
    createThread(thread, worker, addr queues)
  for value in 2 .. 256:
    queues.requests.send(isolate(value))
  queues.requests.send(isolate(0))
  let reply = queues.replies.recv()
  when defined(nimony):
    thread.join()
  else:
    joinThread(thread)
  assert reply.len == 256
  for index, value in reply:
    assert value == index + 1
  var unused = @[42]
  assert not queues.replies.tryRecv(unused)
  assert unused == @[42] and queues.requests.peek() == 0
