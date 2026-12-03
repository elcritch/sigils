## Queued streaming HTTP downloads on a ``SigilChronosThread``.
## HTTPS uses Chronos' BearSSL TLS stream.

import std/[deques, tables, uri]
import chronos
import chronos/apps/http/httpclient
import ../[actors, core]
import common

export
  MaxDownloadRedirects, DownloadCancelled, DownloadQueueClosed,
      DownloadQueueFull,
  InvalidDownloadRequest, DownloadBodyTooLarge

type
  ChronosDownloadTask = ref object
    future: Future[void].Raising([])
    cancelled: bool

  ChronosDownloadQueue* = ref object of AgentActor
    pending: Deque[DownloadRequest]
    active: Table[uint64, ChronosDownloadTask]
    maxActive, maxPending, maxBody: int
    closed, pumping: bool

proc downloadHeaders*(
  queue: ChronosDownloadQueue, id: uint64, status: int,
  headers: Table[string, string],
) {.signal.}
  ## Response status and lowercase headers for the final response.
proc downloadData*(queue: ChronosDownloadQueue, id: uint64,
    data: string) {.signal.}
  ## A chunk of the final response body.
proc downloadFinished*(queue: ChronosDownloadQueue, id: uint64,
    error: string) {.signal.}
  ## Emitted once per request; ``error`` is empty on success.

proc newChronosDownloadQueue*(
    maxActive = 4, maxPending = 128, maxBody = 64 * 1024 * 1024
): ChronosDownloadQueue =
  ## Create an actor; move it to a SigilChronosThread before submitting work.
  if maxActive <= 0 or maxPending <= 0 or maxBody <= 0:
    raise newException(ValueError, "invalid download queue configuration")
  ChronosDownloadQueue(
    maxActive: maxActive,
    maxPending: maxPending,
    maxBody: maxBody,
    pending: initDeque[DownloadRequest](),
    active: initTable[uint64, ChronosDownloadTask](),
  )

proc pump(queue: ChronosDownloadQueue) {.gcsafe.}

proc perform(
    queue: ChronosDownloadQueue, item: DownloadRequest,
        task: ChronosDownloadTask
) {.async: (raises: []).} =
  var
    failure = ""
    session: HttpSessionRef
    request: HttpClientRequestRef
    response: HttpClientResponseRef
    reader: HttpBodyReader
  try:
    session = HttpSessionRef.new(
      flags = {HttpClientFlag.NewConnectionAlways},
      maxRedirections = MaxDownloadRedirects,
    )
    request = HttpClientRequestRef.new(session, item.url).valueOr:
      raise newException(ValueError, error)
    var currentUrl = item.url
    var redirects = 0
    while not task.cancelled:
      response = await request.send()
      let status = response.status
      let follow = status.isRedirectStatus() and redirects < MaxDownloadRedirects
      var nextUrl = ""
      if follow:
        nextUrl = redirectUrl(currentUrl, response.headers.getString("location"))
      elif not task.cancelled:
        var headers = initTable[string, string]()
        for name, value in response.headers.stringItems():
          headers.addHeader(name, value)
        {.cast(raises: [CatchableError]).}:
          emit queue.downloadHeaders(item.id, status, headers)
      reader = response.getBodyReader()
      var total = 0
      while not task.cancelled:
        var data = newString(16 * 1024)
        let count = await reader.readOnce(addr data[0], data.len)
        if count == 0:
          break
        if count > queue.maxBody - total:
          raise newException(IOError, DownloadBodyTooLarge)
        total += count
        if not follow:
          data.setLen(count)
          {.cast(raises: [CatchableError]).}:
            emit queue.downloadData(item.id, data)
      if task.cancelled:
        break
      await reader.closeWait()
      reader = nil
      await response.finish()
      await response.closeWait()
      response = nil
      if not follow:
        break
      let next = request.redirect(parseUri(nextUrl)).valueOr:
        raise newException(ValueError, error)
      await request.closeWait()
      request = next
      currentUrl = move nextUrl
      inc redirects
  except CancelledError:
    task.cancelled = true
  except CatchableError as error:
    failure = error.msg
  finally:
    if not reader.isNil:
      await noCancel(reader.closeWait())
    if not response.isNil:
      await noCancel(response.closeWait())
    if not request.isNil:
      await noCancel(request.closeWait())
    if not session.isNil:
      await noCancel(session.closeWait())
    queue.active.del(item.id)
    {.cast(raises: []).}:
      emit queue.downloadFinished(
        item.id, if task.cancelled: DownloadCancelled else: failure
      )
      queue.pump()

proc pump(queue: ChronosDownloadQueue) {.gcsafe.} =
  if queue.pumping:
    return
  queue.pumping = true
  try:
    while not queue.closed and queue.pending.len > 0 and
        queue.active.len < queue.maxActive:
      let item = queue.pending.popFirst()
      let task = ChronosDownloadTask()
      queue.active[item.id] = task
      task.future = queue.perform(item, task)
  finally:
    queue.pumping = false

proc enqueueDownload*(queue: ChronosDownloadQueue, id: uint64,
    url: string) {.slot.} =
  ## Submit a unique nonzero ID. Rejections are reported by downloadFinished.
  let error = queue.pending.rejection(
    id in queue.active, queue.closed, queue.maxPending, id, url
  )
  if error.len > 0:
    emit queue.downloadFinished(id, error)
    return
  queue.pending.addLast(DownloadRequest(id: id, url: url))
  queue.pump()

proc cancelTask(task: ChronosDownloadTask) =
  task.cancelled = true
  if not task.future.isNil:
    task.future.cancelSoon()

proc cancelDownload*(queue: ChronosDownloadQueue, id: uint64) {.slot.} =
  ## Cancel a pending or active download. Blocking DNS cannot be interrupted.
  if id in queue.active:
    queue.active[id].cancelTask()
  elif queue.pending.takePending(id):
    emit queue.downloadFinished(id, DownloadCancelled)

proc closeDownloads*(queue: ChronosDownloadQueue) {.slot.} =
  ## Reject new work and cancel existing requests; retain the actor until done.
  if queue.closed:
    return
  queue.closed = true
  while queue.pending.len > 0:
    emit queue.downloadFinished(queue.pending.popFirst().id, DownloadCancelled)
  var tasks: seq[ChronosDownloadTask]
  for task in queue.active.values:
    tasks.add(task)
  for task in tasks:
    task.cancelTask()
