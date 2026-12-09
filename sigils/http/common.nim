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

type
  DownloadMethod* = enum
    dmGet = "GET"
    dmHead = "HEAD"
    dmPost = "POST"
    dmPut = "PUT"
    dmPatch = "PATCH"
    dmDelete = "DELETE"

  DownloadOptions* = object
    ## How to send a request. The default is a GET that follows redirects.
    httpMethod*: DownloadMethod
    headers*: seq[(string, string)]
      ## Request headers, such as ``Cookie`` or ``Content-Type``.
      ## The backend sets request framing from ``body``. Caller-supplied
      ## ``Content-Length`` and ``Transfer-Encoding`` are rejected.
    body*: string
    reportRedirects*: bool
      ## Report a 3xx response, with its ``location`` header, instead of
      ## following it.
    maxResponseHeadersSize*: Natural
      ## Chronos response header limit in bytes. Zero uses its default.

  DownloadRequest* = object
    id*: uint64
    url*: string
    options*: DownloadOptions

proc isHttpUrl(uri: Uri): bool =
  uri.scheme.toLowerAscii() in ["http", "https"] and uri.hostname.len > 0

proc isValidDownloadUrl*(url: string): bool =
  ## Accept absolute HTTP and HTTPS URLs without control line breaks.
  url.len > 0 and not url.contains({'\r', '\n', '\0'}) and
    parseUri(url).isHttpUrl()

proc isValidHeader(name, value: string): bool =
  ## Accept an HTTP token name and a value without line breaks.
  const TokenChars = {'!', '#', '$', '%', '&', '\'', '*', '+', '-', '.', '^', '_',
    '`', '|', '~'} + Digits + Letters
  name.len > 0 and name.allCharsInSet(TokenChars) and
    not value.contains({'\r', '\n', '\0'})

proc isValidOptions*(options: DownloadOptions): bool =
  for (name, value) in options.headers:
    if not isValidHeader(name, value) or
        name.toLowerAscii() in ["content-length", "transfer-encoding"]:
      return false
  true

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

proc origin(uri: Uri): (string, string, string) =
  let scheme = uri.scheme.toLowerAscii()
  let port =
    if uri.port.len > 0: uri.port
    elif scheme == "https": "443"
    else: "80"
  (scheme, uri.hostname.toLowerAscii(), port)

proc redirected*(
    options: DownloadOptions, status: int, current, target: string
): DownloadOptions =
  ## The options for following a redirect from ``current`` to ``target``.
  ## A 303, or a 301 or 302 answering a POST, becomes a GET without a body,
  ## as browsers do. A different origin gets its own Host and no credentials.
  result = options
  if (status == 303 and options.httpMethod != dmHead) or
      (status in [301, 302] and options.httpMethod == dmPost):
    result.httpMethod = dmGet
    result.body = ""
    result.headers = @[]
    for (name, value) in options.headers:
      if name.toLowerAscii() != "content-type":
        result.headers.add (name, value)
  if parseUri(current).origin != parseUri(target).origin:
    let headers = move result.headers
    for (name, value) in headers:
      if name.toLowerAscii() notin
          ["authorization", "cookie", "host", "proxy-authorization"]:
        result.headers.add (name, value)

proc addHeader*(headers: var Table[string, string], name, value: string) =
  ## Store a response header under its lowercase name, joining repeats with
  ## ", ". Repeated ``set-cookie`` headers are joined with "\n" instead,
  ## since a cookie's ``Expires`` date contains commas.
  let key = name.toLowerAscii()
  if key in headers:
    headers[key].add((if key == "set-cookie": "\n" else: ", ") & value)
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
    maxPending: int, id: uint64, url: string, options = DownloadOptions(),
): string =
  ## Return why a request cannot be queued, or an empty string.
  if closed:
    DownloadQueueClosed
  elif id == 0 or isActive or id in pending or not isValidDownloadUrl(url) or
      not options.isValidOptions():
    InvalidDownloadRequest
  elif pending.len >= maxPending:
    DownloadQueueFull
  else:
    ""
