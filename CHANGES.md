## 0.45.0

- Fix a crash when destroying a receiver frees another source it listens to. This
  happened when a connection's closure held the last reference to that source.
- Run connection cleanup when a plain `Agent()` is destroyed.
- Defer release of removed closure environments until subscription scans and
  actor locks finish, so nested teardown can safely remove another subscription.
- Release receiver-bound closure captures correctly with Nim's incremental C
  backend.
- Raise catchable `IsolationError` when `moveToThread` cannot move a shared actor.
- Preserve Sigils exception and built-in subclass identities across Binny
  native-library boundaries.
- Remove `sigils/smartptrs` and the re-exports of `UniquePtr` and `ConstPtr`.
  Import `threading/smartptrs` directly for those types. For shared ownership,
  import Thetos's `SharedPtr` from `sigils` or `thetos/sharedptr`.

## 0.44.1

- Share protocol descriptors across generated implementation factories. Each
  factory keeps its own static method and observer tables while referring to the
  original descriptor. This removes repeated requirement arrays in libraries
  with several implementations of the same protocol.

## 0.44.0

- Reduce compile time and generated code for large protocol APIs. Sigils
  builds static descriptors and method tables at compile time, shares receiver
  checks across methods and instantiates selector sends and captures on
  demand. Protocols with runtime parents still take a snapshot at initialization.
- Generated Binny protocol declarations import `sigils/selectors`. Clients
  that only call selectors can omit `sigils/core` and its actor dependencies.
- Give `AgentActor` a stable Binny type identity so signal delivery recognizes
  actors returned as `Agent` across separate Sigils installations. Rebuild both
  the library and client with the `binny` feature when sharing actors.
