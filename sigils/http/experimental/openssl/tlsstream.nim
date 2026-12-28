import sigils/private/typeidentity
## Experimental compile-time replacement for chronos/streams/tlsstream. All I/O goes
## through the supplied Chronos streams, including TLS over CONNECT tunnels.
{.push raises: [].}
import std/envvars
from std/net import isIpAddress
import chronos/[asyncloop, asyncsync, config]
import chronos/streams/asyncstream
import ./bindings
export asyncloop, asyncsync, asyncstream

const
  sigilsChronosOpenSSL* = true
  TLSSessionCacheBufferSize* = chronosTLSSessionCacheBufferSize
  RecordSize = 16384

binnyNamedTypesDeclaredIn(sigilsTypeSourceRoot & "http/experimental/openssl/tlsstream.nim", ["TLSStreamError", "TLSStreamHandshakeError", "TLSStreamInitError", "TLSStreamReadError", "TLSStreamWriteError", "TLSStreamProtocolError"]):
  type
    TLSStreamError* = object of AsyncStreamError
    TLSStreamHandshakeError* = object of TLSStreamError
    TLSStreamInitError* = object of TLSStreamError
    TLSStreamReadError* = object of TLSStreamError
    TLSStreamWriteError* = object of TLSStreamError
    TLSStreamProtocolError* = object of TLSStreamError
      errCode*: int

type
  TLSVersion* {.pure.} = enum
    TLS10 = 0x0301, TLS11 = 0x0302, TLS12 = 0x0303, TLS13 = 0x0304

  TLSFlags* {.pure.} = enum
    NoVerifyHost, NoVerifyServerName, EnforceServerPref, NoRenegotiation,
    TolerateNoClientAuth, FailOnAlpnMismatch


  PEMElement* = object
    name*: string
    data*: seq[byte]

  Owned[T] = object
    handle: T

proc `=copy`[T](dest: var Owned[T], src: Owned[T]) {.error.}
proc `=destroy`[T](owner: Owned[T]) =
  when T is Ssl: SSL_free(owner.handle)
  elif T is Ctx: SSL_CTX_free(owner.handle)
  elif T is Key: EVP_PKEY_free(owner.handle)
  elif T is Cert: X509_free(owner.handle)

type
  TLSPrivateKey* = ref Owned[Key]
  TLSCertificate* = ref object
    chain: seq[Owned[Cert]]
  TrustAnchorStore* = ref object
    roots: TLSCertificate

  Context = ref object
    native: Owned[Ctx]
    protocols: seq[byte]
    certificate: TLSCertificate
    privateKey: TLSPrivateKey
    minVersion, maxVersion: TLSVersion
    flags: set[TLSFlags]

  TLSSessionCache* = ref object
    capacity: clong
    context: Context

  # Readers and writers own this common state without a reference cycle.
  Session = ref object
    context: Context
    native: Owned[Ssl]
    input: AsyncStreamReader
    output: AsyncStreamWriter
    handshakeLock, writeLock, flushLock: AsyncLock
    ready, stopped, readerClosed, writerClosed: bool
    error: ref AsyncStreamError
    # Borrow the endpoints only for synchronous state changes. Each
    # endpoint unregisters itself before its storage can go away.
    reader {.cursor.}: AsyncStreamReader
    writer {.cursor.}: AsyncStreamWriter
    incoming, outgoing: array[RecordSize, byte]
    readFut: Future[int].Raising([CancelledError, AsyncStreamError])
    writeFut: Future[void].Raising([CancelledError, AsyncStreamError])

  Endpoint = object
    session: Session
    isWriter: bool

proc `=destroy`(link: Endpoint) =
  if link.session != nil:
    if link.isWriter: link.session.writer = nil
    else: link.session.reader = nil
    `=destroy`(link.session)

proc `=copy`(dest: var Endpoint, src: Endpoint) {.error.}

binnyNamedTypesDeclaredIn(sigilsTypeSourceRoot & "http/experimental/openssl/tlsstream.nim", ["TLSStreamReader", "TLSStreamWriter", "TLSAsyncStream"]):
  type
    TLSStreamReader* = ref object of AsyncStreamReader
      link: Endpoint
    TLSStreamWriter* = ref object of AsyncStreamWriter
      link: Endpoint
    TLSAsyncStream* = ref object of RootRef
      reader*: TLSStreamReader
      writer*: TLSStreamWriter
    SomeTLSStreamType* = TLSStreamReader | TLSStreamWriter | TLSAsyncStream

