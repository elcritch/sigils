## Measure parallel installation and dispatch of generated protocols.
import std/[atomics, monotimes, times]
import sigils/selectors

const iterations = 50_000

type
  BenchReceiver = ref object of DynamicAgent
    value: int
  Worker = object
    gate: ptr Atomic[bool]
    ready: ptr Atomic[int]
    checksum: ptr int64

protocol BenchProtocol from BenchReceiver:
  method first(self: BenchReceiver): int = self.value
  method second(self: BenchReceiver): int = self.value + 1
  method third(self: BenchReceiver): int = self.value + 2
  method fourth(self: BenchReceiver): int = self.value + 3

protocol AddProtocol:
  method fifth(): int
  method sixth(): int
  method seventh(): int
  method eighth(): int

protocol Adds of AddProtocol:
  method fifth(self: BenchReceiver): int = self.value + 4
  method sixth(self: BenchReceiver): int = self.value + 5
  method seventh(self: BenchReceiver): int = self.value + 6
  method eighth(self: BenchReceiver): int = self.value + 7

proc install(value: int): BenchReceiver =
  BenchReceiver(value: value).withProto().withProtocol(Adds)

proc work(args: Worker) {.thread.} =
  {.cast(gcsafe).}:
    # Each receiver is confined to this worker.
    doAssert install(0).eighth == 7
    discard args.ready[].fetchAdd(1, moRelease)
    while not args.gate[].load(moAcquire):
      cpuRelax()
    var total = 0'i64
    for i in 0..<iterations:
      let obj = install(i)
      total += int64(obj.first) + int64(obj.eighth)
    args.checksum[] = total

proc measure(workerCount: int) =
  var gate: Atomic[bool]
  var ready: Atomic[int]
  var workers: array[8, Thread[Worker]]
  var totals: array[8, int64]
  for i in 0..<workerCount:
    createThread(workers[i], work, Worker(gate: addr gate, ready: addr ready,
      checksum: addr totals[i]))
  while ready.load(moAcquire) != workerCount:
    cpuRelax()
  let start = getMonoTime()
  gate.store(true, moRelease)
  for i in 0..<workerCount:
    joinThread(workers[i])
  let elapsed = (getMonoTime() - start).inNanoseconds
  for i in 0..<workerCount:
    doAssert totals[i] == int64(iterations) * (iterations - 1 + 7)
  echo "workers=", workerCount, " ns_per_agent=",
    elapsed.float / (workerCount * iterations).float

for workers in [1, 2, 4, 8]:
  measure(workers)
