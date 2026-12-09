when defined(features.sigils.httpAsync) or defined(features.sigils.httpChronos):
  import std/[nativesockets, net, os, strutils, tables, unittest]
  import sigils
  import sigils/http

  type Observer = ref object of Agent
    finished: bool
    status: int
    contentType, body, error: string
    responseHeaders: Table[string, string]

  proc submit(self: Observer, id: uint64, url: string) {.signal.}
  proc submitRequest(self: Observer, id: uint64, url: string,
      options: DownloadOptions) {.signal.}
  proc headers(self: Observer, id: uint64, status: int,
      headers: Table[string, string]) {.slot.} =
    self.status = status
    self.contentType = headers.getOrDefault("content-type")
    self.responseHeaders = headers
  proc chunk(self: Observer, id: uint64, data: string) {.slot.} =
    self.body.add(data)
  proc recordFinished(self: Observer, id: uint64, error: string) {.slot.} =
    self.error = error
    self.finished = true

  proc serve(fd: SocketHandle) {.thread.} =
    var accepted = osInvalidSocket
    for i in 0..<1000:
      accepted = nativesockets.accept(fd)[0]
      if accepted != osInvalidSocket: break
      sleep(2)
    if accepted != osInvalidSocket:
      let client = newSocket(accepted, buffered = false)
      try:
        var data = newString(1024)
        discard client.recv(addr data[0], data.len)
        client.send("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n" &
          "Content-Length: 5\r\nConnection: close\r\n\r\nhello")
      finally:
        client.close()

  var requests: Channel[string]
  requests.open()

  proc readRequest(client: Socket): string =
    ## Read one request's head and its Content-Length body.
    var data = newString(4096)
    while true:
      let count = client.recv(addr data[0], data.len)
      if count <= 0:
        return
      result.add data[0 ..< count]
      let headEnd = result.find("\r\n\r\n")
      if headEnd >= 0:
        var length = 0
        for line in result[0 ..< headEnd].splitLines():
          if line.toLowerAscii().startsWith("content-length:"):
            length = line.split(':', 1)[1].strip().parseInt()
        if result.len >= headEnd + 4 + length:
          return

  proc serveAll(args: (SocketHandle, seq[string])) {.thread.} =
    ## Answer one connection per response, reporting each request read.
    let (fd, responses) = args
    for response in responses:
      var accepted = osInvalidSocket
      for i in 0..<1500:
        accepted = nativesockets.accept(fd)[0]
        if accepted != osInvalidSocket: break
        sleep(2)
      if accepted == osInvalidSocket:
        return
      let client = newSocket(accepted, buffered = false)
      try:
        requests.send(client.readRequest())
        client.send(response)
      finally:
        client.close()

  proc runRequest(observer: Observer, responses: seq[string],
      path: string, options: DownloadOptions) =
    ## Send one request to a local server that answers with ``responses``.
    let home = getCurrentSigilThread()
    let listener = newSocket(buffered = false)
    listener.bindAddr(Port(0), "127.0.0.1")
    listener.listen()
    listener.getFd().setBlocking(false)
    let port = listener.getLocalAddr()[1]
    var server: Thread[(SocketHandle, seq[string])]
    createThread(server, serveAll, (listener.getFd(), responses))
    let worker = newDownloadThread()
    worker.start()
    block:
      var queue: DownloadQueue = newDownloadQueue()
      let proxy = queue.moveToThread(worker)
      connectThreaded(observer, submitRequest, proxy, enqueueRequest)
      connectThreaded(proxy, downloadHeaders, observer, Observer.headers())
      connectThreaded(proxy, downloadData, observer, Observer.chunk())
      connectThreaded(proxy, downloadFinished, observer,
          Observer.recordFinished())
      emit observer.submitRequest(
        1, "http://127.0.0.1:" & $port.uint16 & path, options)
      for i in 0..<30_000:
        discard home.poll(NonBlocking)
        if observer.finished: break
        sleep(2)
    worker.stop()
    worker.join()
    server.joinThread()
    listener.close()

  suite "sigils/http (" & HttpBackend & " backend)":
    test "exports the queue API without internal helpers":
      check declared(MaxDownloadRedirects)
      check declared(InvalidDownloadRequest)
      check not declared(DownloadRequest)
      check not declared(takePending)
      check not declared(rejection)
      check not declared(addHeader)
      check not declared(redirectUrl)

    test "downloads through the selected backend":
      startLocalThreadDefault()
      let home = getCurrentSigilThread()
      let listener = newSocket(buffered = false)
      listener.bindAddr(Port(0), "127.0.0.1")
      listener.listen()
      listener.getFd().setBlocking(false)
      let port = listener.getLocalAddr()[1]
      var server: Thread[SocketHandle]
      createThread(server, serve, listener.getFd())
      let worker = newDownloadThread()
      worker.start()
      block:
        var queue: DownloadQueue = newDownloadQueue()
        let proxy = queue.moveToThread(worker)
        let observer = Observer()
        connectThreaded(observer, submit, proxy, enqueueDownload)
        connectThreaded(proxy, downloadHeaders, observer, Observer.headers())
        connectThreaded(proxy, downloadData, observer, Observer.chunk())
        connectThreaded(proxy, downloadFinished, observer,
            Observer.recordFinished())
        emit observer.submit(1, "http://127.0.0.1:" & $port.uint16 & "/")
        for i in 0..<1500:
          discard home.poll(NonBlocking)
          if observer.finished: break
          sleep(2)
        check observer.finished
        check observer.error == ""
        check observer.status == 200
        check observer.contentType == "text/plain"
        check observer.body == "hello"
      worker.stop()
      worker.join()
      server.joinThread()
      listener.close()

    test "posts a form with headers and reports a redirect":
      startLocalThreadDefault()
      let observer = Observer()
      observer.runRequest(@["HTTP/1.1 302 Found\r\nLocation: /done\r\n" &
          "Set-Cookie: user=a; Expires=Wed, 09 Dec 2026 10:00:00 GMT\r\n" &
          "Set-Cookie: theme=dark\r\n" &
          "Content-Length: 0\r\nConnection: close\r\n\r\n"],
        "/login",
        DownloadOptions(
          httpMethod: dmPost, body: "acct=a&pw=b", reportRedirects: true,
          headers: @[("Cookie", "session=1"),
            ("Content-Type", "application/x-www-form-urlencoded")],
        ),
      )
      check observer.finished
      check observer.error == ""
      let request = requests.recv()
      check request.startsWith("POST /login HTTP/1.1\r\n")
      check "\r\ncookie: session=1\r\n" in request.toLowerAscii()
      check request.endsWith("\r\n\r\nacct=a&pw=b")
      check observer.status == 302
      check observer.responseHeaders.getOrDefault("location") == "/done"
      check observer.responseHeaders.getOrDefault("set-cookie") ==
        "user=a; Expires=Wed, 09 Dec 2026 10:00:00 GMT\ntheme=dark"

    test "follows a 303 after a POST with a GET that keeps its cookie":
      startLocalThreadDefault()
      let observer = Observer()
      observer.runRequest(@[
          "HTTP/1.1 303 See Other\r\nLocation: /next\r\n" &
            "Content-Length: 0\r\nConnection: close\r\n\r\n",
          "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n" &
            "Connection: close\r\n\r\nok"],
        "/vote",
        DownloadOptions(httpMethod: dmPost, body: "id=1",
          headers: @[("Cookie", "session=1")]),
      )
      check observer.finished
      check observer.error == ""
      check requests.recv().startsWith("POST /vote HTTP/1.1\r\n")
      let followed = requests.recv()
      check followed.startsWith("GET /next HTTP/1.1\r\n")
      check "\r\ncookie: session=1\r\n" in followed.toLowerAscii()
      check followed.endsWith("\r\n\r\n")
      check observer.status == 200
      check observer.body == "ok"

    test "rejects a header that could split the request":
      startLocalThreadDefault()
      let observer = Observer()
      var queue: DownloadQueue = newDownloadQueue()
      connect(queue, downloadFinished, observer, recordFinished)
      queue.enqueueRequest(1, "http://127.0.0.1/", DownloadOptions(
        headers: @[("Cookie", "a=1\r\nHost: other")]))
      check observer.error == InvalidDownloadRequest

    when defined(features.sigils.httpAsync) and
        defined(features.sigils.httpChronos):
      test "shared signal names resolve for both backends":
        let observer = Observer()
        let asyncQueue = newAsyncDownloadQueue()
        let chronosQueue = newChronosDownloadQueue()
        connect(asyncQueue, downloadFinished, observer, recordFinished)
        connect(chronosQueue, downloadFinished, observer, recordFinished)
        asyncQueue.enqueueDownload(0, "http://127.0.0.1/")
        check observer.error == InvalidDownloadRequest
        observer.error = ""
        chronosQueue.enqueueDownload(0, "http://127.0.0.1/")
        check observer.error == InvalidDownloadRequest
