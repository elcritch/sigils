when defined(features.sigils.httpAsync) or defined(features.sigils.httpChronos):
  import std/[monotimes, nativesockets, net, os, strutils, tables, times, unittest]
  import sigils
  import sigils/http

  const
    FixtureTimeout = initDuration(seconds = 5)
    SmallResponse = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n" &
      "Connection: close\r\n\r\nok"

  type
    Observer = ref object of Agent
      finished: bool
      status: int
      contentType, body, error: string
      responseHeaders: Table[string, string]

    ResponseStep = object
      fd: SocketHandle
      response: string

    ServerArgs = object
      steps: seq[ResponseStep]
      requests: ptr system.Channel[string]
      deadline: MonoTime

  proc submit(self: Observer, id: uint64, url: string) {.signal.}
  proc submitRequest(self: Observer, id: uint64, url: string,
      options: DownloadOptions) {.signal.}
  proc closeQueue(self: Observer) {.signal.}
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

  proc newLoopbackListener(): Socket =
    result = newSocket(buffered = false)
    result.bindAddr(Port(0), "127.0.0.1")
    result.listen()
    result.getFd().setBlocking(false)

  proc loopbackUrl(listener: Socket, path: string): string =
    "http://127.0.0.1:" & $listener.getLocalAddr()[1].uint16 & path

  proc reply(listener: Socket, response: string): ResponseStep =
    ResponseStep(fd: listener.getFd(), response: response)

  proc readRequest(client: Socket, deadline: MonoTime): string =
    ## Read the headers and Content-Length body within the fixture deadline.
    var byte: char
    while result.len < 4096:
      let remaining = (deadline - getMonoTime()).inMilliseconds.int
      if remaining <= 0 or client.recv(addr byte, 1, remaining) != 1:
        return ""
      result.add(byte)
      if result.endsWith("\r\n\r\n"):
        break
    if not result.endsWith("\r\n\r\n"):
      return ""
    for line in result.splitLines():
      if line.toLowerAscii().startsWith("content-length:"):
        let length = line.split(':', 1)[1].strip().parseInt()
        let remaining = (deadline - getMonoTime()).inMilliseconds.int
        if length < 0 or length > 4096 or remaining <= 0:
          return ""
        let body = client.recv(length, timeout = remaining)
        if body.len != length:
          return ""
        result.add(body)
        break

  proc serve(args: ServerArgs) {.thread.} =
    for step in args.steps:
      var accepted = osInvalidSocket
      while getMonoTime() < args.deadline:
        accepted = nativesockets.accept(step.fd)[0]
        if accepted != osInvalidSocket:
          break
        sleep(1)
      if accepted == osInvalidSocket:
        return
      let client = newSocket(accepted, buffered = false)
      try:
        let request = client.readRequest(args.deadline)
        if request.len == 0:
          return
        args.requests[].send(request)
        client.send(step.response)
      except CatchableError:
        return
      finally:
        client.close()

  proc runRequest(
    observer: Observer, url: string, steps: openArray[ResponseStep],
    options = DownloadOptions(), useEnqueueDownload = false,
  ): seq[string] =
    startLocalThreadDefault()
    let home = getCurrentSigilThread()
    let deadline = getMonoTime() + FixtureTimeout
    var requests: system.Channel[string]
    requests.open()
    defer: requests.close()
    var server: Thread[ServerArgs]
    createThread(server, serve, ServerArgs(
      steps: @steps, requests: addr requests, deadline: deadline))
    let worker = newDownloadThread()
    worker.start()
    block:
      var queue: DownloadQueue = newDownloadQueue()
      var proxy = queue.moveToThread(worker)
      connectThreaded(observer, submit, proxy, enqueueDownload)
      connectThreaded(observer, submitRequest, proxy, enqueueRequest)
      connectThreaded(observer, closeQueue, proxy, closeDownloads)
      connectThreaded(proxy, downloadHeaders, observer, Observer.headers())
      connectThreaded(proxy, downloadData, observer, Observer.chunk())
      connectThreaded(proxy, downloadFinished, observer,
          Observer.recordFinished())
      if useEnqueueDownload:
        emit observer.submit(1, url)
      else:
        emit observer.submitRequest(1, url, options)
      while not observer.finished and getMonoTime() < deadline:
        discard home.poll(NonBlocking)
        if not observer.finished:
          sleep(1)
      emit observer.closeQueue()
      proxy = nil
    worker.stop(drain = true)
    worker.join()
    server.joinThread()
    for _ in steps:
      let received = requests.tryRecv()
      if not received.dataAvailable:
        break
      result.add(received.msg)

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
      let listener = newLoopbackListener()
      defer: listener.close()
      let observer = Observer()
      discard observer.runRequest(listener.loopbackUrl("/"),
        [listener.reply("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n" &
          "Content-Length: 5\r\nConnection: close\r\n\r\nhello")],
        useEnqueueDownload = true)
      require observer.finished
      check observer.error == ""
      check observer.status == 200
      check observer.contentType == "text/plain"
      check observer.body == "hello"

    test "posts a form with headers and reports a redirect":
      let listener = newLoopbackListener()
      defer: listener.close()
      let observer = Observer()
      let requests = observer.runRequest(listener.loopbackUrl("/login"),
        [listener.reply("HTTP/1.1 302 Found\r\nLocation: /done\r\n" &
          "Set-Cookie: user=a; Expires=Wed, 09 Dec 2026 10:00:00 GMT\r\n" &
          "Set-Cookie: theme=dark\r\n" &
          "Content-Length: 0\r\nConnection: close\r\n\r\n")],
        DownloadOptions(
          httpMethod: dmPost, body: "acct=a&pw=b", reportRedirects: true,
          headers: @[("Cookie", "session=1"),
            ("Content-Type", "application/x-www-form-urlencoded")],
        ),
      )
      require observer.finished
      check observer.error == ""
      require requests.len == 1
      let request = requests[0]
      check request.startsWith("POST /login HTTP/1.1\r\n")
      check "\r\ncookie: session=1\r\n" in request.toLowerAscii()
      check request.endsWith("\r\n\r\nacct=a&pw=b")
      check observer.status == 302
      check observer.responseHeaders.getOrDefault("location") == "/done"
      check observer.responseHeaders.getOrDefault("set-cookie") ==
        "user=a; Expires=Wed, 09 Dec 2026 10:00:00 GMT\ntheme=dark"

    test "follows a 303 after a POST with a GET that keeps its cookie":
      let listener = newLoopbackListener()
      defer: listener.close()
      let observer = Observer()
      let requests = observer.runRequest(listener.loopbackUrl("/vote"), [
          listener.reply("HTTP/1.1 303 See Other\r\nLocation: /next\r\n" &
            "Content-Length: 0\r\nConnection: close\r\n\r\n"),
          listener.reply(SmallResponse)],
        DownloadOptions(httpMethod: dmPost, body: "id=1",
          headers: @[("Cookie", "session=1")]),
      )
      require observer.finished
      check observer.error == ""
      require requests.len == 2
      check requests[0].startsWith("POST /vote HTTP/1.1\r\n")
      let followed = requests[1]
      check followed.startsWith("GET /next HTTP/1.1\r\n")
      check "\r\ncookie: session=1\r\n" in followed.toLowerAscii()
      check followed.endsWith("\r\n\r\n")
      check observer.status == 200
      check observer.body == "ok"

    test "regenerates Host and removes credentials on cross-origin redirects":
      let source = newLoopbackListener()
      defer: source.close()
      let target = newLoopbackListener()
      defer: target.close()
      let observer = Observer()
      let requests = observer.runRequest(source.loopbackUrl("/start"), [
          source.reply("HTTP/1.1 302 Found\r\nLocation: " & target.loopbackUrl(
              "/next") &
            "\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"),
          target.reply(SmallResponse)],
        DownloadOptions(headers: @[("hOsT", "source.example"),
          ("Authorization", "Bearer fixture"), ("Cookie", "session=1"),
          ("Proxy-Authorization", "Bearer fixture"), ("Accept", "text/plain")]),
      )
      require observer.finished
      check observer.error == ""
      check observer.status == 200
      require requests.len == 2
      let initial = requests[0].toLowerAscii()
      check "\r\nhost: source.example\r\n" in initial
      check "\r\nauthorization: bearer fixture\r\n" in initial
      check "\r\ncookie: session=1\r\n" in initial
      check "\r\nproxy-authorization: bearer fixture\r\n" in initial
      let followed = requests[1].toLowerAscii()
      let targetPort = $target.getLocalAddr()[1].uint16
      check followed.startsWith("get /next http/1.1\r\n")
      check "\r\nhost: 127.0.0.1\r\n" in followed or
        "\r\nhost: 127.0.0.1:" & targetPort & "\r\n" in followed
      check "source.example" notin followed
      check "\r\nauthorization:" notin followed
      check "\r\ncookie:" notin followed
      check "\r\nproxy-authorization:" notin followed
      check "\r\naccept: text/plain\r\n" in followed

    test "rejects caller-supplied request framing headers regardless of case":
      startLocalThreadDefault()
      for header in [("cOnTeNt-LeNgTh", "0"), ("tRaNsFeR-eNcOdInG", "identity")]:
        let observer = Observer()
        let queue = newDownloadQueue()
        connect(queue, downloadFinished, observer, recordFinished)
        queue.enqueueRequest(1, "http://127.0.0.1:1/", DownloadOptions(
          httpMethod: dmPost, headers: @[header]))
        check observer.finished
        check observer.error == InvalidDownloadRequest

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