proc protocolError(message: string): ref TLSStreamProtocolError =
  let code = ERR_get_error()
  result = newException(TLSStreamProtocolError, message)
  if code != 0:
    var buf: array[256, char]
    ERR_error_string_n(code, cast[cstring](addr buf[0]), buf.len.csize_t)
    result.errCode = int(code)
    result.msg.add(": " & $cast[cstring](addr buf[0]))

template requireInit(success: bool, message: string) =
  if not success:
    raise newException(TLSStreamInitError, protocolError(message).msg)

proc pemDecode*(data: openArray[char]): seq[PEMElement] {.
    raises: [TLSStreamProtocolError].} =
  ERR_clear_error()
  if data.len == 0 or data.len > high(cint).int:
    raise protocolError("Invalid PEM length")
  let bio = BIO_new_mem_buf(unsafeAddr data[0], cint(data.len))
  if bio == nil:
    raise protocolError("Could not allocate PEM buffer")
  defer: discard BIO_free(bio)
  while BIO_ctrl_pending(bio) > 0:
    var
      name, header: cstring
      bytes: ptr byte
      length: clong
    if PEM_read_bio(bio, addr name, addr header, addr bytes, addr length) != 1:
      if result.len > 0 and sigils_pem_end() == 1:
        ERR_clear_error()
        break
      raise protocolError("Invalid PEM encoding")
    defer:
      OPENSSL_free(name)
      OPENSSL_free(header)
      OPENSSL_free(bytes)
    if length <= 0:
      raise protocolError("Empty PEM element")
    var item = PEMElement(name: $name, data: newSeq[byte](length))
    copyMem(addr item.data[0], bytes, length)
    result.add(move item)

proc init*(T: typedesc[TLSPrivateKey], data: openArray[byte]): TLSPrivateKey {.
    raises: [TLSStreamProtocolError].} =
  ERR_clear_error()
  if data.len == 0 or data.len > high(clong).int:
    raise protocolError("Invalid private key length")
  new(result)
  result.handle = sigils_key(unsafeAddr data[0], clong(data.len))
  if result.handle == nil:
    raise protocolError("Invalid private key")

proc init*(T: typedesc[TLSPrivateKey], data: openArray[char]): TLSPrivateKey {.
    raises: [TLSStreamProtocolError].} =
  for item in pemDecode(data):
    if item.name == "PRIVATE KEY":
      return T.init(item.data)
  raise protocolError("Expected an unencrypted PKCS#8 private key")

proc init*(T: typedesc[TLSCertificate], data: openArray[
    char]): TLSCertificate {.
    raises: [TLSStreamProtocolError].} =
  new(result)
  for item in pemDecode(data):
    if item.name == "CERTIFICATE":
      let cert = sigils_cert(unsafeAddr item.data[0], clong(item.data.len))
      if cert == nil:
        raise protocolError("Invalid certificate")
      result.chain.add(Owned[Cert](handle: cert))
  if result.chain.len == 0:
    raise protocolError("No certificates in PEM")

proc new*(T: typedesc[TrustAnchorStore], pem: openArray[
    char]): TrustAnchorStore {.
    raises: [TLSStreamProtocolError].} =
  ## Use only the supplied CA certificates in place of system trust.
  TrustAnchorStore(roots: TLSCertificate.init(pem))

proc init*(T: typedesc[TLSSessionCache],
    size: int = TLSSessionCacheBufferSize): TLSSessionCache =
  # Chronos expresses capacity in bytes, estimating 100 bytes per entry.
  TLSSessionCache(capacity: clong(max(1, size div 100)))

proc encodeProtocols(protocols: openArray[string], fail: bool): seq[byte] {.
    raises: [TLSStreamInitError].} =
  if protocols.len == 0: return
  result = @[byte(fail), 0, 0]
  for name in protocols:
    if name.len notin 1..255 or result.len + name.len > 65535:
      raise newException(TLSStreamInitError, "Invalid ALPN protocol list")
    result.add(byte(name.len))
    for ch in name: result.add(byte(ch))
  result[1] = byte((result.len - 3) shr 8)
  result[2] = byte((result.len - 3) and 255)

