## Internal copy of the installed stdlib HTTP client with safe status parsing
## and async TLS peer identity verification.
## Nim 2.0 and 2.2 convert an untrusted status to HttpCode before checking it,
## causing a RangeDefect (or process termination with --panics:on). Parse the
## installed source so the networking and TLS code still comes from that Nim.

import std/[compilesettings, macros, strutils]

when defined(ssl):
  import std/[asyncnet, net, openssl]
  from std/envvars import getEnv

  type X509VerifyParam = ptr object

  proc SSL_get0_param(ssl: SslPtr): X509VerifyParam {.
    cdecl, importc, dynlib: DLLSSLName.}
  proc X509_VERIFY_PARAM_set1_host(
      param: X509VerifyParam, name: cstring, length: csize_t
  ): cint {.cdecl, importc, dynlib: DLLUtilName.}
  proc X509_VERIFY_PARAM_set1_ip_asc(param: X509VerifyParam,
      ip: cstring): cint {.
    cdecl, importc, dynlib: DLLUtilName.}

  proc newHttpTlsContext(): SslContext =
    newContext(caFile = getEnv("SSL_CERT_FILE"), caDir = getEnv("SSL_CERT_DIR"))

  proc wrapHttpClientSocket(ctx: SslContext, socket: Socket, hostname: string) =
    ctx.wrapConnectedSocket(socket, handshakeAsClient, hostname)

  proc wrapHttpClientSocket(ctx: SslContext, socket: AsyncSocket,
      hostname: string) =
    # OpenSSL treats an empty name as disabling name checks and a leading dot
    # as a domain suffix. Neither is a valid HTTP peer identity.
    if hostname.len == 0 or hostname[0] == '.' or '\0' in hostname:
      raise newException(SslError, "invalid TLS peer name")
    ctx.wrapSocket(socket)
    let ssl = socket.sslHandle
    let param = SSL_get0_param(ssl)
    if param == nil:
      raiseSSLError("could not get TLS peer verification parameters")
    if isIpAddress(hostname):
      if X509_VERIFY_PARAM_set1_ip_asc(param, hostname.cstring) != 1:
        raiseSSLError("could not set expected TLS peer IP address")
    else:
      if X509_VERIFY_PARAM_set1_host(param, hostname.cstring,
          hostname.len.csize_t) != 1:
        raiseSSLError("could not set expected TLS peer name")
      if SSL_set_tlsext_host_name(ssl, hostname.cstring) != 1:
        raiseSSLError("could not set TLS server name indication")
    # AsyncSocket starts the handshake on first I/O.
    sslSetConnectState(ssl)

  proc patchHttpTls(node: var NimNode, contexts, connections: var int) =
    if node.kind == nnkCall and node.len == 2 and node[0].eqIdent("newContext"):
      let mode = node[1]
      if mode.kind == nnkExprEqExpr and mode[0].eqIdent("verifyMode") and
          mode[1].eqIdent("CVerifyPeer"):
        node = newCall(bindSym"newHttpTlsContext")
        inc contexts
        return
    if node.kind == nnkCall and node.len == 4 and node[0].kind == nnkDotExpr:
      let callee = node[0]
      if callee[1].eqIdent("wrapConnectedSocket") and node[2].eqIdent("handshakeAsClient"):
        node = newCall(bindSym"wrapHttpClientSocket", callee[0], node[1], node[3])
        inc connections
        return
    for i in 0..<node.len:
      var child = node[i]
      patchHttpTls(child, contexts, connections)
      node[i] = child

macro loadHttpClient(): untyped =
  let sourcePath = querySetting(SingleValueSetting.libPath) & "/pure/httpclient.nim"
  result = parseStmt(staticRead(sourcePath))
  var replaced = 0
  for node in result:
    if node.kind == nnkProcDef and node.name.eqIdent("code") and
        node.body.kind != nnkEmpty:
      var statements = 0
      for statement in node.body:
        if statement.kind notin {nnkCommentStmt, nnkEmpty}:
          inc statements
      if statements != 1 or not node.body[^1].repr.contains(
          "return response.status[0 .. 2].parseInt.HttpCode"):
        error("unsupported std/httpclient status parser", node)
      node.body = parseStmt("""if response.status.len < 3 or response.status[0] notin {'1'..'5'} or
    response.status[1] notin {'0'..'9'} or response.status[2] notin {'0'..'9'}:
  raise newException(ValueError, "invalid HTTP response status")
return response.status[0..2].parseInt.HttpCode
""")
      inc replaced
  if replaced != 1:
    error("unsupported std/httpclient: expected one status parser")
  when defined(ssl):
    var contexts, connections: int
    patchHttpTls(result, contexts, connections)
    if contexts != 1 or connections == 0:
      error("unsupported std/httpclient: could not configure TLS verification")

loadHttpClient()
