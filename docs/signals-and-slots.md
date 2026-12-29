# Signals and slots

Signals announce events. Slots are procedures connected to those signals.
An emission delivers the signal's arguments to each connected slot.

## Connect and emit

Declare a signal with `{.signal.}` and a receiving procedure with `{.slot.}`.
The first parameter identifies the source or receiver. The remaining slot
parameters must match the signal's payload.

```nim
import sigils

type Counter = ref object of Agent
  value: int

proc valueChanged(source: Counter, value: int) {.signal.}

proc setValue(self: Counter, value: int) {.slot.} =
  self.value = value

let source = Counter()
let display = Counter()
connect(source, valueChanged, display, setValue)

emit source.valueChanged(42)
doAssert display.value == 42

disconnect(source, valueChanged, display, setValue)
emit source.valueChanged(7)
doAssert display.value == 42
```

Agents can send or receive signals. A signal can connect to multiple slots,
including slots on different receivers. Calling `connect` repeatedly for the
same connection is idempotent. A slot is also an ordinary Nim procedure, so
`display.setValue(10)` calls it directly.

## Selecting a slot

When a slot is overloaded, qualify it with the receiver type. You can also
name a parent type to select its slot. Using the counter above, a second
display can subscribe to the same signal.

```nim
let second = Counter()
connect(source, valueChanged, second, Counter.setValue)
emit source.valueChanged(9)
doAssert second.value == 9
```

The pragmas also generate helpers for inspecting the payload types. Pass
`SignalTypes` as the first argument to get the tuple of argument types after
the source or receiver.

```nim
doAssert SignalTypes.valueChanged(Counter) is (int,)
doAssert SignalTypes.setValue(Counter) is (int,)
```

## Ignoring a payload

A slot with no payload can subscribe to a signal with arguments when the
connection explicitly permits it.

```nim
proc refresh(self: Counter) {.slot.} =
  echo "refresh"

connect(source, valueChanged, display, refresh, acceptVoidSlot = true)
```

## Delivery and lifetime

Connections hold weak references to both agents. Keep the source and receiver
alive while you need the connection. Destroying either agent removes its
connections.

Ordinary local connections call their slots during `emit`. A queued connection
runs when its scheduler processes the message. Keep the receiver alive until
delivery is complete. See the
[threading guide](threading.md) for queued and cross-thread delivery, actor
ownership, and scheduler polling.

For a receiver-bound closure, enable `-d:sigilsClosures` or the `closures`
package feature and import `sigils/closures`. Pass the receiver as the third
argument to `connectTo` and use the returned handle to disconnect. See the
[closure example in the README](https://github.com/elcritch/sigils/blob/main/README.md#closures)
for a complete example.

### Custom destructors

If you override `=destroy` on a direct subclass of `Agent`, call
`destroyAgent` to remove subscriptions and release the agent's resources.

```nim
type CustomCounter = ref object of Agent

proc `=destroy`(self: var typeof(CustomCounter()[])) =
  # Release any resources owned by CustomCounter here.
  destroyAgent(self)
```

## Payload encoding

Sigils packs local requests in its own typed `Variant` by default. To use
CBOR for packed calls, enable `-d:sigilsCborSerde` with `cborious` on the
compiler path. The [JSON-RPC](jsonrpc.md) and [CBOR-RPC](ipc.md#cbor-rpc)
adapters encode messages at the transport boundary and leave the local
default in place.

For an owned payload, declare both the signal argument and slot parameter as
`sink Document`. Emit a temporary or use `ensureMove(document)` at its last
use. The final delivery consumes the payload, including replies sent through
a worker proxy. Earlier deliveries receive copies. Direct local delivery
preserves reference identity, while packed and threaded delivery use the
subscription's clone policy.

To reuse a packed request, call `emit((agent, request))` or `callSlotsCopy`.
The lower-level `callSlots` takes ownership of the request. `rpcUnpackMove`
consumes its payload, so release any aliases first. With the default encoding,
`rpcPack(Isolated[T])` allows extraction but cloning raises `ValueError`.
This overload does not support signal tuples containing `Isolated[T]`.

## Related guides

For a named operation that needs a reply, use a [selector](selectors.md).
For observing individual entries in a keyed collection, see
[collection Sigils](collection-sigils.md).
