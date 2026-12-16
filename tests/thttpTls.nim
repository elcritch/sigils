## Opt-in HTTPS checks against public hosts. Run with -d:sigilsNetworkTests,
## an HTTP backend feature, and -d:ssl for the async backend. On macOS the
## async backend needs OpenSSL 3 (for example via DYLD_LIBRARY_PATH); the
## system LibreSSL fails the handshake with many current hosts.

when defined(sigilsNetworkTests) and
    (defined(features.sigils.httpAsync) or defined(
        features.sigils.httpChronos)):
  import std/[os, strutils, tables, unittest]
  import sigils
  import sigils/http

  when HttpBackend == "async" and not defined(ssl):
    {.error: "the async HTTP backend needs -d:ssl for HTTPS tests".}

  const
    trustedUrl {.strdefine: "sigilsTlsUrl".} = "https://example.com/"
    untrustedUrl {.strdefine: "sigilsUntrustedTlsUrl".} =
      "https://self-signed.badssl.com/"

  type Observer = ref object of Agent
    finished: bool
    status: int
    bytes: int
    error: string

  proc submit(self: Observer, id: uint64, url: string) {.signal.}
  proc headers(self: Observer, id: uint64, status: int,
      headers: Table[string, string]) {.slot.} =
    self.status = status
  proc chunk(self: Observer, id: uint64, data: string) {.slot.} =
    self.bytes += data.len
  proc recordFinished(self: Observer, id: uint64, error: string) {.slot.} =
    self.error = error
    self.finished = true

  proc download(url: string): Observer =
    startLocalThreadDefault()
    let home = getCurrentSigilThread()
    let worker = newDownloadThread()
    worker.start()
    result = Observer()
    block:
      var queue: DownloadQueue = newDownloadQueue()
      let proxy = queue.moveToThread(worker)
      connectThreaded(result, submit, proxy, enqueueDownload)
      connectThreaded(proxy, downloadHeaders, result, Observer.headers())
      connectThreaded(proxy, downloadData, result, Observer.chunk())
      connectThreaded(proxy, downloadFinished, result,
          Observer.recordFinished())
      emit result.submit(1, url)
      for i in 0..<3000:
        discard home.poll(NonBlocking)
        if result.finished: break
        sleep(5)
    worker.stop()
    worker.join()

  suite "HTTPS downloads (" & HttpBackend & " backend)":
    test "downloads from a trusted host":
      let observer = download(trustedUrl)
      check observer.finished
      check observer.error == ""
      check observer.status == 200
      check observer.bytes > 0

    test "rejects an untrusted certificate":
      let observer = download(untrustedUrl)
      check observer.finished
      check observer.bytes == 0
      # Require a certificate failure, not an unrelated handshake error.
      when HttpBackend == "chronos" and not (defined(chronosOpenSSL) or
          defined(features.sigils.httpChronosOpenSSL)):
        check "X509NotTrusted" in observer.error
      else:
        check "certificate verify failed" in observer.error
