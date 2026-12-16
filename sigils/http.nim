## Queued HTTP downloads with a backend chosen at build time.
##
## Enable the ``httpAsync`` (std/asyncdispatch, OpenSSL with ``-d:ssl``) or
## ``httpChronos`` (Chronos, BearSSL by default) package feature. See the
## experimental OpenSSL patch in ``http/experimental``. Both backends share one
## API: ``newDownloadThread``, ``newDownloadQueue``, the ``enqueueDownload``,
## ``enqueueRequest``, ``cancelDownload`` and ``closeDownloads`` slots, and the
## ``downloadHeaders``, ``downloadData`` and ``downloadFinished`` signals.
##
## When both features are enabled, Chronos is selected unless
## ``-d:sigilsHttpBackend=async`` is given. The backend modules remain
## importable directly as ``sigils/http/asyncDownloads`` and
## ``sigils/http/chronosDownloads``.

const sigilsHttpBackend* {.strdefine.} = ""
  ## ``async`` or ``chronos``; empty selects from the enabled features.

when defined(features.sigils.httpChronosOpenSSL) and
    not defined(features.sigils.httpChronos):
  {.fatal: "httpChronosOpenSSL requires include \"sigils/http/experimental/chronosOpenSsl.nims\" in the application's config.nims".}
elif not defined(features.sigils.httpAsync) and
    not defined(features.sigils.httpChronos):
  {.error: "enable the sigils 'httpAsync' or 'httpChronos' package feature before importing sigils/http".}

const HttpBackend* =
  when sigilsHttpBackend.len > 0: sigilsHttpBackend
  elif defined(features.sigils.httpChronos): "chronos"
  else: "async"
  ## The backend behind ``DownloadQueue``.

when defined(features.sigils.httpAsync):
  import http/asyncDownloads
  export asyncDownloads
when defined(features.sigils.httpChronos):
  import http/chronosDownloads
  export chronosDownloads

when HttpBackend == "chronos":
  when not defined(features.sigils.httpChronos):
    {.error: "sigilsHttpBackend=chronos requires the sigils 'httpChronos' feature".}
  import threadChronos
  export threadChronos

  type
    DownloadQueue* = ChronosDownloadQueue
    DownloadThreadPtr* = SigilChronosThreadPtr

  proc newDownloadThread*(): DownloadThreadPtr =
    ## Create the scheduler thread that runs download queues.
    newSigilChronosThread()

  proc newDownloadQueue*(
      maxActive = 4, maxPending = 128, maxBody = 64 * 1024 * 1024
  ): DownloadQueue =
    ## Create a queue actor; move it to a download thread before use.
    newChronosDownloadQueue(maxActive, maxPending, maxBody)

elif HttpBackend == "async":
  when not defined(features.sigils.httpAsync):
    {.error: "sigilsHttpBackend=async requires the sigils 'httpAsync' feature".}
  import threadAsyncs
  export threadAsyncs

  type
    DownloadQueue* = AsyncDownloadQueue
    DownloadThreadPtr* = AsyncSigilThreadPtr

  proc newDownloadThread*(): DownloadThreadPtr =
    ## Create the scheduler thread that runs download queues.
    newSigilAsyncThread()

  proc newDownloadQueue*(
      maxActive = 4, maxPending = 128, maxBody = 64 * 1024 * 1024
  ): DownloadQueue =
    ## Create a queue actor; move it to a download thread before use.
    newAsyncDownloadQueue(maxActive, maxPending, maxBody)

else:
  {.error: "sigilsHttpBackend must be 'async' or 'chronos'".}
