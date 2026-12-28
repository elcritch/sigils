import private/typeidentity
import std/[isolation, strutils, syncio, tables]
import cloneutils
import features

export cloneutils, features

when sigilsSigilNameStackEnabled:
  import std/hashes
  import stack_strings
  export stack_strings

export tables

type FastErrorCodes* = enum
  # Error messages
  FAST_PARSE_ERROR = -27
  INVALID_REQUEST = -26
  METHOD_NOT_FOUND = -25
  INVALID_PARAMS = -24
  INTERNAL_ERROR = -23
  SERVER_ERROR = -22

when sigilsSigilNameStringEnabled:
  type SigilName* = string
else:
  type SigilName* = StackString[48]

  func hash*(name: SigilName): Hash {.inline.} =
    ## Match StackString equality even when bytes after the end differ.
    hash(name.toOpenArray())

  func `==`*(a, b: SigilName): bool {.inline.} =
    when nimvm:
      a.toOpenArray() == b.toOpenArray()
    else:
      a.len == b.len and equalMem(addr a.data[0], addr b.data[0], a.len)

binnyNamedTypesDeclaredIn(sigilsTypeSourceRoot & "protocol.nim", ["SigilRpcEncodeError", "SigilRpcDecodeError"]):
  type
    SigilRpcEncodeError* = object of CatchableError ## Remote RPC encode failure.
    SigilRpcDecodeError* = object of CatchableError ## Remote RPC decode failure.

when defined(features.sigils.ipc):
  type
    SigilIpcEncodeError* = SigilRpcEncodeError
    SigilIpcDecodeError* = SigilRpcDecodeError

when defined(nimscript) or defined(useJsonSerde) or defined(sigilsJsonSerde):
  import std/[json, jsonutils]
  export json
elif sigilsCborSerdeEnabled:
  import cborious
  export cborious
else:
  import svariant
  export svariant

type
  SigilParamsMode {.pure.} = enum
    Copy
    Consume

  SigilParams* {.acyclic.} = object ## Implementation-specific call payload.
    mode: SigilParamsMode
    when defined(nimscript) or defined(useJsonSerde) or defined(sigilsJsonSerde):
      payload*: JsonNode
    elif sigilsCborSerdeEnabled:
      payload*: CborStream
    else:
      payload*: Variant
      cloner*: VariantCloner

type
  RequestType* {.size: sizeof(uint8).} = enum
    # Fast RPC Types
    Request = 5
    Response = 6
    Notify = 7
    Error = 8
    Subscribe = 9
    Publish = 10
    SubscribeStop = 11
    PublishDone = 12
    SystemRequest = 19
    Unsupported = 23
    # rtpMax = 23 # numbers less than this store in single mpack/cbor byte

  SigilId* = distinct int

  SigilRequest* = object
    kind*: RequestType
    origin*: SigilId
    procName*: SigilName
    params*: SigilParams # - we handle params below

  SigilRequestTy*[T] = SigilRequest

  SigilResponse* = object
    kind*: RequestType
    id*: int
    result*: SigilParams # - we handle params below

  SigilError* = ref object
    code*: FastErrorCodes
    msg*: string # trace*: seq[(string, string, int)]

binnyNamedTypesDeclaredIn(sigilsTypeSourceRoot & "protocol.nim", ["ConversionError"]):
  type
    ConversionError* = object of CatchableError

type
  SigilErrorStackTrace* = object
    code*: int
    msg*: string
    stacktrace*: seq[string]

proc isConsumedDelivery*(params: SigilParams): bool {.inline.} =
  params.mode == SigilParamsMode.Consume

proc markConsumedDelivery*(params: var SigilParams) {.inline.} =
  params.mode = SigilParamsMode.Consume

func compareSigilName*(a, b: SigilName): int {.inline.} =
  when sigilsSigilNameStackEnabled:
    when nimvm:
      result = cmp($a, $b)
    else:
      # Match string ordering, including embedded NULs, ignoring unused capacity.
      result = cmpMem(addr a.data[0], addr b.data[0], min(a.len, b.len))
      if result == 0:
        result = a.len - b.len
  else:
    cmp(a, b)

proc clone*(
    params: SigilParams, mode: CloneMode = defaultCloneMode
): SigilParams =
  when defined(nimscript) or defined(useJsonSerde) or defined(sigilsJsonSerde):
    result.payload = params.payload
  elif sigilsCborSerdeEnabled:
    result.payload = params.payload
  else:
    if not params.payload.isNil:
      if params.cloner.isNil:
        raise newException(ValueError, "cannot clone SigilParams without a cloner")
      result.payload = params.cloner(
        params.payload, deliveryCloneMode(mode)
      )
      result.cloner = params.cloner

