## Request validation, redirect policy, and queue bookkeeping shared by the
## HTTP download backends.

import std/[deques, strutils, tables, uri]

const
  MaxDownloadRedirects* = 5
    ## Redirects followed before a 3xx response is reported to the caller.
  DownloadCancelled* = "cancelled"
  DownloadQueueClosed* = "download queue is closed"
  DownloadQueueFull* = "download queue is full"
  InvalidDownloadRequest* = "invalid or duplicate download request"
  DownloadBodyTooLarge* = "HTTP response exceeds body limit"

type DownloadRequest* = object
  id*: uint64
  url*: string

proc isHttpUrl(uri: Uri): bool =
  uri.scheme.toLowerAscii() in ["http", "https"] and uri.hostname.len > 0

proc isValidDownloadUrl*(url: string): bool =
  ## Accept absolute HTTP and HTTPS URLs without control line breaks.
  url.len > 0 and not url.contains({'\r', '\n', '\0'}) and
    parseUri(url).isHttpUrl()

proc isRedirectStatus*(status: int): bool =
  status in [301, 302, 303, 307, 308]

proc redirectUrl*(current, location: string): string =
  ## Resolve a ``Location`` header against the current URL.
  ## Raises ``ValueError`` unless the target is an HTTP or HTTPS URL.
  if location.len == 0 or location.contains({'\r', '\n', '\0'}):
    raise newException(ValueError, "invalid HTTP redirect location")
  let target = combine(parseUri(current), parseUri(location))
  if not target.isHttpUrl():
    raise newException(ValueError, "invalid HTTP redirect location")
  $target

proc addHeader*(headers: var Table[string, string], name, value: string) =
  ## Store a response header under its lowercase name, joining repeats.
  let key = name.toLowerAscii()
  if key in headers:
    headers[key].add(", " & value)
  else:
    headers[key] = value

proc contains*(pending: Deque[DownloadRequest], id: uint64): bool =
  for item in pending:
    if item.id == id:
      return true

proc takePending*(pending: var Deque[DownloadRequest], id: uint64): bool =
  ## Remove a pending request, returning whether it was queued.
  var remaining = initDeque[DownloadRequest]()
  while pending.len > 0:
    let item = pending.popFirst()
    if item.id == id:
      result = true
    else:
      remaining.addLast(item)
  pending = move remaining

proc rejection*(
    pending: Deque[DownloadRequest], isActive, closed: bool,
    maxPending: int, id: uint64, url: string,
): string =
  ## Return why a request cannot be queued, or an empty string.
  if closed:
    DownloadQueueClosed
  elif id == 0 or isActive or id in pending or not isValidDownloadUrl(url):
    InvalidDownloadRequest
  elif pending.len >= maxPending:
    DownloadQueueFull
  else:
    ""
