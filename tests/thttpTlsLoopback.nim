const testChronos = defined(features.sigils.httpChronos) and
  (defined(chronosOpenSSL) or defined(features.sigils.httpChronosOpenSSL))

# The loopback server uses std/asyncnet, hence -d:ssl for either client.
when defined(ssl) and (defined(features.sigils.httpAsync) or testChronos):
  import std/[
    asyncdispatch, asyncnet, monotimes, net, os, osproc, strutils, tables,
    tempfiles, times, unittest,
  ]
  import sigils
  when testChronos:
    import sigils/threadChronos
    import sigils/http/chronosDownloads
  else:
    import sigils/threadAsyncs
    import sigils/http/asyncDownloads

  const OkResponse = "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n" &
    "Connection: close\r\n\r\nhello"

  type
    Observer = ref object of Agent
      finished: bool
      status: int
      body, error: string

    LoopbackServer = ref object
      listener, client: AsyncSocket
      context: SslContext
      response: Future[bool]

  proc submit(self: Observer, id: uint64, url: string) {.signal.}
  proc headers(self: Observer, id: uint64, status: int,
      headers: Table[string, string]) {.slot.} =
    self.status = status
  proc chunk(self: Observer, id: uint64, data: string) {.slot.} =
    self.body.add(data)
  proc finish(self: Observer, id: uint64, error: string) {.slot.} =
    self.error = error
    self.finished = true

  proc serve(server: LoopbackServer, response: string): Future[bool] {.async.} =
    server.client = await server.listener.accept()
    defer: server.client.close()
    server.context.wrapConnectedSocket(server.client, handshakeAsServer)
    try:
      if not (await server.client.recvLine()).startsWith("GET "):
        return false
    except SslError:
      # The client may abort before sending an HTTP request.
      return false
    while (await server.client.recvLine()) notin ["", "\r\n"]:
      discard
    await server.client.send(response)
    return true

  proc startServer(context: SslContext, response = OkResponse): LoopbackServer =
    result = LoopbackServer(listener: newAsyncSocket(), context: context)
    result.listener.bindAddr(Port(0), "127.0.0.1")
    result.listener.listen()
    result.response = result.serve(response)

  proc url(server: LoopbackServer, host = "localhost"): string =
    "https://" & host & ":" & $server.listener.getLocalAddr()[1] & "/"

  proc close(server: LoopbackServer) =
    server.listener.close()
    if server.client != nil:
      server.client.close()

  proc download(url: string, servers: varargs[LoopbackServer]): Observer =
    startLocalThreadDefault()
    let home = getCurrentSigilThread()
    let worker =
      when testChronos: newSigilChronosThread()
      else: newSigilAsyncThread()
    worker.start()
    defer:
      worker.stop()
      worker.join()
    var queue =
      when testChronos: newChronosDownloadQueue()
      else: newAsyncDownloadQueue()
    let proxy = queue.moveToThread(worker)
    result = Observer()
    connectThreaded(result, submit, proxy, enqueueDownload)
    connectThreaded(proxy, downloadHeaders, result, Observer.headers())
    connectThreaded(proxy, downloadData, result, Observer.chunk())
    connectThreaded(proxy, downloadFinished, result, Observer.finish())
    emit result.submit(1, url)
    let deadline = getMonoTime() + initDuration(seconds = 10)
    while getMonoTime() < deadline:
      discard home.poll(NonBlocking)
      if hasPendingOperations():
        asyncdispatch.poll(0)
      var serversFinished = true
      for server in servers:
        serversFinished = serversFinished and server.response.finished
      if result.finished and serversFinished:
        break
      sleep(1)
    require result.finished
    for server in servers:
      require server.response.finished

  proc runOpenSsl(args: openArray[string]) =
    let (output, status) = execCmdEx("openssl " & quoteShellCommand(args))
    doAssert status == 0, output

  proc makeCertificate(directory, name, san: string): SslContext =
    let cert = directory / "cas" / (name & ".pem")
    let key = directory / (name & ".key")
    runOpenSsl([
      "req", "-x509", "-newkey", "ec", "-pkeyopt",
      "ec_paramgen_curve:prime256v1",
      "-nodes", "-days", "1", "-subj", "/CN=" & name,
      "-addext", "subjectAltName=" & san, "-out", cert, "-keyout", key,
    ])
    newContext(verifyMode = CVerifyNone, certFile = cert, keyFile = key)

  proc runTests() =
    let directory = createTempDir("sigils-tls-", "")
    defer: removeDir(directory)
    let caDir = directory / "cas"
    let caFile = directory / "ca.pem"
    createDir(caDir)
    let dnsCert = makeCertificate(directory, "localhost", "DNS:localhost")
    defer: dnsCert.destroyContext()
    let ipCert = makeCertificate(directory, "wrong.invalid", "DNS:wrong.invalid,IP:127.0.0.1")
    defer: ipCert.destroyContext()
    writeFile(caFile, readFile(caDir / "localhost.pem") & readFile(caDir /
        "wrong.invalid.pem"))
    runOpenSsl(["rehash", caDir])

    # This test executable owns its environment. Each download gets a fresh
    # worker because std/httpclient caches the default context per thread.
    delEnv("SSL_CERT_DIR")
    putEnv("SSL_CERT_FILE", caFile)
    suite "HTTPS peer verification":
      test "rejects an unknown issuer":
        putEnv("SSL_CERT_FILE", caDir / "wrong.invalid.pem")
        defer: putEnv("SSL_CERT_FILE", caFile)
        let server = startServer(dnsCert)
        defer: server.close()
        let observer = download(server.url(), server)
        check "certificate verify failed" in observer.error
        check observer.status == 0
        check observer.body == ""
        check not server.response.read()

      test "streams a body across TLS records":
        let body = repeat("hello", 16384)
        let server = startServer(dnsCert,
          "HTTP/1.1 200 OK\r\nContent-Length: " &
          $body.len & "\r\nConnection: close\r\n\r\n" & body)
        defer: server.close()
        let observer = download(server.url(), server)
        check observer.error == ""
        check observer.status == 200
        check observer.body.len == body.len
        check observer.body == body
        check server.response.read()

      test "accepts a DNS match with SSL_CERT_FILE":
        let server = startServer(dnsCert)
        defer: server.close()
        let observer = download(server.url(), server)
        check observer.error == ""
        check observer.status == 200
        check observer.body == "hello"
        check server.response.read()

      test "rejects a trusted certificate for another DNS name":
        let server = startServer(ipCert)
        defer: server.close()
        let observer = download(server.url(), server)
        check "certificate verify failed" in observer.error
        check observer.status == 0
        check observer.body == ""
        check not server.response.read()

      test "rejects a DNS-only certificate for an IP URL":
        let server = startServer(dnsCert)
        defer: server.close()
        let observer = download(server.url("127.0.0.1"), server)
        check "certificate verify failed" in observer.error
        check observer.status == 0
        check observer.body == ""
        check not server.response.read()

      test "verifies the redirect target using its own hostname":
        let target = startServer(ipCert)
        defer: target.close()
        let redirect = startServer(ipCert, "HTTP/1.1 302 Found\r\nLocation: " &
          target.url() & "\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        defer: redirect.close()
        let observer = download(redirect.url("127.0.0.1"), redirect, target)
        check "certificate verify failed" in observer.error
        check observer.status == 0
        check observer.body == ""
        check redirect.response.read()
        check not target.response.read()

      test "accepts an IP match with SSL_CERT_DIR":
        delEnv("SSL_CERT_FILE")
        putEnv("SSL_CERT_DIR", caDir)
        let server = startServer(ipCert)
        defer: server.close()
        let observer = download(server.url("127.0.0.1"), server)
        check observer.error == ""
        check observer.status == 200
        check observer.body == "hello"
        check server.response.read()

  runTests()
