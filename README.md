# Sigils

Sigils provides type-checked **signals and slots** similar to those found in QT but in pure 
Nim for GUIs and other event-driven programs. It also provides *protocols* which provide 
Smalltalk / Objective-C like dynmaic runtime objects and methods built on that foundation.

The core idea behind this object oriented approach is that we have objects which can send
typed **named** messages, which are called *signals*. Other objects can register to listen to
those *signals* by providing a *slot* which are **named** procs. Any slot matching a signal's
message type can be connected!

This provides a lot of flexibility over the more "traditional" Java/C++/Python style OO. We 
have **two** named parameters. That means that instead of trying to cram lots of unrelated 
functionality into a single method that can only be modified via inheritance, we can provide 
a set of *slots* for different behaviors. Those can be combined and mixed and matched independently.

These connections can be queried at runtime with *selectors* similar to Objective-C. *Protocols*
combine these into a runtime contract but with a convenient syntax to describe and implement them.

Sigils uses Nim's ref object inheritance providing easy and familiar syntax for inheritance. This
provides the normal means of data encapsulation. 

The main limitation is that objects must be ref types and inherit from `Agent`, the Sigils base 
object type.

[Documentation](https://elcritch.github.io/sigils/) · [Changelog](CHANGES.md)

## Table of contents

- [Getting started](#getting-started)
- [Examples](#examples)
  - [Signals and slots](#signals-and-slots)
  - [Protocols](#protocols)
  - [Closures](#closures)
  - [Threads](#threads)
- [Compile-time options](#compile-time-options)
  - [Nimble features](#nimble-features)
  - [Compiler defines](#compiler-defines)

## Getting started

Use Nim 2.2.12 or later with ARC, ORC, or Atomic ARC. Add Sigils to your
project's `.nimble` file.

```nim
requires "gh:elcritch/sigils >= 0.45.0"
```

Save the [first example](#signals-and-slots) as `example.nim` in your project,
then install the dependencies with [Atlas](https://github.com/nim-lang/atlas)
or Nimble and run it:

```sh
atlas install # or nimble setup
nim c -r --mm:arc --threads:on example.nim
```

## Examples

### Signals and slots

Let's start by declaring two Sigils objects `Counter` and `Display`. Both objects inherit from `Agent` the core Sigils object type.

Then we'll declare an event with `{.signal.}` and the receiving procedure with `{.slot.}`.

After that, we can use `connect` on instances of `Counter` and `Display` to setup the event listeners. Nim checks that the arguments 
after the source and receiver on *signals* and *slots* match when you call `connect`.

```nim
import sigils

type
  Counter = ref object of Agent
    value: int
  Display = ref object of Agent
    text: string

proc valueChanged(self: Counter, value: int) {.signal.}

proc setValue(self: Counter, value: int) =
  self.value = value
  emit self.valueChanged(value)

proc showValue(self: Display, value: int) {.slot.} =
  self.text = $value

let counter = Counter()
let display = Display()
connect(counter, valueChanged, display, showValue)

counter.setValue(42)
doAssert display.text == "42"

disconnect(counter, valueChanged, display, showValue)
counter.setValue(7)
doAssert display.text == "42"
```

Local slots run during `emit`. Calling `connect` again with the same arguments
keeps a single connection. Connections hold weak references, so keep both
agents alive while you need them.

See [signals and slots](docs/signals-and-slots.md) for overloaded slots and
[collection Sigils](docs/collection-sigils.md) for observing individual items.

### Protocols

A counter can ask a delegate to check a proposed value before accepting it.
Here `CounterPolicy` requires the `allows` selector and leaves the rejection
message optional. `withProtocol` installs the `NonNegative` implementation on
one `DynamicAgent`.

```nim
import sigils

protocol CounterPolicy:
  method allows(value: int): bool
  method rejectionMessage(value: int): string {.optional.}

protocol NonNegative of CounterPolicy:
  method allows(self: DynamicAgent, value: int): bool =
    value >= 0

let policy = DynamicAgent().withProtocol(NonNegative)
doAssert policy.hasAdopted(CounterPolicy)
doAssert policy.allows(42)
doAssert not policy.allows(-1)
doAssert not policy.respondsTo(rejectionMessage)
```

An agent can adopt the protocol once it handles every required selector.
Check optional selectors with `respondsTo` or use `trySend` to get an `Option`.
The [selectors and protocols guide](docs/selectors.md#protocols) also covers
properties, inheritance, and connecting a protocol's signals to matching slots.

### Closures

With the [`closures` feature](#nimble-features) or `-d:sigilsClosures`,
`connectTo` lets you write the slot inline. Pass the display as the receiver
so the closure can use `self` without capturing the display.

```nim
import sigils
import sigils/closures

type
  Counter = ref object of Agent
  Display = ref object of Agent
    text: string

proc valueChanged(self: Counter, value: int) {.signal.}

let counter = Counter()
let display = Display()
let connection = connectTo(counter, valueChanged, display) do(self: Display, value: int):
  self.text = $value & " items"

emit counter.valueChanged(42)
doAssert display.text == "42 items"
connection.disconnect()
```

### Threads

Move an `AgentActor` to a worker and use the returned `AgentProxy` to connect
signals across threads. Here the worker updates the counter and the application
processes replies on its own scheduler.

This complete example sends a value to a background counter and waits for its reply before shutting down:

```nim
import sigils

type
  App = ref object of Agent
    received: bool
    value: int
  Counter = ref object of AgentActor
    value: int

proc changeRequested(self: App, value: int) {.signal.}
proc updated(self: Counter, value: int) {.signal.}

proc setValue(self: Counter, value: int) {.slot.} =
  self.value = value
  emit self.updated(value)

proc record(self: App, value: int) {.slot.} =
  self.value = value
  self.received = true

startLocalThreadDefault()
let home = getCurrentSigilThread()
let worker = newSigilThread()
worker.start()

try:
  # This scope releases the proxy before we stop the worker.
  block:
    let app = App()
    var counter = Counter()
    let proxy = counter.moveToThread(worker)

    connectThreaded(app, changeRequested, proxy, setValue)
    connectThreaded(proxy, updated, app, App.record())

    emit app.changeRequested(42)

    # Wait for the reply, running local callbacks as they arrive.
    while not app.received:
      discard home.poll()
    doAssert app.value == 42
finally:
  worker.setRunning(false)
  worker.join()
```

The actor needs a single owner when you move it. Keep the proxy alive until the
reply arrives. Here `poll()` waits for a message. In a GUI, use `pollAll()`
to drain the queue when the event loop wakes.

The [threading guide](docs/threading.md) covers event loops, thread pools,
and shutdown. The [two-worker example](tests/tmultiexample.nim) shows how to
collect both replies to a single signal.

## Compile-time options

### Nimble features

Select features in your application's `.nimble` file by adding them to the
Sigils requirement, then rerun `atlas install`.

```nim
requires "gh:elcritch/sigils >= 0.45.0 [closures, chronos, ipc]"
```

In a Sigils checkout, use `atlas --feature=closures --feature=chronos --feature=ipc install`
for the same selection.

| Feature | What it enables |
| --- | --- |
| `closures` | [Receiver-bound closures](#closures) with `import sigils/closures`. |
| `sigNameAsStackString` | Stores each `SigilName` in a `StackString[48]`, limiting names to 48 bytes. |
| `sigNameAsString` | Kept for compatibility. `SigilName` already uses Nim's `string` by default. |
| `binny` | [Native library bindings](examples/protocol_dynlib/README.md) for protocols. |
| `siwin` | Adds a [Siwin event loop](docs/threading.md#siwin-application-loop) hook for incoming messages. |
| `chronos` | Exposes `SigilChronosThread` through `sigils/threads` and enables Chronos transports. |
| `cbor` | [CBOR-RPC](docs/ipc.md#cbor-rpc) via `sigils/rpcs/cborRpc`. Add `chronos` for the Chronos transport. |
| `ipc` | Includes CBOR-RPC and the [selector IPC peer](docs/ipc.md#ipc-peers). Add `chronos` for the [Chronos example](docs/ipc.md#run-the-calculator-example). |
| `mummy` | Installs Mummy for the [WebSocket example](examples/mummy_websockets.nim). |
| `httpAsync` | [HTTP downloads](docs/http.md) with `std/asyncdispatch` and `std/httpclient`. Use `-d:ssl` for HTTPS. |
| `httpChronos` | [HTTP downloads](docs/http.md) with Chronos and BearSSL. |
| `httpChronosOpenSSL` | Chronos downloads with [experimental OpenSSL support](docs/chronos-openssl.md). Requires a `config.nims` include. |

[JSON-RPC](docs/jsonrpc.md) needs no feature or define. Import
`sigils/rpcs/jsonrpc` and the transport module you need.

### Compiler defines

| Define | Effect |
| --- | --- |
| `-d:sigilsClosures` or `-d:sigils.closures` | Enables closure slots like the `closures` feature. |
| `-d:sigilsSigilNameStack` or `-d:sigils.sigNameAsStackString` | Selects stack names when `stack_strings` is already on the compiler path. |
| `-d:sigilsHttpBackend=async` | Selects the async backend when both HTTP backends are enabled. Chronos is the default in that case. |
| `-d:sigilsCborSerde` | Uses CBOR for [packed calls](docs/signals-and-slots.md#payload-encoding). Requires `cborious`. |
| `-d:sigilsPreserveProtocolSignatures` | Keeps declaration text in protocol metadata for introspection. |
| `-d:sigilsNilReceiverNoop` | Skips slot and selector dispatch on a nil receiver. The default raises `NilReceiverDefect`. |
| `-d:sigilsDebug` | Includes agent names in debug output. |
