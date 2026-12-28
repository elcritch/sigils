import ../private/typeidentity
## Queued HTTP downloads on an ``AsyncSigilThread`` using std/httpclient.
## Construct the actor, move it to its async dispatcher thread, and use it
## there. Enable ``-d:ssl`` for HTTPS through OpenSSL.

import std/[asyncdispatch, asyncstreams, deques, tables]
import ../[actors, core]
import common
import stdlibClient

export
  MaxDownloadRedirects, DownloadCancelled, DownloadQueueClosed,
      DownloadQueueFull,
  InvalidDownloadRequest, DownloadBodyTooLarge, DownloadMethod, DownloadOptions

binnyNamedTypesDeclaredIn(sigilsTypeSourceRoot & "http/asyncDownloads.nim", ["AsyncDownloadQueue"]):
  type
    AsyncDownloadTask = ref object
      id: uint64
      client: AsyncHttpClient
      cancelled, finished, watching: bool

    AsyncDownloadQueue* = ref object of AgentActor
      pending: Deque[DownloadRequest]
      active: Table[uint64, AsyncDownloadTask]
      maxActive, maxPending, maxBody: int
      closed, pumping: bool

proc downloadResponseUrl*(queue: AsyncDownloadQueue, id: uint64,
    url: string) {.signal.}
  ## The final response URL, emitted immediately before downloadHeaders.

proc downloadHeaders*(
  queue: AsyncDownloadQueue, id: uint64, status: int,
  headers: Table[string, string],
) {.signal.}
  ## Response status and lowercase headers for the final response. Repeated
  ## headers are joined with ", ", and repeated ``set-cookie`` with "\n".
proc downloadData*(queue: AsyncDownloadQueue, id: uint64,
    data: string) {.signal.}
  ## A chunk of the final response body.
proc downloadFinished*(queue: AsyncDownloadQueue, id: uint64,
    error: string) {.signal.}
  ## Emitted once per request; ``error`` is empty on success.

proc newAsyncDownloadQueue*(
    maxActive = 4, maxPending = 128, maxBody = 64 * 1024 * 1024
): AsyncDownloadQueue =
  ## Create an actor; move it to an AsyncSigilThread before submitting work.
  if maxActive <= 0 or maxPending <= 0 or maxBody <= 0:
    raise newException(ValueError, "invalid download queue configuration")
  AsyncDownloadQueue(
    maxActive: maxActive,
    maxPending: maxPending,
    maxBody: maxBody,
    pending: initDeque[DownloadRequest](),
    active: initTable[uint64, AsyncDownloadTask](),
  )

proc pump(queue: AsyncDownloadQueue)

proc stdlibMethod(httpMethod: DownloadMethod): HttpMethod =
  case httpMethod
  of dmGet: HttpGet
  of dmHead: HttpHead
  of dmPost: HttpPost
  of dmPut: HttpPut
  of dmPatch: HttpPatch
  of dmDelete: HttpDelete

proc perform(
    queue: AsyncDownloadQueue, item: DownloadRequest, task: AsyncDownloadTask
) {.async.} =
  var failure = ""
  try:
    var currentUrl = item.url
    var options = item.options
    var redirects = 0
    while not task.cancelled:
      let response = await task.client.request(
        currentUrl, options.httpMethod.stdlibMethod(), options.body,
        newHttpHeaders(options.headers),
      )
      let status = response.code.int
      let follow = status.isRedirectStatus() and
        not options.reportRedirects and redirects < MaxDownloadRedirects
      var nextUrl = ""
      if follow:
        nextUrl = redirectUrl(currentUrl, response.headers.getOrDefault("Location"))
      elif not task.cancelled:
        var headers = initTable[string, string]()
        for name, value in response.headers.pairs:
          headers.addHeader(name, value)
        emit queue.downloadResponseUrl(item.id, currentUrl)
        emit queue.downloadHeaders(item.id, status, headers)
      var total = 0
      while not task.cancelled:
        let (hasData, data) = await response.bodyStream.read()
        if not hasData:
          break
        if data.len > queue.maxBody - total:
          raise newException(IOError, DownloadBodyTooLarge)
        total += data.len
        if not follow:
          emit queue.downloadData(item.id, data)
      if task.cancelled or not follow:
        break
      task.client.close()
      task.client = newAsyncHttpClient(maxRedirects = 0)
      options = options.redirected(status, currentUrl, nextUrl)
      currentUrl = move nextUrl
      inc redirects
  except CatchableError as error:
    failure = error.msg
  finally:
    task.finished = true
    task.client.close()
    queue.active.del(item.id)
    emit queue.downloadFinished(
      item.id, if task.cancelled: DownloadCancelled else: failure
    )
    queue.pump()

proc pump(queue: AsyncDownloadQueue) =
  if queue.pumping:
    return
  queue.pumping = true
  try:
    while not queue.closed and queue.pending.len > 0 and
        queue.active.len < queue.maxActive:
      let item = queue.pending.popFirst()
      try:
        let task =
          AsyncDownloadTask(id: item.id, client: newAsyncHttpClient(
              maxRedirects = 0))
        queue.active[item.id] = task
        asyncCheck queue.perform(item, task)
      except CatchableError as error:
        queue.active.del(item.id)
        emit queue.downloadFinished(item.id, error.msg)
  finally:
    queue.pumping = false

proc enqueueRequest*(queue: AsyncDownloadQueue, id: uint64, url: string,
    options: DownloadOptions) {.slot.} =
  ## Submit a request with a unique nonzero ID, sent as ``options`` says.
  ## Rejections, such as a header with a line break, are reported by
  ## downloadFinished.
  let error = queue.pending.rejection(
    id in queue.active, queue.closed, queue.maxPending, id, url, options
  )
  if error.len > 0:
    emit queue.downloadFinished(id, error)
    return
  queue.pending.addLast(DownloadRequest(id: id, url: url, options: options))
  queue.pump()

proc enqueueDownload*(queue: AsyncDownloadQueue, id: uint64,
    url: string) {.slot.} =
  ## Submit a GET with a unique nonzero ID. Rejections are reported by
  ## downloadFinished.
  queue.enqueueRequest(id, url, DownloadOptions())

proc watchCancellation(task: AsyncDownloadTask) {.async.} =
  # std/httpclient cannot close its socket until async dial has completed.
  while not task.finished:
    task.client.close()
    if not task.finished:
      await sleepAsync(10)

proc cancelTask(task: AsyncDownloadTask) =
  task.cancelled = true
  task.client.close()
  if not task.finished and not task.watching:
    task.watching = true
    asyncCheck watchCancellation(task)

proc cancelDownload*(queue: AsyncDownloadQueue, id: uint64) {.slot.} =
  ## Cancel a pending or active download. Blocking DNS cannot be interrupted.
  if id in queue.active:
    queue.active[id].cancelTask()
  elif queue.pending.takePending(id):
    emit queue.downloadFinished(id, DownloadCancelled)

proc closeDownloads*(queue: AsyncDownloadQueue) {.slot.} =
  ## Reject new work and cancel existing requests; retain the actor until done.
  if queue.closed:
    return
  queue.closed = true
  while queue.pending.len > 0:
    emit queue.downloadFinished(queue.pending.popFirst().id, DownloadCancelled)
  var tasks: seq[AsyncDownloadTask]
  for task in queue.active.values:
    tasks.add(task)
  for task in tasks:
    task.cancelTask()
