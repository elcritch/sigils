# Experimental OpenSSL support for Chronos

Use the same Sigils download queue, helper thread and Chronos HTTP client
with OpenSSL instead of BearSSL. The patch is experimental. It targets the
stream API used by Sigils and has been tested with Chronos 4.4 and 4.6.

## Enable it in an application

Install OpenSSL 3 or newer, including development headers and libraries.
Request the feature in the application's `.nimble` file. If you already
depend on Sigils, add `httpChronosOpenSSL` to that requirement's feature list.

```nim
requires "gh:elcritch/sigils >= 0.42.1 [httpChronosOpenSSL]"
```

Include the helper once in the application's `config.nims`. Atlas adds
Sigils to Nim's search path, so this works with custom dependency directories.

```nim
include "sigils/http/experimental/chronosOpenSsl.nims"
```

Run `atlas install`, then build with `nim c app.nim`. Atlas writes the feature
define into `nim.cfg`. Nim loads the application's `config.nims` on each build,
and the helper registers the patch when the feature is present. Nim does
not automatically run a dependency's project configuration.

To switch per build, replace `httpChronosOpenSSL` with `httpChronos`, rerun
`atlas install`, and leave the include in place.

```sh
nim c app.nim                       # BearSSL
nim c -d:chronosOpenSSL app.nim     # OpenSSL
```

The separate `-d:ssl` option enables TLS for Nim's standard HTTP client.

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

- The adapter uses memory BIOs over existing Chronos streams. Clients and
  servers negotiate up to TLS 1.3 by default and can use TLS 1.2 with older
  peers. Set `maxVersion = TLSVersion.TLS12` on a stream to cap it at TLS 1.2.
  OpenSSL policy may further restrict older versions. Renegotiation is disabled.
- Use this for self-terminating protocols such as HTTP. As in Chronos,
  transport EOF alone does not establish a verified TLS shutdown.
- Direct access to BearSSL engine fields, raw BearSSL trust anchors and
  BearSSL numeric errors is incompatible. The adapter accepts PEM certificate
  chains, unencrypted PKCS#8 PEM or DER keys, and ALPN lists. A TLS 1.3 server
  sends a stateful session ticket when supplied with a session cache. Cache
  capacity is approximate. Keep each cache local to one event loop.
- The patch uses ARC or ORC, like Sigils. It requires the C backend and
  OpenSSL headers. Apple LibreSSL is unsupported.

## Test in the Sigils checkout

Only `tests/config.nims` loads the helper, and only for explicit OpenSSL
builds. Normal Chronos tests use upstream BearSSL. Install the `openssl`
command for local test certificates.

```sh
atlas install --feature=httpChronos
atlas-run tests chronosDownloads.nim
atlas-run tests chronosOpenSsl.nim chronosDownloads.nim -- -d:chronosOpenSSL
atlas-run tests httpTlsLoopback.nim -- -d:chronosOpenSSL -d:ssl
```

The last test command uses a std/asyncnet TLS server. On macOS point that
server at the same OpenSSL installation, for example by setting
`DYLD_LIBRARY_PATH="$(brew --prefix openssl@3)/lib"` for the test process.
For public HTTPS checks run
`atlas-run tests httpTls.nim -- -d:chronosOpenSSL -d:sigilsNetworkTests`.
