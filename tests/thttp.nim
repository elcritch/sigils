when defined(features.sigils.httpAsync) or defined(features.sigils.httpChronos):
  import std/[nativesockets, net, os, tables, unittest]
  import sigils
  import sigils/http

  type Observer = ref object of Agent
    finished: bool
    status: int
    contentType, body, error: string

  proc submit(self: Observer, id: uint64, url: string) {.signal.}
  proc headers(self: Observer, id: uint64, status: int,
      headers: Table[string, string]) {.slot.} =
    self.status = status
    self.contentType = headers.getOrDefault("content-type")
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
