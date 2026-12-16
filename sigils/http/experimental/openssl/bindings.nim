## Private, header-checked bindings. Link libssl and libcrypto together rather
## than guessing matching ABI versions from two independent dynlib searches.
import std/os
when defined(macosx): import std/strutils

const
  sigilsOpenSSLPrefix {.strdefine.} = ""
  prefix =
    when sigilsOpenSSLPrefix.len > 0: sigilsOpenSSLPrefix
    elif defined(macosx): staticExec("brew --prefix openssl@3").strip
    else: ""
  headerPath = currentSourcePath().parentDir / "adapter.h"

when prefix.len > 0:
  {.passC: "-I" & quoteShell(prefix / "include").}
  {.passL: "-L" & quoteShell(prefix / "lib").}
{.passL: "-lssl -lcrypto".}
{.compile: "adapter.c".}

{.push header: headerPath, raises: [].}
type
  SslObj {.importc: "SSL", incompleteStruct.} = object
  SslSessionObj {.importc: "SSL_SESSION", incompleteStruct.} = object
  CtxObj {.importc: "SSL_CTX", incompleteStruct.} = object
  CertObj {.importc: "X509", incompleteStruct.} = object
  KeyObj {.importc: "EVP_PKEY", incompleteStruct.} = object
  StoreObj {.importc: "X509_STORE", incompleteStruct.} = object
  BioObj {.importc: "BIO", incompleteStruct.} = object
  Ssl* = ptr SslObj
  Ctx* = ptr CtxObj
  Cert* = ptr CertObj
  Key* = ptr KeyObj

{.push cdecl, importc.}
proc sigils_key*(data: ptr byte, len: clong): Key
proc sigils_cert*(data: ptr byte, len: clong): Cert
proc sigils_options*(ctx: Ctx, low, high, server, prefer: cint,
    sessions: clong): cint
proc sigils_verify*(ctx: Ctx, file, dir: cstring, custom, skip: cint): cint
proc sigils_alpn*(ctx: Ctx, protos: ptr byte, server: cint): cint
proc sigils_session*(ctx: Ctx, server: cint, host: cstring, ip: cint): Ssl

proc sigils_context*(): Ctx
proc SSL_CTX_free*(ctx: Ctx)
proc EVP_PKEY_free*(key: Key)
proc X509_free*(cert: Cert)
proc SSL_CTX_use_PrivateKey*(ctx: Ctx, key: Key): cint
proc SSL_CTX_use_certificate*(ctx: Ctx, cert: Cert): cint
proc SSL_CTX_add1_chain_cert*(ctx: Ctx, cert: Cert): clong
proc SSL_CTX_check_private_key*(ctx: Ctx): cint
proc SSL_CTX_get_cert_store*(ctx: Ctx): ptr StoreObj
proc X509_STORE_add_cert*(store: ptr StoreObj, cert: Cert): cint
proc SSL_free*(ssl: Ssl)
proc SSL_version*(ssl: Ssl): cint
proc SSL_get_session*(ssl: Ssl): ptr SslSessionObj
proc SSL_SESSION_has_ticket*(session: ptr SslSessionObj): cint
proc SSL_do_handshake*(ssl: Ssl): cint
proc SSL_get_error*(ssl: Ssl, ret: cint): cint
proc sigils_selected*(ssl: Ssl, len: ptr cuint): cstring
proc SSL_read*(ssl: Ssl, data: pointer, len: cint): cint
proc SSL_write*(ssl: Ssl, data: pointer, len: cint): cint
proc SSL_shutdown*(ssl: Ssl): cint
proc SSL_get_rbio*(ssl: Ssl): ptr BioObj
proc SSL_get_wbio*(ssl: Ssl): ptr BioObj
proc BIO_ctrl_pending*(bio: ptr BioObj): csize_t
proc BIO_read*(bio: ptr BioObj, data: pointer, len: cint): cint
proc BIO_write*(bio: ptr BioObj, data: pointer, len: cint): cint
proc BIO_new_mem_buf*(data: pointer, len: cint): ptr BioObj
proc BIO_free*(bio: ptr BioObj): cint
proc PEM_read_bio*(bio: ptr BioObj, name, header: ptr cstring,
    data: ptr ptr byte, length: ptr clong): cint
proc OPENSSL_free*(p: pointer)
proc sigils_pem_end*(): cint
proc ERR_clear_error*()
proc ERR_get_error*(): culong
proc ERR_error_string_n*(code: culong, buf: cstring, len: csize_t)
{.pop.}

var
  SSL_ERROR_WANT_READ* {.importc.}: cint
  SSL_ERROR_WANT_WRITE* {.importc.}: cint
  SSL_ERROR_ZERO_RETURN* {.importc.}: cint
{.pop.}
