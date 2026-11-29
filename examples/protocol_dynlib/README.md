# A Sigils protocol exported by a dynamic library

The producer implements `CounterProtocol` and publishes it through two Nim
facades. Binny projects the shared contract into both bindings. The consumer
imports `counter`, sends `increment` to a counter supplied by the library, and
connects an observer to the counter's `changed` signal.
It also installs a second named implementation through its published factory.

[Protocol](counterprotocol.nim) · [Producer](producer.nim) · [Consumer](consumer.nim)

Binny exposes the factory and treats `Counter` as an opaque handle. The
generated signal uses `DynamicAgent` as its source, so the consumer can subscribe
to the instance returned by the factory. The producer owns the concrete counter
and its state. [Export configuration](native_dynlib.json)

## Run

Install the Sigils Atlas dependencies with the `binny` feature enabled from the
repository root.

```sh
atlas --feature=binny install
```

Use Nim 2.4.2 with `nifler` and `nifmake`. From this directory, run the task
with the installed Binny checkout or point `BINNY_PATH` at another checkout.

```sh
BINNY_PATH="$(cd ../../deps/binny && pwd)"
export BINNY_PATH
nim --path:"$BINNY_PATH" testDynlib
```

The task builds the library and runs a separate consumer. It checks the shared
contract's identity in both facades, private contracts, a receiver-bound
property, signal delivery, and installation of the named implementation. It
also connects and disconnects a producer-owned slot on an opaque receiver.
Both builds use ARC and `-d:useMalloc`.
