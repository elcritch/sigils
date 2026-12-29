# CBOR-RPC and IPC

Sigils IPC carries slots, signals, and typed selectors across a stream.
Use the `ipc` feature for a bidirectional peer or `cbor` for the RPC adapter
alone. Both use CBOR messages inside a bounded length frame.

## CBOR-RPC

With either feature, import `sigils/rpcs/cborRpc` for routing and choose
a transport.

| Transport module | Where I/O runs |
| --- | --- |
| `sigils/rpcs/cbor/crSelector` | On a local selector scheduler or a helper selector thread. |
| `sigils/rpcs/cbor/crChronos` | On a helper Chronos thread. Also requires the `chronos` feature. |

Use `CborRpcIoAgent` to implement another transport.

## IPC peers

With `ipc`, import `sigils/ipc/selectorPeer` for numeric IPv4 and IPv6 TCP
addresses or Unix-domain sockets on POSIX. Requests complete through signals
on the owning selector thread. Keep peers and accepted streams alive and close
them before closing the scheduler.

The underlying `sigils/transports/selectorStream` supports bounded output
queues, read pause and resume, flushing before close, and explicit deadlines.
The selector transport has no DNS, TLS, or Windows named pipe support.

Enable both `chronos` and `ipc` and import `sigils/ipc` for the Chronos peer.
A Chronos `AddressFamily.Unix` endpoint uses a Unix-domain socket on POSIX and
a named pipe on Windows.

## Run the calculator example

The [Chronos IPC example](https://github.com/elcritch/sigils/blob/main/examples/chronos_ipc.nim)
exposes a protocol method by registering its selector on an IPC router.

```nim
import sigils
import sigils/ipc

protocol Calculator:
  method addNumbers(left, right: int): int

protocol CalculatorService of Calculator:
  method addNumbers(self: DynamicAgent, left, right: int): int =
    left + right

let calculator = DynamicAgent().withProtocol(CalculatorService)
let router = newIpcRouter()
router.registerSelector("calculator", calculator, addNumbers)
```

In the Sigils checkout, build the example and start the server.

```sh
atlas --feature=chronos --feature=ipc install
nim c examples/chronos_ipc.nim
./examples/chronos_ipc server
```

In another terminal, run the client from the same directory.

```sh
./examples/chronos_ipc client
```

The client prints `20 + 22 = 42`. Stop the server with Ctrl+C. On Windows,
append `.exe` to the executable name.

## Wire model

Each connection is bidirectional. One peer may issue requests while also
serving requests from the other peer.

The RPC envelope is CBOR with these fields:

- protocol version;
- message kind (`request`, `response`, `notify`, or `error`);
- request ID for request/response correlation;
- target and method/signal name;
- nested CBOR payload;
- error code and message.

Selectors and slots use request/response. Signals use one-way notifications.
Each explicit endpoint registration installs CBOR codecs for that endpoint's
argument and result types.

The native stream frame is:

```text
+-------------+--------------------------+------------------------+
| CBOR tag 24 | fixed byte-string head   | CBOR envelope          |
| d8 18       | 5a + u32 byte length     | exactly byte length    |
+-------------+--------------------------+------------------------+
```

Sigils applies a fixed32 application profile to the standard encoded-CBOR tag.
The tag and byte-string head form a seven-byte prefix; see the
[tag-24 framing profile](cbor-tag24-fixed32-frame.md). The default maximum
payload is 16 MiB. The reader rejects the wrong prefix, zero-length payloads,
and oversized frames before allocating their payload. The writer submits the
tag, byte-string header, and payload to Chronos in one write, so concurrent RPC
calls cannot interleave parts of different frames.

IPC CBOR is attached only to calls that cross the IPC boundary. Normal local and
cross-thread Sigils calls continue using the existing variant representation;
this avoids serialization work and preserves support for process-local values
such as closures and agent references.

## API outline

- `newIpcRouter()` creates an endpoint registry.
- `registerSlot` exposes a generated slot.
- `registerSignal` accepts a generated typed signal descriptor and allows
  incoming notifications.
- `registerSelector` exposes one typed selector.
- `createIpcServer` binds a Chronos TCP, Unix-socket, or named-pipe endpoint.
- `connectIpc` creates a bidirectional peer.
- `callSlot`, `callSelector`, and `notifySignal` are the typed client operations.

Server handlers currently run synchronously on their Chronos dispatcher. Keep
them short and nonblocking, or hand work to a Sigils worker thread. Transport
security is also the caller's responsibility: protect local socket/pipe paths,
and do not expose the direct TCP transport to untrusted networks without an
authentication and encryption layer.