- Require Binny 0.15.1 or later for the optional `binny` feature. Add a
  [protocol benchmark](benchmarks/README.md#protocol-compilation) for both
  native bindings and ordinary Nim imports.

## 0.43.1

- The `binny` feature gives the shared agent hierarchy stable Nim type
  identities across producer and consumer checkouts on Nim 2.4 and later.
  Build both with the feature enabled when sharing agent subclasses across a
  native library.

## 0.43.0

- Require Thetos 0.17.3 or later and use its `SharedPtr` for agent endpoints,
  mailboxes, and `isolateRuntime`. Callers that import `SharedPtr` from
  `threading/smartptrs` can import it from `thetos/sharedptr` or `sigils`.

## 0.42.1

- Add an experimental OpenSSL option for Chronos HTTP downloads. The
  application opts in through its NimScript configuration. The OpenSSL
  adapter supports TLS 1.3 with TLS 1.2 fallback. BearSSL remains the default
  for `httpChronos`.

## 0.42.0

- `SigilName` now defaults to Nim's `string`. Enable `sigNameAsStackString`
  to restore `StackString[48]`. Only that feature requires `stack_strings`.
  Existing `sigNameAsString` requests remain valid.
- Generated protocols that supply every required selector now check conformance
  once per factory. Partial implementations still check each receiver.
- Selector sends retain only the active method and skip dispatch frames for
  single methods when no override is active.
- Ordinary signals compare stack names without allocating strings, skip
  unnecessary wildcard searches and move fewer subscriptions during delivery.
- Disconnecting a slot shifts the remaining entries in one pass. A receiver
  stays linked to the source until its last subscription is removed, even
  when it listens to several signals.

## 0.41.2

- HTTP download queues report the final response URL and allow a per-request Chronos response header limit.

## 0.41.1

- HTTP download queues take an `enqueueRequest` slot with `DownloadOptions`:
  a method, request headers such as `Cookie`, a body, and `reportRedirects`
  to report a 3xx response with its `location` instead of following it.
  `enqueueDownload` still sends a plain GET. The backend sets framing from
  the body. Headers with line breaks and caller-supplied `Content-Length`
  and `Transfer-Encoding` are rejected with `InvalidDownloadRequest`.
- A followed 303, or a 301 or 302 answering a POST, is sent as a GET without
  a body. Redirects to another origin drop `Cookie`, `Authorization`, and
  `Proxy-Authorization` and generate a new `Host` header.
- Repeated `set-cookie` response headers are joined with a newline instead
  of ", ", since a cookie's `Expires` date contains commas.

## 0.41.0

- Slot and selector dispatch to a nil receiver raises `NilReceiverDefect`
  instead of `ValueError`. With `--panics:on`, callers of these generated
  procs no longer check Nim's error flag after each call.
- Remove the unreachable nil check after each receiver conversion. Nim's
  checked conversion raises `ObjectConversionDefect` for a receiver of the
  wrong type, so Sigils no longer raises `ConversionError`.
- Share local and packed signal delivery across signal types. `emit` passes
  the argument tuple to one non-generic delivery proc without moving the
  call, and one subscription loop replaces six template expansions. Yoggy's
  stripped binary shrinks by about 45 KB.
- Replace the README's basic example with one where a `TypeA` signal updates
  a `TypeB` slot (#91).
- Define `-d:sigilsNilReceiverNoop` to return without dispatching when a slot
  or selector method receives a nil receiver. A selector invocation then
  stays unhandled.

## 0.40.1

- Verify the HTTPS server's DNS name or IP address on each stdlib HTTP
  connection, including redirect targets. Honor `SSL_CERT_FILE` and
  `SSL_CERT_DIR` for custom CA trust.

## 0.40.0

- Add `sigils/http`, queued streaming HTTP downloads with std/async
  (`httpAsync`, OpenSSL) and Chronos (`httpChronos`, BearSSL) backends behind
  one API. Select the backend with `-d:sigilsHttpBackend` when both features
  are enabled.
- Add `sigils/transports/selectorStream`: nonblocking TCP (IPv4 and IPv6) and
  Unix-domain streams on a selector scheduler, with bounded output, read
  pause and resume, flush-before-close, and deadlines.
- Add `SelectorIpcPeer` in `sigils/ipc/selectorPeer`, a bidirectional CBOR IPC
  peer over selector streams. The `ipc` feature no longer requires `chronos`;
  the Chronos peer API is unchanged when both features are enabled.

## 0.39.4

- Test Nim 2.4.2 on Ubuntu with GCC and `nim ic`.
- Require Thetos 0.10.1 so protocols with string sigil names compile on Nim 2.2.12.

## 0.39.3

- Update the optional Binny dependency to tolerate non-routine symbols that
  share the name of a native export.

## 0.39.2

- Update the optional Binny dependency to preserve imported types, callback
  parameters, and default arguments in generated native bindings.
- Resolve inherited signals on opaque Binny handles when connecting a slot.

## 0.39.0

- Add the optional `binny` feature. Native bindings project the Sigils
  protocol contracts published by each facade, including their signals.
  Expose a named implementation through a native factory with
  `exportProtocolImplementation`.

## 0.38.1

- Add `overrideProtocol` and `clearProtocolOverride` to select which named
  implementation future typed `withProtocol` calls install.

## 0.38.0

- Release delayed selector arguments after their timer callback completes.
- Share generated protocol method maps with Thetos by default. The minimum
  versions are Nim 2.2.12 and Thetos 0.9.0.
- Add `sig"name"` as the preferred sigil name literal and deprecate
  `sigName"name"` and `sn"name"`.
- Remove the compile-time check for patched Nim atomics on MSVC.

## 0.37.3

- Add queued and delayed protocol command sends with `sendLater` and
  `sendAfter` in `sigils/scheduledselectors`. Event-loop hosts can supply
  their own timer for `sendAfter`.
- Release each finite asyncdispatch timer registration when it fires so
  completed timers can release their captured arguments.

## 0.37.2

- Add `findFirstReply` and `findFirstSend` to return the first accepted
  reply together with its receiver. Add lazy `follow` and `responderChain`
  iterators for linked traversal.

## 0.37.1

- Accept closure iterators in HOM's `findFirst`, `collect`, `select`,
  and `sendEach`, including the selector-call macros for collections.
  Searches can stop at a match and let callers resume the iterator.

## 0.37.0

- Rename HOM's `sendEachLocal` and `collectEachLocal` to `sendEach` and
  `collectEach` to match the local dispatch convention of `collect` and
  `select`. The original names are deprecated aliases. Call `sendEach` as a
  statement to ignore the handled flags. It also accepts a variadic list of
  receivers. Use `sendEachTo` with ordinary selector-call syntax.
- Add an example of a Binny dynamic library that implements a Sigils protocol.
  A separate host sends selectors to a `DynamicAgent` created by the library.

## 0.36.0

- Add `sigils/hom` for local selector sends to collections and inline iterators.
  Collect replies, select matching receivers, and search flat collections or
  trees. Write selectors in call form with `collectSend`, `selectSend`, and
  `selectWhere`.
- Apply declared argument defaults when ordinary selector calls omit them.

## 0.35.1

- Prevent idle async-dispatch workers from waking themselves. Preserve async
  I/O and timers, wake workers promptly on shutdown, and process queued
  signals when draining is requested.

## 0.35.0

- Add keyed collection Sigils with targeted read-only order and item projections.
  Validate snapshot replacements before publication and keep all live projections
  coherent. Item projections use `Opt[T]` to distinguish a present nil ref from
  a missing key. Computed values and effects track the projections they read.

## 0.34.0

- Share cold selector/slot adapter errors and borrow local selector arguments,
  avoiding wrapper copies while preserving reusable packed invocations and the
  public `argsAs` value-copy contract.
- Own the Variant implementation in `sigils/svariant` and remove the external
  `variant` dependency. Preserve incremental-build type identities, procedure
  conversions, and ARC/ORC ownership. Keep per-type error text opt-in through
  `-d:variantDebugTypes`, including errors for nil variants.
- Evaluate `variantMatch` subjects once and fix procedure pragma removal when
  generating allowed conversions.
- Add a configurable selector/signal/RChan scaling benchmark and record Kosmo
  size measurements and rejected optimizations in
  `docs/selector-payload-review.md`.

## 0.33.0

- Share local signal fanout and actor dispatch across payload types while retaining
  the single-recipient fast path and existing ownership rules.
- Reduce selector constructor and invocation specialization; preserve slot
  `inline` and `noinline` pragmas and share cold exception construction.
- Add `ProtocolRequirement.valueType` for property discovery without parsing
  diagnostic text. Generated protocol signatures are omitted by default; opt into
  declaration-only signatures with `-d:sigilsPreserveProtocolSignatures`.
- Share RChan synchronization and ring bookkeeping across payload types and send
  modes, retaining typed swap/destruction adapters and reentrant cleanup.
- Correct the recvIso test to allow caller-side moved-from resets while verifying
  no payload sink/destruction during transfer and safe hook reentrancy.

## 0.32.1

- Accept doc comments inside protocol declarations and implementations, including
  protocols containing only documentation.
- Preserve protocol summaries in generated API documentation and demonstrate the
  comment placement in examples and tests.

## 0.32.0

- Use `std/atomics` for scheduler and delivery state so MSVC builds do not
  depend on the deprecated GCC-only `threading/atomics` implementation.
  Custom schedulers that access the exported atomic fields must import
  `std/atomics` and use its `mo*` memory-order names.

## 0.31.1

- Check refs inside sequences and arrays during runtime isolation, including
  nested generic records, tuples, and containers. Skip ref-free element types
  and perform runtime checks even when a generic sink passes compiler isolation.

## 0.31.0

- Add the ownership-safe fixed-ring `sigils/rchannels` module, including
  managed payload, overwrite, teardown, and concurrent producer/consumer tests.

- Unreleased - avoid redundant reactive reconnection bookkeeping and local selector initialization; duplicate non-final direct sink arguments into fresh storage, reject unavailable duplicate hooks before consuming, and preserve fanout and connection overrides
- Unreleased - preserve sink payload moves through signal tuples, direct slots, Variant extraction, and worker/proxy delivery; keep retained packed requests reusable and clone non-final fanout deliveries; preserve local receiver-bound closure environments when moving a source, and reject moving a receiver with attached closure environments
- Unreleased - instantiate JSON and CBOR codecs only for explicitly registered remote selectors, slots, and signals, keeping local protocol payloads independent of RPC serialization
- `v0.29.0` - add generic CBOR-RPC and reorganize the import-driven JSON-RPC interfaces under `sigils/rpcs`
- `v0.28.2` - support `sink` signal and slot payloads while exposing their underlying value type for connection checks, enabling single-owner payload handoffs
- `v0.28.1` - speed up emission to a sole direct local slot by borrowing its subscription for the call; retain endpoint liveness checks and the existing snapshots for actors, proxies, and fanout
- `v0.28.0` - fix threading and proxy lifetime bugs, actor collection races, self-unsubscription deadlocks, pool callback routing and reclamation, and exception recovery; add concurrency regression tests and rewrite the threading guide with a complete request/reply example
- `v0.28.0` - change queue admission: ordinary sends now let the FIFO grow to avoid request/reply deadlocks; capacity is no longer a hard limit for ordinary sends, while explicit `NonBlocking` scheduler sends still reject full queues
- `v0.28.0` - run Atlas-based CI on Linux with GCC and Clang, macOS with Clang, and Windows with GCC, with Chronos tests enabled on every job; measure idle CPU usage across the whole process and make pool concurrency checks independent of OS scheduling; keep endpoint diagnostic printing portable across native lock implementations
- `v0.28.0` - fix 32-bit asyncdispatch timer compilation, reject overflowing native timer intervals, work around skipped selector lookups in Nim 2.2.4, and remove native-integer overflow and timing assumptions from tests
- Unreleased - add generic per-scheduler wake callbacks plus an optional Siwin adapter for default, selector-, asyncdispatch-, and Chronos-backed application schedulers, allowing efficient `waitEvents`/`pollAll` integration
- Unreleased - reject implicit deep cloning of Agents, retain their identity for RC deliveries, and support explicit clone overloads for independently cloneable Agent types
- Unreleased - move transport-independent RPC routing and the main JSON-RPC interface into `sigils/rpcs`, add import-driven `jr*` transport modules, provide newline-delimited TCP wiring for local selector, selector helper, and Chronos helper schedulers, and add LSP-compatible Content-Length framing plus stdin/stdout support
- Unreleased - add generic CBOR-RPC routing under `sigils/rpcs`, with transport-neutral framing and I/O agents for local selectors, selector helper threads, Chronos helper threads, and custom transports; retain `sigils/ipc` compatibility names
- `v0.27.0` - restore type-aware Variant payload ownership; move single-recipient calls directly, recursively clone ARC/ORC thread fanout, retain references for local queues and Atomic ARC, and traverse subscription fanout once using an owned lookahead
- Unreleased - add the optional Chronos-backed Sigils thread with OS-dispatched wakeups and Chronos timers; add CBOR IPC over Chronos TCP, Unix sockets, and Windows named pipes with slots, signals, selectors, and protocol allowlists
- `v0.25.3` - add the protocol-level `setterStyle: nim` pragma for generating Nim-style `field=` property setters instead of `setField`
- `v0.25.2` - add `sigNameAsString` and `closures` package features plus `-d:sigils.sigNameAsString` and `-d:sigils.closures` aliases for the existing compile flags; selector closures now use the same closures flag; add `field`, `nilSafe`, and `checkNil` pragma support for receiver-bound protocol properties and named variants; support backticked protocol method names such as setters
- `v0.22.6` - add optional `-d:sigilsSigilNameString` compile flag to use plain `string` for `SigilName` instead of `StackString`
- `v0.22.5` - add protocol `slotFor` aliases for event slots whose implementation names differ from signal names
- `v0.22.4` - move protocol composition to body-level `includes`, including comma-separated protocol lists
- `v0.22.3` - add protocol signal-slot observation helpers, signal-name event slot matching, receiver-bound/named event implementations, and delegate event wiring
- `v0.22.2` - add opt-in protocol selector scoping with compile-time `SigilName` length diagnostics
- `v0.22.1` - allow protocol declarations to include descriptive `.signal.` and `.slot.` procs without affecting conformance
- `v0.19.0` - improve threadSelectors timer handling and io exhaustion; improve registry
- `v0.19.0` - refactor threading and proxy design! may break some code but simplifies proxies
- `v0.18.0` - breaking change: connect no longer supports proxies - use connectThreaded!
- `v0.12.1` - refine forward-declared slot support; add test `tests/tslotsFwdDecl.nim`, format touched files, and bump version.
- `v0.12.0` - support forward-declared slots: allow `{.slot.}` on body-less proc declarations (pre-declare slot types) by skipping wrapper generation for forward decls; adds `tests/tslotsFwdDecl.nim`. Also includes Nim 2.2 closure compatibility note.
- `v0.11.2` - change Sigil floats to use `near`
- `v0.11.1` - change Sigil impl to use internalSigil when using `{}`
- `v0.11.0` - added `Sigil[T]` reactive data type built ontop signals
- `v0.10.1` - fix Agent destruction with circular subscriptions
- `v0.10.0` - fix disconnect errors
- `v0.9.7` - add `disconnect` for slots (only for non-threaded agents currently)
