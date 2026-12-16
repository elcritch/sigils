# Experimental OpenSSL support for Chronos

Use the same Sigils download queue, helper thread and Chronos HTTP client
with OpenSSL instead of BearSSL. The patch is experimental. It targets the
stream API used by Sigils and has been tested with Chronos 4.4 and 4.6.

## Enable it in an application

1. Keep the `httpChronos` feature in your Sigils dependency.
2. Install OpenSSL 3 or newer, including development headers and libraries.
3. Include the helper in your application's `config.nims`. Nim only loads
   project configuration from the application's own directory hierarchy.
   Adjust the path if you use a different Atlas dependency directory.

```nim
include "deps/sigils/sigils/http/experimental/chronosOpenSsl.nims"
```

With this setup, switch by recompiling the same source.

```sh
nim c app.nim                       # BearSSL
nim c -d:chronosOpenSSL app.nim     # OpenSSL
```

For an application that always wants OpenSSL, request the Sigils
`httpChronosOpenSSL` feature instead of `httpChronos` and include the same
helper. This enables the Chronos HTTP backend and the patch without a
command-line define. To return to BearSSL, restore `httpChronos` and rerun
Atlas. The separate `-d:ssl` option enables TLS for Nim's standard HTTP client.

The helper uses NimScript's `patchFile("chronos", "tlsstream", ...)`.
It affects **every** import of Chronos TLS in the build, including other
dependencies and HTTPS servers. It leaves dependency sources untouched.
Atlas may still install BearSSL because Chronos declares it as a dependency.

## Libraries and trust

The adapter links to libssl and libcrypto at build time. Use
`-d:sigilsOpenSSLPrefix=/path/to/openssl` to select an installation with
`include` and `lib` directories.

| Platform | Libraries | Default trust source |
| --- | --- | --- |
| Linux | System OpenSSL development package | OpenSSL default CA paths |
| macOS | Homebrew `openssl@3` by default | `/etc/ssl/cert.pem` |
| Windows | MinGW OpenSSL, with matching DLLs available at runtime | Windows ROOT store via OpenSSL 3.2+, otherwise OpenSSL default CA paths |

OpenSSL performs certificate and hostname verification. Its [Windows store
reader](https://docs.openssl.org/3.5/man7/OSSL_STORE-winstore/) omits some
Windows-specific trust properties. The macOS file can differ from Keychain
trust settings. Set `SSL_CERT_FILE` or `SSL_CERT_DIR` before starting workers
to replace the defaults with a PEM bundle or an OpenSSL hashed CA directory.
For a direct TLS connection, `trustAnchors = TrustAnchorStore.new(pem)`
takes precedence over both.

## Scope

- The adapter uses memory BIOs over existing Chronos streams. The client
  and server retain the Chronos TLS 1.2 maximum. OpenSSL policy may further
  restrict older versions. Renegotiation is disabled.
- Use this for self-terminating protocols such as HTTP. As in Chronos,
  transport EOF alone does not establish a verified TLS shutdown.
- Direct access to BearSSL engine fields, raw BearSSL trust anchors and
  BearSSL numeric errors is incompatible. The adapter accepts PEM certificate
  chains, unencrypted PKCS#8 PEM or DER keys, and ALPN lists. Server session
  cache capacity is approximate. Keep each cache local to one event loop.
- The patch uses ARC or ORC, like Sigils. It requires the C backend and
  OpenSSL headers. Apple LibreSSL is unsupported.

## Test in the Sigils checkout

Sigils already includes the helper. Install the `openssl` command for test
certificates. These tests run against local servers.

```sh
atlas install --feature=httpChronos
atlas-run tests chronosOpenSsl.nim chronosDownloads.nim -- -d:chronosOpenSSL
atlas-run tests httpTlsLoopback.nim -- -d:chronosOpenSSL -d:ssl
```

The second test command uses a std/asyncnet TLS server. On macOS point that
server at the same OpenSSL installation, for example by setting
`DYLD_LIBRARY_PATH="$(brew --prefix openssl@3)/lib"` for the test process.
For public HTTPS checks run
`atlas-run tests httpTls.nim -- -d:chronosOpenSSL -d:sigilsNetworkTests`.
