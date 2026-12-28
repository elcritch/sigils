## Compare connection bookkeeping and receiver teardown across implementations.
import std/[atomics, monotimes, strformat, times]
import sigils
import sigils/closures

type
  Source = ref object of Agent
  Listener = ref object of Agent
    value: int

proc changed(source: Agent, value: int) {.signal.}
proc receive(target: Listener, value: int) {.slot.} =
  target.value = value

proc report(name: string, elapsed: int64, operations: int) =
  echo &"{name},{float(elapsed) / float(operations):.2f}"

proc independentSources(fanIn: int) =
  const batchSize = 128
  let batches = 256 div max(1, fanIn)
  let receivers = batches * batchSize
  var connectNs, disconnectNs, destroyNs: int64
  for _ in 1 .. batches:
    var sources = newSeq[Agent](batchSize * fanIn)
    var targets = newSeq[Listener](batchSize)
    for source in sources.mitems:
      source = Agent()
    for target in targets.mitems:
      target = Listener()

    let connectStart = getMonoTime()
    for i, target in targets:
      for j in 0 ..< fanIn:
        connect(sources[i * fanIn + j], changed, target, receive)
    connectNs += (getMonoTime() - connectStart).inNanoseconds
    doAssert targets[^1].listening.len == fanIn

    let disconnectStart = getMonoTime()
    for i, target in targets:
      for j in 0 ..< fanIn:
        disconnect(sources[i * fanIn + j], changed, target, receive)
    disconnectNs += (getMonoTime() - disconnectStart).inNanoseconds
    doAssert targets[^1].listening.len == 0

    # Use fresh receivers so teardown sees the same allocation history as a
    # receiver that has only been connected once.
    for i, target in targets.mpairs:
      target = Listener()
      for j in 0 ..< fanIn:
        connect(sources[i * fanIn + j], changed, target, receive)

    let destroyStart = getMonoTime()
    for target in targets.mitems:
      target = nil
    destroyNs += (getMonoTime() - destroyStart).inNanoseconds
    for source in sources:
      doAssert not source.hasConnections()

  if fanIn != 0:
    report(&"connect/{fanIn}", connectNs, receivers * fanIn)
    report(&"disconnect/{fanIn}", disconnectNs, receivers * fanIn)
  report(&"destroy/{fanIn}", destroyNs, receivers)

proc closureChain(target: Listener, fanIn: int): Agent =
  result = Source()
  var source = result
  for _ in 1 ..< fanIn:
    let next = Source()
    closureScope:
      let owned = next
      discard connectTo(source, changed, target) do (self: Listener, value: int):
        self.value = value + ord(owned.isNil)
    source = next
  connect(source, changed, target, receive)

proc cascadingSources(fanIn: int) =
  const batchSize = 128
  let batches = 256 div fanIn
  var destroyNs: int64
  for _ in 1 .. batches:
    var targets: array[batchSize, Listener]
    var sources: array[batchSize, Agent]
    for i, target in targets.mpairs:
      target = Listener()
      sources[i] = closureChain(target, fanIn)
      doAssert target.listening.len == fanIn
    let start = getMonoTime()
    for target in targets.mitems:
      target = nil
    destroyNs += (getMonoTime() - start).inNanoseconds
    for source in sources:
      doAssert not source.hasConnections()
  report(&"cascade/{fanIn}", destroyNs, batches * batchSize)

proc disconnectChain(target: Listener, fanIn: int): tuple[
    source: Agent, connection: SlotConnection] =
  var source: Agent = Source()
  var connection = connectTo(source, changed, target) do (
      self: Listener, value: int):
    self.value = value
  for _ in 1 ..< fanIn:
    let next = source
    let owner = Source()
    closureScope:
      let owned = next
      connection = connectTo(owner, changed, target) do (
          self: Listener, value: int):
        self.value = value + ord(owned.isNil)
    source = owner
  result = (source, connection)

proc disconnectCascades(fanIn: int) =
  const batchSize = 128
  let batches = 256 div fanIn
  var disconnectNs: int64
  for _ in 1 .. batches:
    var targets: array[batchSize, Listener]
    var chains: array[batchSize, tuple[source: Agent,
        connection: SlotConnection]]
    for i, target in targets.mpairs:
      target = Listener()
      chains[i] = disconnectChain(target, fanIn)
      doAssert target.listening.len == fanIn
    let start = getMonoTime()
    for chain in chains.mitems:
      doAssert chain.connection.disconnect()
      # The handle also owns the closure, so release it to complete the cascade.
      chain.connection = default(SlotConnection)
    disconnectNs += (getMonoTime() - start).inNanoseconds
    for i, target in targets:
      doAssert target.listening.len == 0
      doAssert not chains[i].source.hasConnections()
  report(&"disconnect-cascade/{fanIn}", disconnectNs, batches * batchSize)

const actorIterations = 50_000

type ActorWork = object
  target: WeakRef[Agent]
  source: WeakRef[Agent]
  ready: ptr Atomic[int]
  start: ptr Atomic[bool]

proc churn(work: ActorWork) {.thread.} =
  discard work.ready[].fetchAdd(1, moRelease)
  while not work.start[].load(moAcquire):
    discard
  for _ in 1 .. actorIterations:
    work.target[].addListener(work.source)
    work.target[].delListener(work.source)

proc actorListeners(workerCount: int) =
  const maxWorkers = 4
  let target = AgentActor()
  target.ensureActorReady()
  var sources: array[maxWorkers, Agent]
  var workers: array[maxWorkers, Thread[ActorWork]]
  var ready: Atomic[int]
  var start: Atomic[bool]
  for i in 0 ..< workerCount:
    sources[i] = Agent()
    createThread(workers[i], churn, ActorWork(
      target: Agent(target).unsafeWeakRef(), source: sources[i].unsafeWeakRef(),
      ready: addr ready, start: addr start))
  while ready.load(moAcquire) != workerCount:
    discard
  let begin = getMonoTime()
  start.store(true, moRelease)
  joinThreads(workers.toOpenArray(0, workerCount - 1))
  report(&"actor/{workerCount}", (getMonoTime() - begin).inNanoseconds,
      workerCount * actorIterations)
  doAssert target.listening.len == 0
  # Keep the weak keys alive until all workers have joined.
  for i in 0 ..< workerCount:
    doAssert not sources[i].isNil

for fanIn in [0, 1, 4, 16, 64]:
  independentSources(fanIn)
for fanIn in [1, 2, 4, 8, 16, 64]:
  cascadingSources(fanIn)
for fanIn in [1, 2, 4, 8, 16]:
  disconnectCascades(fanIn)
for workers in [1, 4]:
  actorListeners(workers)
