# A Sigils protocol exported by a dynamic library

The producer implements `CounterProtocol` and publishes it through two Nim
facades. Binny projects the shared contract into both bindings. The consumer
imports `counter`, sends `increment` to a counter supplied by the library, and
connects an observer to the counter's `changed` signal.
It also installs a second named implementation through its published factory.

[Protocol](counterprotocol.nim) · [Producer](producer.nim) · [Consumer](consumer.nim)

Binny exposes the factory and treats `Counter` and `TextCounter` as opaque
handles. Both have a `changed` signal with a different payload. The consumer
connects each signal using its original source type and Binny supplies
conversions to their shared agent base for delivery. The producer owns each
counter and its state. [Export configuration](native_dynlib.json)

## Run

Install the Sigils Atlas dependencies with the `binny` feature enabled from the
repository root.

```sh
atlas --feature=binny install
```

Use Nim 2.4.4 or later with `nifler` and `nifmake`, and Binny 0.15.1 or
later. From this directory, run the task with the installed Binny checkout
or point `BINNY_PATH` at another checkout.

```sh
BINNY_PATH="$(cd ../../deps/binny && pwd)"
export BINNY_PATH
nim --path:"$BINNY_PATH" testDynlib
```

The task builds the library and compiles the consumer against a copy of the
Sigils sources in `build/consumerDeps`, from a separate working directory. It
checks that an `AgentActor` returned
as `Agent` passes the consumer's type check and initializes on the first
signal. Build both sides with the `binny` feature to share these types across
installations.

The consumer checks the shared contract's identity in both facades, private
contracts, a receiver-bound property, signal delivery, and installation of the
named implementation. It also connects and disconnects a producer-owned
slot on an opaque receiver. A raising producer export checks that `ValueError`
retains its message across the library boundary, that failed calls do not emit
signals, and that later calls still succeed. Other producer calls check typed
handling of `UnhandledSelectorError`, `ProtocolConformanceError`, and
`IsolationError` with separate Sigils installations. The IPC-enabled variant
also covers CBOR errors. Enabling both IPC and Chronos adds IPC transport and
experimental OpenSSL TLS errors. Runtime subtype checks
cover reactive values, collections, timers, and proxies. Both builds use ARC
and `-d:useMalloc`.

Binny bridges `CatchableError` from selected native exports. Producer-side
`Defect`s and exceptions raised by callbacks are outside that bridge. In a
local Nim 2.4.4 test, a producer `doAssert` returned to the consumer without
reporting the failure. Validate recoverable input with a catchable exception
before it reaches an assertion or another defect.

With Nim 2.4.4, combining `nim c -r` with `--spawnCodegen:off` or
`-d:nimBetterRun` can make the compiler try to read Sigils' virtual type
identity paths. Compile and run as separate commands in that configuration.

To run all the exception checks, install the additional features and the
OpenSSL development libraries, then run `testDynlib` as above.

```sh
atlas --feature=binny --feature=ipc --feature=chronos install
```