proc clone*(
    req: SigilRequest, mode: CloneMode = defaultCloneMode
): SigilRequest =
  result = SigilRequest(
    kind: req.kind,
    origin: req.origin,
    procName: req.procName,
    params: req.params.clone(mode),
  )

proc `$`*(id: SigilId): string =
  "0x" & id.int.toHex(16)

proc rpcPack*(res: SigilParams): SigilParams {.inline.} =
  result = res

when not (
  defined(nimscript) or defined(useJsonSerde) or defined(sigilsJsonSerde) or
  sigilsCborSerdeEnabled
):
  proc rpcPack*[T](res: sink Isolated[T]): SigilParams =
    ## Pack an isolated value directly for destructive Variant extraction.
    ## This overload does not cover tuples containing isolated arguments.
    ## Reuse and fanout reject the missing cloner.
    result = SigilParams(payload: newOwnedVariant(ensureMove(res)))

proc rpcPack*[T](res: sink T): SigilParams =
  when defined(nimscript) or defined(useJsonSerde) or defined(sigilsJsonSerde):
    let jn = toJson(res)
    result = SigilParams(payload: jn)
  elif sigilsCborSerdeEnabled:
    var buf {.global, threadvar.}: CborStream
    buf = CborStream.init()
    buf.setPosition(0)
    buf.pack(res)
    result = SigilParams(payload: buf)
  else:
    result = SigilParams(
      payload: newOwnedVariant(ensureMove(res)),
      cloner: clonerFor(T),
    )

proc rpcUnpack*[T](obj: var T, ss: SigilParams) =
  when defined(nimscript) or defined(useJsonSerde) or defined(sigilsJsonSerde):
    obj.fromJson(ss.payload)
  elif sigilsCborSerdeEnabled:
    ss.payload.setPosition(0)
    obj = unpack(ss.payload, T)
  else:
    assert not ss.payload.isNil
    obj = ss.payload.get(T)

proc rpcUnpackMove*[T](obj: var T, ss: sink SigilParams) =
  ## Consume a uniquely owned packed value for a sink slot.
  when defined(nimscript) or defined(useJsonSerde) or defined(sigilsJsonSerde):
    obj.fromJson(ss.payload)
  elif sigilsCborSerdeEnabled:
    ss.payload.setPosition(0)
    obj = unpack(ss.payload, T)
  else:
    assert not ss.payload.isNil
    obj = ss.payload.takeVariant(T)

proc wrapResponse*(id: SigilId, resp: SigilParams,
    kind = Response): SigilResponse =
  # echo "WRAP RESP: ", id, " kind: ", kind
  result.kind = kind
  result.id = id.int
  result.result = resp

proc wrapResponseError*(id: SigilId, err: SigilError): SigilResponse =
  stderr.writeLine("WRAP ERROR: ", id, " err: ", err.repr)
  result.kind = Error
  result.id = id.int
  result.result = rpcPack(err)

proc initSigilRequest*[S, T](
    procName: SigilName,
    args: sink T,
    origin: SigilId = SigilId(-1),
    reqKind: RequestType = Request,
): SigilRequestTy[S] =
  result = SigilRequestTy[S](
    kind: reqKind,
    origin: origin,
    procName: procName,
    params: rpcPack(ensureMove args)
  )

const sigilsMaxSignalLength* {.intdefine.} = 48

when sigilsSigilNameStringEnabled:
  proc toSigilName*(name: static string): SigilName =
    return name

  proc toSigilName*(name: string): SigilName =
    return name

else:
  proc toSigilName*(name: IndexableChars): SigilName =
    return toStackString(name, sigilsMaxSignalLength)

  proc toSigilName*(name: static string): SigilName =
    return toStackString(name, sigilsMaxSignalLength)

  proc toSigilName*(name: string): SigilName =
    return toStackString(name, sigilsMaxSignalLength)

template sig*(name: static string): SigilName =
  ## Create a sigil name from a string literal.
  toSigilName(name)

template sigName*(name: static string): SigilName {.deprecated: "use sig\"name\"".} =
  sig(name)

template sn*(name: static string): SigilName {.deprecated: "use sig\"name\"".} =
  sig(name)

const AnySigilName* = toSigilName(":any:")
