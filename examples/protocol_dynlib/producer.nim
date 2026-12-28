import sigils/[actors, binny, core, selectors, threads]
import sigils/[reactive, collections]
import sigils/rpcs/[router, json/jrFraming]
when defined(features.sigils.ipc):
  import sigils/rpcs/[cborRpc, cbor/crFraming]
when defined(features.sigils.ipc) and (defined(features.sigils.chronos) or defined(features.sigils.httpChronos)):
  import sigils/ipc/chronosTransport
  import sigils/http/experimental/openssl/tlsstream as sigilsTls
from ./counterparts import resetRequested
import ./counterprotocol
from ./alternate import nil
export counterprotocol except HiddenCounterProtocol, hiddenValue, increment

protocol Counting of CounterProtocol:
  method increment(self: Counter, amount: int): int =
    self.value += amount
    emit self.changed(self.value)
    self.value

  method adjust(self: Counter, adjustments: seq[CounterAdjustment]):
      Option[CounterAdjustment] =
    for adjustment in adjustments:
      self.value += adjustment.amount
    some(CounterAdjustment(amount: self.value))

protocol CountingByTens of CounterProtocol:
  method increment(self: Counter, amount: int): int =
    self.value += amount * 10
    self.value

proc countingByTensImplementation*(): ProtocolImplementation =
  CountingByTens.init()

proc newCounter*(): Counter =
  Counter().withProtocol(Counting)

proc newCounterSettings*(): Counter =
  Counter().withProto()

proc newTextCounter*(): TextCounter =
  TextCounter()

proc newSignalSource*(): Agent =
  AgentActor()

proc checkedIncrement*(counter: Counter, amount: int): int =
  if counter.isNil:
    raise newException(ValueError, "counter must not be nil")
  if amount < 0:
    raise newException(ValueError, "increment must be nonnegative")
  counter.value += amount
  emit counter.changed(counter.value)
  counter.value

proc requireHiddenValue*(counter: Counter): int =
  counter.hiddenValue()

proc requireHiddenAdoption*(counter: Counter) =
  discard counter.adopt(HiddenCounterProtocol)

proc rejectSharedMove*() =
  let worker = getCurrentSigilThread()
  var actor = AgentActor()
  let alias = actor
  discard actor.moveToThread(worker)
  doAssert not alias.isNil

type NativeSlotEnv = ref object of SlotEnv

proc newSlotEnvironment*(): SlotEnv =
  NativeSlotEnv()

proc newSigilsSubclass*(kind: int): Agent =
  case kind
  of 0: SigilEffect()
  of 1: Sigil[int]()
  of 2: CollectionSource()
  of 3: CollectionValue[int]()
  of 4: SigilTimer()
  of 5: AgentProxyShared()
  else: nil

proc raiseSigilsError*(kind: int) =
  case kind
  of 0: raise newException(AgentSlotError, "agent slot")
  of 1: raise newException(SigilRpcEncodeError, "encode")
  of 2: raise newException(SigilRpcDecodeError, "decode")
  of 3: raise newException(ConversionError, "conversion")
  of 4: raise newException(MessageQueueFullError, "queue full")
  of 5: raise newException(UnableToSubscribe, "subscribe")
  of 6:
    let error = newException(RpcRouteError, "route")
    error.code = 123
    raise error
  of 7: raise newException(JsonRpcFrameError, "json frame")
  of 8:
    when defined(features.sigils.ipc):
      raise newException(CborRpcProtocolError, "cbor protocol")
  of 9:
    when defined(features.sigils.ipc):
      raise newException(CborRpcFrameError, "cbor frame")
  of 10:
    when defined(features.sigils.ipc) and (defined(features.sigils.chronos) or defined(features.sigils.httpChronos)):
      raise newException(IpcConnectionError, "ipc connection")
  of 11:
    when defined(features.sigils.ipc) and (defined(features.sigils.chronos) or defined(features.sigils.httpChronos)):
      let error = newException(IpcRemoteError, "ipc remote")
      error.code = 456
      raise error
  of 12:
    when defined(features.sigils.ipc) and (defined(features.sigils.chronos) or defined(features.sigils.httpChronos)):
      raise newException(sigilsTls.TLSStreamError, "tls stream")
  of 13:
    when defined(features.sigils.ipc) and (defined(features.sigils.chronos) or defined(features.sigils.httpChronos)):
      raise newException(sigilsTls.TLSStreamHandshakeError, "tls handshake")
  of 14:
    when defined(features.sigils.ipc) and (defined(features.sigils.chronos) or defined(features.sigils.httpChronos)):
      raise newException(sigilsTls.TLSStreamInitError, "tls init")
  of 15:
    when defined(features.sigils.ipc) and (defined(features.sigils.chronos) or defined(features.sigils.httpChronos)):
      raise newException(sigilsTls.TLSStreamReadError, "tls read")
  of 16:
    when defined(features.sigils.ipc) and (defined(features.sigils.chronos) or defined(features.sigils.httpChronos)):
      raise newException(sigilsTls.TLSStreamWriteError, "tls write")
  of 17:
    when defined(features.sigils.ipc) and (defined(features.sigils.chronos) or defined(features.sigils.httpChronos)):
      let error = newException(sigilsTls.TLSStreamProtocolError, "tls protocol")
      error.errCode = 789
      raise error
  else: raise newException(ValueError, "unknown error")

proc requestReset*(source: DynamicAgent) =
  emit source.resetRequested()

exportProtocolImplementation(CountingByTens, countingByTensImplementation)