proc newContext(server: bool, cert: TLSCertificate, key: TLSPrivateKey,
    minVersion, maxVersion: TLSVersion, flags: set[TLSFlags],
    protocols: openArray[string], cache: TLSSessionCache = nil): Context {.
    raises: [TLSStreamInitError].} =
  ERR_clear_error()
  requireInit(minVersion <= maxVersion, "Invalid TLS version range")
  requireInit((cert != nil) == (key != nil) and (not server or cert != nil),
    "Certificate and private key must be supplied together")
  let encoded = encodeProtocols(protocols, FailOnAlpnMismatch in flags)
  if cache != nil and cache.context != nil:
    let ctx = cache.context
    # Never resume sessions across credentials or different server policies.
    if ctx.certificate == cert and ctx.privateKey == key and
        ctx.minVersion == minVersion and ctx.maxVersion == maxVersion and
        ctx.flags == flags and ctx.protocols == encoded:
      return ctx
  result = Context(certificate: cert, privateKey: key, protocols: encoded,
    flags: flags, minVersion: minVersion, maxVersion: maxVersion)
  let ctx = sigils_context()
  requireInit(ctx != nil, "Could not create TLS context")
  result.native.handle = ctx
  let capacity = if cache == nil: 0.clong else: cache.capacity
  requireInit(sigils_options(ctx, cint(minVersion), cint(maxVersion),
    cint(server), cint(EnforceServerPref in flags), capacity) == 1,
    "Could not configure TLS")
  if cert != nil:
    requireInit(cert.chain.len > 0 and key.handle != nil and
      SSL_CTX_use_certificate(ctx, cert.chain[0].handle) == 1,
      "Could not load certificate")
    for i in 1..<cert.chain.len:
      requireInit(SSL_CTX_add1_chain_cert(ctx, cert.chain[i].handle) == 1,
        "Could not load certificate chain")
    requireInit(SSL_CTX_use_PrivateKey(ctx, key.handle) == 1 and
      SSL_CTX_check_private_key(ctx) == 1, "Invalid private key for certificate")
  if result.protocols.len > 0:
    requireInit(sigils_alpn(ctx, addr result.protocols[0], cint(server)) == 1,
      "Could not configure ALPN")
  if cache != nil: cache.context = result

template withLock(lock: AsyncLock, body: untyped) =
  await lock.acquire()
  try:
    body
  finally:
    when declared(release2):
      lock.release2()
    else:
      try:
        lock.release()
      except AsyncLockError:
        raiseAssert "TLS lock released twice"

proc stop(s: Session, error: ref AsyncStreamError = nil) =
  # Keep the first cause when cancelling I/O wakes the opposite direction.
  if s.stopped: return
  s.stopped = true
  s.error = error
  template update(endpoint: untyped) =
    if endpoint != nil and endpoint.state == AsyncStreamState.Running:
      if error == nil:
        endpoint.state = AsyncStreamState.Stopped
      else:
        endpoint.setError(error)
  update(s.reader)
  update(s.writer)

proc cancelIO(s: Session) {.async: (raises: []).} =
  if s.readFut != nil and not s.readFut.finished:
    await cancelAndWait(s.readFut)
  if s.writeFut != nil and not s.writeFut.finished:
    await cancelAndWait(s.writeFut)

proc checkOpen(s: Session) {.raises: [AsyncStreamError].} =
  if s.error != nil: raise s.error
  if s.stopped: raise newAsyncStreamUseClosedError()

proc flush(s: Session, alert = false) {.
    async: (raises: [CancelledError, AsyncStreamError]).} =
  let bio = SSL_get_wbio(s.native.handle)
  if BIO_ctrl_pending(bio) == 0: return
  # The read side can also generate output. Never let it overtake a write.
  withLock(s.flushLock):
    if not alert: s.checkOpen()
    while BIO_ctrl_pending(bio) > 0:
      let count = BIO_read(bio, addr s.outgoing[0], RecordSize)
      if count <= 0: raise protocolError("TLS output error")
      s.writeFut = s.output.write(addr s.outgoing[0], count)
      try:
        await s.writeFut
      finally:
        s.writeFut = nil

proc receive(s: Session): Future[bool] {.
    async: (raises: [CancelledError, AsyncStreamError]).} =
  s.checkOpen()
  if s.readFut != nil:
    raise newException(TLSStreamReadError, "Concurrent TLS reads")
  s.readFut = s.input.readOnce(addr s.incoming[0], RecordSize)
  try:
    let n = await s.readFut
    if n == 0: return false
    if BIO_write(SSL_get_rbio(s.native.handle), addr s.incoming[0], cint(n)) != n:
      raise protocolError("TLS input error")
    return true
  finally:
    s.readFut = nil

