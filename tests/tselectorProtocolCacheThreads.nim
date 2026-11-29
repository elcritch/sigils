{.define: thetosTrackAllocs.}

import std/unittest
import sigils/selectors
import thetos/private/core

when defined(posix):
  import std/posix

type CacheReceiver = ref object of DynamicAgent

protocol CacheProtocol from CacheReceiver:
  method cachedValue(self: CacheReceiver): int = 1

protocol ExtraProtocol:
  method extraValue(): int
  method optionalValue(): int {.optional.}

protocol ExtraImplementation of ExtraProtocol:
  method extraValue(self: CacheReceiver): int = 2
  method optionalValue(self: CacheReceiver): int = 3

protocol AppExtraImplementation of ExtraProtocol:
  method extraValue(self: CacheReceiver): int = 42

protocol OtherExtraImplementation of ExtraProtocol:
  method extraValue(self: CacheReceiver): int = 7

proc checkProtocols(expected: int) =
  let receiver = CacheReceiver().withProto().withProtocol(ExtraImplementation)
  doAssert receiver.cachedValue == 1
  doAssert receiver.extraValue == expected

proc nimWorker(expected: int) {.thread.} =
  {.cast(gcsafe).}:
    # The receiver is confined to this worker and has no user callbacks.
    checkProtocols(expected)

proc runNimWorkers(expected: int) =
  var workers: array[16, Thread[int]]
  for worker in workers.mitems:
    createThread(worker, nimWorker, expected)
  for worker in workers.mitems:
    joinThread(worker)

when defined(posix):
  proc foreignWorker(_: pointer): pointer {.noconv.} =
    setupForeignThreadGc()
    try:
      checkProtocols(2)
    finally:
      tearDownForeignThreadGc()

  proc runForeignWorkers() =
    for _ in 0..<8:
      var worker: Pthread
      doAssert pthread_create(addr worker, nil, foreignWorker, nil) == 0
      doAssert pthread_join(worker, nil) == 0

suite "generated protocol caches across threads":
  test "repeated Nim workers reuse protocol maps":
    let liveBeforeWarmup = liveAllocations()
    runNimWorkers(2)
    checkProtocols(2)
    let liveAfterWarmup = liveAllocations()
    check liveAfterWarmup > liveBeforeWarmup
    runNimWorkers(2)
    check liveAllocations() == liveAfterWarmup

  when defined(posix):
    test "foreign threads can exit without leaking protocol maps":
      runForeignWorkers()
      let liveAfterWarmup = liveAllocations()
      runForeignWorkers()
      check liveAllocations() == liveAfterWarmup

  test "overrides select a cached variant for subsequent installations":
    let before = CacheReceiver().withProto().withProtocol(ExtraImplementation)
    overrideProtocol(ExtraImplementation, AppExtraImplementation)
    defer:
      clearProtocolOverride(ExtraImplementation)

    let after = CacheReceiver().withProto().withProtocol(ExtraImplementation)
    check before.extraValue == 2
    check before.optionalValue == 3
    check after.cachedValue == 1
    check after.extraValue == 42
    check not after.respondsTo(optionalValue)
    check after.hasAdopted(ExtraProtocol)
    check CacheReceiver().withProtocol(OtherExtraImplementation).extraValue == 7
    check CacheReceiver().withProtocol(ExtraImplementation.init()).extraValue == 2

    let liveAfterWarmup = liveAllocations()
    runNimWorkers(42)
    check liveAllocations() == liveAfterWarmup

    overrideProtocol(ExtraImplementation, OtherExtraImplementation)
    checkProtocols(7)
    clearProtocolOverride(ExtraImplementation)
    checkProtocols(2)
    check after.extraValue == 42
