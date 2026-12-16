## Exercises the patched TLS stream itself without std/net's -d:ssl.
when defined(chronosOpenSSL) or defined(features.sigils.httpChronosOpenSSL):
  import std/[os, osproc, strutils, tempfiles, unittest]
  import chronos
  import chronos/apps/http/[httpclient, shttpserver]

  static:
    doAssert httpclient.sigilsChronosOpenSSL
    doAssert shttpserver.sigilsChronosOpenSSL

  proc closePair(tls: TLSAsyncStream) {.async: (raises: []).} =
    await tls.writer.closeWait()
    await tls.reader.closeWait()
    await tls.writer.wsource.closeWait()
    await tls.reader.rsource.closeWait()

  proc exercise(key: TLSPrivateKey, cert: TLSCertificate,
      roots: TrustAnchorStore, cache: TLSSessionCache) {.async.} =
    let listener = createStreamServer(initTAddress("127.0.0.1:0"))
    defer: await listener.closeWait()
    let connecting = connect(listener.localAddress)
    let peer = await listener.accept()
    defer: await peer.closeWait()
    let local = await connecting
    defer: await local.closeWait()
    let server = newTLSServerAsyncStream(newAsyncStreamReader(peer),
      newAsyncStreamWriter(peer), key, cert, cache = cache,
      alpnProtocols = ["http/1.1", "h2"])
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
    await server.writer.finish()
    var last: byte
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
      test "bidirectional records, ALPN and shutdown with a reused context":
        for i in 0..1:
          waitFor exercise(key, cert, roots, cache).wait(10.seconds)
      test "cancels a handshake waiting for the peer":
        waitFor cancelHandshake(roots).wait(10.seconds)

  runTests()