type Operation = enum
  Negotiate, ReadData, WriteData, Shutdown

proc drive(s: Session, op: Operation, data: pointer = nil, length = 0):
    Future[int] {.async: (raises: [CancelledError, AsyncStreamError]).} =
  # Retry with exactly the same application buffer. Drain outbound records
  # before waiting for input, including the final flight of a handshake.
  let ssl = s.native.handle
  try:
    while true:
      s.checkOpen()
      ERR_clear_error()
      let ret =
        case op
        of Negotiate: SSL_do_handshake(ssl)
        of ReadData: SSL_read(ssl, data, cint(min(length, RecordSize)))
        of WriteData: SSL_write(ssl, data, cint(min(length, RecordSize)))
        of Shutdown: SSL_shutdown(ssl)
      if ret > 0 or (op == Shutdown and ret == 0):
        await s.flush()
        return int(ret)
      # No other OpenSSL call or suspension before SSL_get_error.
      let error = SSL_get_error(ssl, ret)
      if error == SSL_ERROR_ZERO_RETURN and op == ReadData:
        return 0
      if error != SSL_ERROR_WANT_READ and error != SSL_ERROR_WANT_WRITE:
        # Save the thread-local OpenSSL error before flushing. A peer may
        # still be waiting for our alert even if the transport stays open.
        let cause = protocolError("TLS protocol error")
        s.stop(cause)
        if BIO_ctrl_pending(SSL_get_wbio(ssl)) > 0:
          try:
            await s.flush(alert = true).wait(1.seconds)
          except AsyncStreamError, AsyncTimeoutError:
            discard # A failed alert must not replace the original error.
        raise cause
      await s.flush()
      if error == SSL_ERROR_WANT_READ and not (await s.receive()):
        # Match Chronos' self-terminating protocol semantics for transport EOF.
        if op == ReadData: return 0
        raise newException(TLSStreamProtocolError, "Unexpected EOF during TLS")
  except CancelledError as exc:
    s.stop()
    await s.cancelIO()
    raise exc
  except AsyncStreamError as exc:
    s.stop(exc)
    await s.cancelIO()
    raise exc

proc handshake(s: Session) {.async: (raises: [CancelledError,
    AsyncStreamError]).} =
  s.checkOpen()
  if not s.ready:
    withLock(s.handshakeLock):
      if not s.ready:
        discard await s.drive(Negotiate)
        s.ready = true

proc handshake*(stream: SomeTLSStreamType): Future[void] {.
    async: (raw: true, raises: [CancelledError, AsyncStreamError]).} =
  when stream is TLSAsyncStream: stream.reader.link.session.handshake()
  else: stream.link.session.handshake()

proc handshaked*(stream: SomeTLSStreamType): bool =
  when stream is TLSAsyncStream: stream.reader.link.session.ready
  else: stream.link.session.ready

proc getSelectedAlpnProtocol*(stream: TLSAsyncStream): string =
  var length: cuint
  let data = sigils_selected(stream.reader.link.session.native.handle, addr length)
  if length > 0:
    result.setLen(length)
    copyMem(addr result[0], data, length)

proc readImpl(reader: AsyncStreamReader, buf: pointer, len: int): Future[int] {.
    async: (raises: [CancelledError, AsyncStreamError]).} =
  let s = TLSStreamReader(reader).link.session
  await s.handshake()
  let count = await s.drive(ReadData, buf, len)
  if count == 0 and not reader.closed:
    reader.state = AsyncStreamState.Finished
  return count

proc writeImpl(writer: AsyncStreamWriter, buf: pointer, len: int) {.
    async: (raises: [CancelledError, AsyncStreamError]).} =
  let s = TLSStreamWriter(writer).link.session
  # Serialize the first handshake with finish as well as subsequent writes.
  withLock(s.writeLock):
    if writer.closed or writer.finished:
      raise newAsyncStreamUseClosedError()
    await s.handshake()
    var offset = 0
    while offset < len:
      let p = cast[pointer](cast[uint](buf) + uint(offset))
      offset += await s.drive(WriteData, p, len - offset)

proc finishImpl(writer: AsyncStreamWriter) {.
    async: (raises: [CancelledError, AsyncStreamError]).} =
  let s = TLSStreamWriter(writer).link.session
  withLock(s.writeLock):
    if s.ready and not s.stopped and not writer.atEof:
      discard await s.drive(Shutdown)
    if writer.state == AsyncStreamState.Running:
      writer.state = AsyncStreamState.Finished

