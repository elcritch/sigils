# HTTP downloads

`sigils/http` runs a bounded download queue on a worker and sends response
headers, body chunks, and completion events back to the application.

## Choose a backend

Add one of these features to the Sigils requirement in your application's
`.nimble` file and run `atlas install`.

| Feature | Worker | HTTPS |
| --- | --- | --- |
| `httpAsync` | `AsyncSigilThread` with `std/asyncdispatch` and `std/httpclient` | OpenSSL with `-d:ssl` |
| `httpChronos` | `SigilChronosThread` | BearSSL by default |
| `httpChronosOpenSSL` | `SigilChronosThread` | [Experimental OpenSSL patch](chronos-openssl.md) |

Both backends share one API. If you enable both, Sigils uses Chronos unless
you pass `-d:sigilsHttpBackend=async`. The `HttpBackend` constant reports the
choice.

## Stream a response

Save this example as `download.nim` and pass a URL on the command line.
It counts bytes as they arrive, so the application can process a large file
without keeping the whole response in memory.

```nim
import std/[os, tables]
import sigils
import sigils/http

type App = ref object of Agent
  bytes: int
  finished: bool

proc startDownload(self: App, id: uint64, url: string) {.signal.}
proc closeQueue(self: App) {.signal.}

proc onHeaders(self: App, id: uint64, status: int, headers: Table[string, string]) {.slot.} =
  echo status, " ", headers.getOrDefault("content-type")

proc onChunk(self: App, id: uint64, data: string) {.slot.} =
  self.bytes += data.len

proc onFinished(self: App, id: uint64, error: string) {.slot.} =
  self.finished = true
  if error.len > 0:
    echo error
  else:
    echo self.bytes, " bytes"

if paramCount() != 1:
  quit("Usage: download URL")

startLocalThreadDefault()
let home = getCurrentSigilThread()
let worker = newDownloadThread()
worker.start()
try:
  block:
    let app = App()
    var queue: DownloadQueue = newDownloadQueue(maxActive = 4, maxBody = 8 * 1024 * 1024)
    let downloads = queue.moveToThread(worker)
    connectThreaded(app, startDownload, downloads, enqueueDownload)
    connectThreaded(app, closeQueue, downloads, closeDownloads)
    connectThreaded(downloads, downloadHeaders, app, App.onHeaders())
    connectThreaded(downloads, downloadData, app, App.onChunk())
    connectThreaded(downloads, downloadFinished, app, App.onFinished())

    emit app.startDownload(1, paramStr(1))
    while not app.finished:
      discard home.poll()
    emit app.closeQueue()
finally:
  worker.stop(drain = true)
  worker.join()
```

With `httpChronos`, run `nim c -r download.nim https://example.com/`.
With `httpAsync`, add `-d:ssl` before the filename for HTTPS.

## Requests and responses

Give each outstanding request a unique, nonzero `uint64` ID. Use
`enqueueDownload` for a GET or `enqueueRequest` with `DownloadOptions` to
choose a method, headers, body, or redirect policy.

- `downloadResponseUrl` reports the final URL just before `downloadHeaders`.
- `downloadHeaders` reports the HTTP status and lowercase header names.
- `downloadData` carries a chunk of the final response body.
- `downloadFinished` fires once per request. An empty error means the transfer
  completed. Check the HTTP status separately. Invalid or duplicate requests,
  a full or closed queue, and cancellation also produce a completion event.

Use `cancelDownload` for one request or `closeDownloads` to close the queue
and cancel outstanding requests. Keep the proxy alive and process replies
until you receive the completion events you need. See the
[threading guide](threading.md#lifetime-and-shutdown) for shutdown order.

## Limits and TLS setup

- Both backends follow up to five redirects by default. The body limit applies
  to every response, including redirects. Set `reportRedirects` to handle a
  redirect yourself.
- Each request uses its own connection. DNS lookups block the worker and
  cannot be interrupted. With `httpAsync`, cancellation during a connection
  attempt takes effect when the attempt finishes.
- On macOS, if `httpAsync` loads the system LibreSSL and the handshake fails,
  point the process at OpenSSL 3, for example with
  `DYLD_LIBRARY_PATH="$(brew --prefix openssl@3)/lib"`.
- For `httpChronosOpenSSL`, include
  `"sigils/http/experimental/chronosOpenSsl.nims"` in the application's
  `config.nims`. The patch affects every use of Chronos TLS in the executable.
  See [OpenSSL setup and limitations](chronos-openssl.md).
