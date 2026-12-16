## Exercises the patched TLS stream itself without std/net's -d:ssl.
when defined(chronosOpenSSL) or defined(features.sigils.httpChronosOpenSSL):
  import std/[importutils, os, osproc, strutils, tempfiles, unittest]
  import chronos
  import chronos/apps/http/[httpclient, shttpserver]
  import sigils/http/experimental/openssl/bindings

  static:
    doAssert httpclient.sigilsChronosOpenSSL
    doAssert shttpserver.sigilsChronosOpenSSL

  proc closePair(tls: TLSAsyncStream) {.async: (raises: []).} =
    await tls.writer.closeWait()
    await tls.reader.closeWait()
    await tls.writer.wsource.closeWait()
    await tls.reader.rsource.closeWait()

  # Inspect the negotiated protocol and ticket without exporting native handles.
  proc sslHandle(stream: TLSAsyncStream): Ssl =
    privateAccess(TLSStreamReader)
    privateAccess(typeof(stream.reader.link))
    let state = stream.reader.link.session
    privateAccess(typeof(state))
    privateAccess(typeof(state.native))
    state.native.handle

  proc exercise(key: TLSPrivateKey, cert: TLSCertificate,
      roots: TrustAnchorStore, cache: TLSSessionCache = nil,
      capServerAtTls12 = false) {.async.} =
    let listener = createStreamServer(initTAddress("127.0.0.1:0"))
    defer: await listener.closeWait()
    let connecting = connect(listener.localAddress)
    let peer = await listener.accept()
    defer: await peer.closeWait()
    let local = await connecting
    defer: await local.closeWait()
    let
      input = newAsyncStreamReader(peer)
      output = newAsyncStreamWriter(peer)
      protocols = ["http/1.1", "h2"]
      server =
        if capServerAtTls12:
          newTLSServerAsyncStream(input, output, key, cert, cache = cache,
            maxVersion = TLSVersion.TLS12, alpnProtocols = protocols)
        else:
          newTLSServerAsyncStream(input, output, key, cert, cache = cache,
            alpnProtocols = protocols)
    defer: await server.closePair()
    let client = newTLSClientAsyncStream(newAsyncStreamReader(local),
      newAsyncStreamWriter(local), "localhost", trustAnchors = roots,
      alpnProtocols = ["h2", "http/1.1"])
    defer: await client.closePair()
    let data = repeat("payload", 10000)
    # First I/O drives the handshake in both directions. The read and
    # write on the client deliberately overlap.
    let sending = client.writer.write(data)
    let reading = client.reader.readLine()
    let finishing = client.writer.finish()
    # The server hasn't started its handshake. finish must wait for the write.
    doAssert not finishing.finished
    await server.handshake()
    doAssert server.getSelectedAlpnProtocol() == "http/1.1"
    await server.writer.write("ready\r\n")
    var received = newString(data.len)
    await server.reader.readExactly(addr received[0], received.len)
    await sending
    doAssert received == data
    doAssert (await reading) == "ready"
    doAssert client.handshaked
    doAssert client.getSelectedAlpnProtocol() == "http/1.1"
    let expected = if capServerAtTls12: TLSVersion.TLS12 else: TLSVersion.TLS13
    doAssert SSL_version(client.sslHandle()) == cint(expected)
    doAssert SSL_version(server.sslHandle()) == cint(expected)
    # Reading application data also processes the preceding NewSessionTicket.
    let session = SSL_get_session(client.sslHandle())
    doAssert session != nil
    doAssert (SSL_SESSION_has_ticket(session) == 1) ==
      (expected == TLSVersion.TLS13 and cache != nil)
    await finishing
    var last: byte
    doAssert (await server.reader.readOnce(addr last, 1)) == 0
    await server.writer.finish()
    doAssert (await client.reader.readOnce(addr last, 1)) == 0

  proc cancelHandshake(roots: TrustAnchorStore) {.async.} =
    let listener = createStreamServer(initTAddress("127.0.0.1:0"))
    defer: await listener.closeWait()
    let connecting = connect(listener.localAddress)
    let peer = await listener.accept()
    defer: await peer.closeWait()
    let local = await connecting
    defer: await local.closeWait()
    let client = newTLSClientAsyncStream(newAsyncStreamReader(local),
      newAsyncStreamWriter(local), "localhost", trustAnchors = roots)
    defer: await client.closePair()
    let pending = client.handshake()
    var first: byte
    discard await peer.readOnce(addr first, 1)
    await cancelAndWait(pending)
    doAssert pending.cancelled()
    doAssert client.reader.stopped and client.writer.stopped

  proc failedHandshake(stream: TLSAsyncStream): Future[
      ref AsyncStreamError] {.async.} =
    try:
      await stream.handshake()
      raiseAssert "Expected TLS handshake failure"
    except AsyncStreamError as exc:
      return exc

  proc rejectAlpn(key: TLSPrivateKey, cert: TLSCertificate,
      roots: TrustAnchorStore) {.async.} =
    let listener = createStreamServer(initTAddress("127.0.0.1:0"))
    defer: await listener.closeWait()
    let connecting = connect(listener.localAddress)
    let peer = await listener.accept()
    defer: await peer.closeWait()
    let local = await connecting
    defer: await local.closeWait()
    let server = newTLSServerAsyncStream(newAsyncStreamReader(peer),
      newAsyncStreamWriter(peer), key, cert, flags = {FailOnAlpnMismatch},
      alpnProtocols = ["http/1.1"])
    defer: await server.closePair()
    let client = newTLSClientAsyncStream(newAsyncStreamReader(local),
      newAsyncStreamWriter(local), "localhost", trustAnchors = roots,
      alpnProtocols = ["h2"])
    defer: await client.closePair()
    let pending = client.failedHandshake()
    let original = await server.failedHandshake()
    # The transport stays open. Only a fatal alert can finish the peer.
    let alert = await pending
    doAssert alert of TLSStreamProtocolError
    doAssert original of TLSStreamProtocolError
    for stream in [client, server]:
      doAssert stream.reader.failed and stream.writer.failed
      doAssert stream.reader.error == stream.writer.error
    doAssert server.reader.error == original
    doAssert (await server.failedHandshake()) == original

  proc runTests() =
    let dir = createTempDir("sigils-chronos-", "")
    defer: removeDir(dir)
    let keyPath = dir / "tls.key"
    let certPath = dir / "tls.pem"
    let (output, status) = execCmdEx("openssl " & quoteShellCommand([
      "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
      "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost",
      "-out", certPath, "-keyout", keyPath]))
    doAssert status == 0, output
    let key = TLSPrivateKey.init(readFile(keyPath))
    let cert = TLSCertificate.init(readFile(certPath))
    let roots = TrustAnchorStore.new(readFile(certPath))
    let cache = TLSSessionCache.init()

    suite "Experimental Chronos OpenSSL stream":
      test "rejects malformed keys and certificates":
        expect TLSStreamProtocolError:
          discard TLSPrivateKey.init("bad key")
        expect TLSStreamProtocolError:
          discard TLSCertificate.init("bad certificate")
      test "TLS 1.3 records, ALPN and shutdown with a reused context":
        for i in 0..1:
          waitFor exercise(key, cert, roots, cache).wait(10.seconds)
      test "negotiates TLS 1.3 without a session ticket when there is no cache":
        waitFor exercise(key, cert, roots).wait(10.seconds)
      test "falls back to TLS 1.2 with a capped server":
        waitFor exercise(key, cert, roots, cache, capServerAtTls12 = true).wait(10.seconds)
      test "sends a fatal alert and preserves the handshake error":
        waitFor rejectAlpn(key, cert, roots).wait(5.seconds)
      test "cancels a handshake waiting for the peer":
        waitFor cancelHandshake(roots).wait(10.seconds)

  runTests()