proc closeReader(reader: AsyncStreamReader) {.async: (raises: []).} =
  let s = TLSStreamReader(reader).link.session
  s.readerClosed = true
  if s.writerClosed:
    s.stop()
    await s.cancelIO()

proc closeWriter(writer: AsyncStreamWriter) {.async: (raises: []).} =
  let s = TLSStreamWriter(writer).link.session
  s.writerClosed = true
  if s.readerClosed:
    s.stop()
    await s.cancelIO()

proc wrap(ctx: Context, input: AsyncStreamReader, output: AsyncStreamWriter,
    bufferSize: int, server: bool, host: string): TLSAsyncStream {.
    raises: [TLSStreamInitError].} =
  requireInit(bufferSize > 0, "Invalid TLS buffer size")
  let s = Session(context: ctx, input: input, output: output,
    handshakeLock: newAsyncLock(), writeLock: newAsyncLock(),
        flushLock: newAsyncLock())
  s.native.handle = sigils_session(ctx.native.handle, cint(server),
    if host.len == 0: nil else: host.cstring, cint(isIpAddress(host)))
  requireInit(s.native.handle != nil, "Could not initialize TLS session")
  let
    reader = TLSStreamReader(link: Endpoint(session: s), rsource: input,
        tsource: input.tsource)
    writer = TLSStreamWriter(link: Endpoint(session: s, isWriter: true),
        wsource: output, tsource: output.tsource)
  s.reader = reader
  s.writer = writer
  var rv = AsyncStreamReaderVtbl.initSimpleVtbl(readImpl, bufferSize)
  rv.close = closeReader
  var wv = AsyncStreamWriterVtbl.initSimpleVtbl(writeImpl)
  wv.finish = finishImpl
  wv.close = closeWriter
  AsyncStreamReader(reader).init(rv)
  AsyncStreamWriter(writer).init(wv)
  TLSAsyncStream(reader: reader, writer: writer)

proc newTLSClientAsyncStream*(rsource: AsyncStreamReader,
    wsource: AsyncStreamWriter, serverName: string,
    bufferSize = RecordSize, minVersion = TLSVersion.TLS12,
    maxVersion = TLSVersion.TLS13, flags: set[TLSFlags] = {},
    trustAnchors: TrustAnchorStore = nil, certificate: TLSCertificate = nil,
    privateKey: TLSPrivateKey = nil, alpnProtocols: openArray[string] = []
): TLSAsyncStream {.raises: [TLSStreamInitError].} =
  let host = if NoVerifyServerName in flags: "" else: serverName
  if NoVerifyServerName notin flags and
      (host.len == 0 or host[0] == '.' or '\0' in host):
    raise newException(TLSStreamInitError, "Invalid TLS peer name")
  let
    ctx = newContext(false, certificate, privateKey, minVersion, maxVersion,
      flags, alpnProtocols)
    handle = ctx.native.handle
    file = getEnv("SSL_CERT_FILE")
    dir = getEnv("SSL_CERT_DIR")
  if trustAnchors != nil:
    requireInit(trustAnchors.roots != nil and trustAnchors.roots.chain.len > 0,
      "Empty TLS trust store")
    for cert in trustAnchors.roots.chain:
      requireInit(X509_STORE_add_cert(SSL_CTX_get_cert_store(handle),
        cert.handle) == 1, "Could not load CA certificate")
  requireInit(sigils_verify(handle,
    if file.len == 0: nil else: file.cstring,
    if dir.len == 0: nil else: dir.cstring,
    cint(trustAnchors != nil), cint(NoVerifyHost in flags)) == 1,
    "Could not load TLS trust store")
  wrap(ctx, rsource, wsource, bufferSize, false, host)

proc newTLSServerAsyncStream*(rsource: AsyncStreamReader,
    wsource: AsyncStreamWriter, privateKey: TLSPrivateKey,
    certificate: TLSCertificate, bufferSize = RecordSize,
    minVersion = TLSVersion.TLS11, maxVersion = TLSVersion.TLS13,
    cache: TLSSessionCache = nil, flags: set[TLSFlags] = {},
    alpnProtocols: openArray[string] = []
): TLSAsyncStream {.raises: [TLSStreamInitError, TLSStreamProtocolError].} =
  let ctx = newContext(true, certificate, privateKey, minVersion, maxVersion,
    flags, alpnProtocols, cache)
  wrap(ctx, rsource, wsource, bufferSize, true, "")
