# Selectors

Selectors are Sigils' dynamic dispatch layer. Use signals when you want to broadcast that something happened. Use selectors when you want to ask one object to perform named behavior and optionally return a value.

They are useful for delegate APIs, command routing, responder chains, hit testing, validation, parsing policies, and small runtime overrides.

## Basic Use

Import `sigils` or `sigils/selectors`, then define objects that inherit from `DynamicAgent`.

```nim
import std/[options, strutils]
import sigils/selectors

type
  TextField = ref object of DynamicAgent
    text: string

  TextController = ref object of DynamicAgent
    parsed: int
```

Declare a selector with a method that has no receiver. This creates a typed selector value and a direct-send helper.

```nim
method parseInteger(text: string): int {.selector.}
```

Implement selector behavior with a receiver. The implementation does not have to use the same Nim proc name as the selector. You bind it to a selector at runtime.

```nim
method parseField(self: TextField, text: string): int {.selector.} =
  parseInt(text)

let field = TextField(text: "21")

discard field.addMethod(parseInteger, parseField)

doAssert field.respondsTo(parseInteger)
doAssert field.perform(parseInteger, field.text).get() == 21
doAssert field.parseInteger(field.text) == 21
```

`perform` returns an `Option[R]`. The direct-send form, such as `field.parseInteger("21")`, is for required sends and raises `UnhandledSelectorError` if no object handles the selector.

## Optional Sends

Use optional sends when it is valid for no object to handle the selector.

```nim
let value = field.trySend(parseInteger, "34")
if value.isSome:
  echo value.get()

if field.sendIfHandled(parseInteger, "55"):
  echo "parsed"
```

The local variants, `performLocal`, `trySendLocal`, and `sendLocalIfHandled`, do not walk the responder chain. They still honor local method resolution and local forwarding hooks.

## Responder Chains

Selectors can walk from one object to the next until a responder handles the invocation.

```nim
method parseController(self: TextController, text: string): int {.selector.} =
  self.parsed = parseInt(text)
  self.parsed

let
  field = TextField(text: "13")
  controller = TextController()

field.setNextResponder(controller)
discard controller.addMethod(parseInteger, parseController)

doAssert field.respondsTo(parseInteger)
doAssert field.parseInteger(field.text) == 13
doAssert controller.parsed == 13
```

This is the shape you want for UI-style behavior such as "can this command be performed?" A button can ask its view, window, and controller in order, and the first object with an answer handles it.

## Installing and Replacing Methods

`DynamicAgent` stores methods per selector.

```nim
discard field.addMethod(parseInteger, parseField)

let old = field.replaceMethod(parseInteger, parseField)
discard field.removeMethod(parseInteger)
```

Use `addMethod` when installing should fail if the object already has a local handler. Use `replaceMethod` when overriding is intentional. `removeMethod` removes all local methods for that selector.

With `-d:sigilsClosures`, you can install a closure directly when behavior needs captured runtime state.

```nim
let bonus = 10
let old = field.replaceMethod(parseInteger) do(self: TextField, text: string) -> int:
  parseInt(text) + bonus
```

You can also install batches:

```nim
discard field.replaceMethods([
  parseInteger => parseField,
])
```

Closure methods work in batches too:

```nim
let minimum = 4
discard controller.replaceMethods(TextFieldDelegate, [
  selectorMethod(validateText) do(self: TextController, text: string) -> bool:
    text.strip.len >= minimum,
])
```

## Protocols

Protocols group selectors into runtime contracts. Required selectors must be handled before an object can adopt the protocol. Optional selectors are recorded but do not block adoption.

```nim
protocol TextFieldDelegate:
  ## Validates text and receives optional commit notifications.
  method validateText(text: string): bool ## Returns whether the proposed text is valid.
  method textDidCommit(text: string) {.optional.}

method validateRequired(self: TextController, text: string): bool {.selector.} =
  text.strip.len > 0

method controllerCommit(self: TextController, text: string) {.selector.} =
  discard

let controller = TextController()

discard controller.replaceMethods(TextFieldDelegate, [
  validateText => validateRequired,
  textDidCommit => controllerCommit,
])

doAssert controller.hasAdopted(TextFieldDelegate)
doAssert controller.validateText("value")
```

Place protocol summaries as `##` comments at the start of the block. Put proc and method
doc comments after their signatures; formatters may wrap them onto following lines.

Protocols support inheritance:

```nim
protocol StrictTextFieldDelegate:
  ## Extends text validation with a required selection range.
  includes TextFieldDelegate

  method selectionRange(): string
```

Sigils builds the protocol descriptor at compile time when all included
protocols are constants. You can inspect its requirements, signals and slots
in a `static` block. If an included protocol is a runtime value, the
descriptor takes a snapshot when the declaration runs.

Protocols also support property declarations. A property creates getter and
setter selectors. It provides no storage by itself.

```nim
protocol TitledView:
  property title -> string
```

That declares `title` and `setTitle`.

To generate a Nim-style `title=` setter instead, set the protocol's
`setterStyle` pragma to `nim`:

```nim
protocol TitledView {.setterStyle: nim.}:
  property title -> string
```

This declares `title` and `title=`, with the runtime selector name `"title="`.
Once the protocol implementation is installed, normal assignment syntax calls
the selector:

```nim
view.title = "new title"
```

Without the pragma, properties continue to use the `setTitle` form. The
explicit `{.setterStyle: prefixed.}` spelling is also accepted.

In a receiver-bound protocol implementation, you can satisfy the property with normal selector methods:

```nim
protocol CaptionedViewProtocol from View:
  property caption -> string

  method caption(self: View): string =
    self.name

  method setCaption(self: View, value: string) =
    self.name = value
```

For direct field-backed properties, `field` can generate those methods:

```nim
protocol CaptionedViewProtocol from View:
  property caption -> string {.field: name.}
```

That expands to the same getter/setter shape: `caption(self: View): string` returns `self.name`, and `setCaption(self: View, value: string)` assigns `self.name = value`.

For nullable field paths, add a nil policy:

```nim
protocol ChildNameProtocol from View:
  property safeChildName -> string {.field: child.name, nilSafe.}
  property checkedChildName -> string {.field: child.name, checkNil.}
```

`nilSafe` makes getters return `default(T)` and setters do nothing when a checked path prefix is nil. `checkNil` raises `NilAccessDefect` instead. Nil policies are only valid with `field`, and only one policy can be used on a property.

If a protocol should use protocol-qualified runtime selector names, opt in with `selectorScope: protocol`.

```nim
protocol ListViewDataSource {.selectorScope: protocol.}:
  method numberOfRows(listView: ListView): int {.optional.}
  method objectValueForRow(listView: ListView, row: int): string {.optional.}
```

The Nim selector symbols stay short (`numberOfRows`, `objectValueForRow`), but their runtime `SigilName` values are prefixed with the protocol name:

```nim
doAssert selectorName(numberOfRows) ==
  sig"ListViewDataSource.numberOfRows"
```

Selector scope affects the runtime name. The Nim helper is still `numberOfRows`, and `ListViewDataSource.numberOfRows` is the runtime key. If two imported modules export the same short selector helper, use normal Nim module qualification to choose between them.

`SigilName` uses Nim's `string` by default. With the `sigNameAsStackString` feature, the entire scoped name must fit in 48 bytes, including the protocol name and the separating dot.

Protocols may also list signals and slots that belong to the same conceptual surface. Protocol signals are generated as normal Sigils signals and recorded in `protocol.signals`. Explicit protocol slots are recorded in `protocol.slots` and can be checked with `checkProtocolSlots(Receiver, Protocol)` or `requireProtocolSlots(Receiver, Protocol)`. Neither signals nor slots affect `canConformTo` or `adopt`.

The first signal parameter is still the signal source type. Receiverless slot declarations describe the slot payload. A `protocol ... from Receiver` may use normal receiver-first slot implementations.

```nim
protocol WindowLifecycle:
  method windowShouldClose(): bool {.optional.}
  proc windowWillClose(window: Window) {.signal.}
  proc rememberClose() {.slot.}

checkProtocolSlots(WindowController, WindowLifecycle)
```

For event protocols, a signal declaration is enough. `connectProtocol` tries to connect every protocol signal to an observer slot with the same name and compatible payload type. Missing observer slots are ignored, which makes partial observers cheap.

```nim
protocol ListViewEvents:
  proc selectionDidChange(listView: ListView, sender: DynamicAgent) {.signal.}

protocol ListControllerEvents from ListController:
  includes ListViewEvents

  proc selectionDidChange(controller: ListController, sender: DynamicAgent) {.slot.} =
    controller.updatePreview()

let controller = ListController().withProto()
connectProtocol(listView, controller, ListViewEvents)
emit listView.selectionDidChange(controller)
```

Use `slotFor` when the slot implementation needs a different Nim name from the event:

```nim
protocol ViewLayoutInputSlots from View:
  includes ViewLayoutInputEvents

  proc markLayoutInputDirty(
      view: View, reason: LayoutInvalidationReason
  ) {.slotFor: layoutInputChanged.} =
    view.xLayoutDirty.incl reason
```

That connects `layoutInputChanged` to `markLayoutInputDirty` while keeping the public event name unchanged. `slotFor` implies a slot, so `{.slot.}` is not required on the same proc.

A receiver-bound `from Receiver` protocol implementation with body-level `includes`, or a named `protocol Variant of Events` implementation, may provide event slots. Those slot names are checked at compile time against the base protocol's signals, and their payload types must match.

`observeProtocol` is the same operation with observer-first argument order, which is useful for small GUI wrappers:

```nim
controller.observeProtocol(listView, ListViewEvents)
controller.unobserveProtocol(listView, ListViewEvents)
```

`disconnectProtocol` and `unobserveProtocol` remove the matching protocol subscriptions.

For delegate-style APIs, keep behavior selectors and observation events as separate protocols. `setProtocolDelegate` updates a `DynamicAgent` delegate field, adopts the behavior protocol on the new delegate, disconnects the old delegate's registered event observer, and connects the new one.

```nim
protocol ListViewDelegate:
  method shouldSelectRow(listView: ListView, row: int): bool {.optional.}

if listView.setProtocolDelegate(
  listView.xDelegate,
  controller,
  ListViewDelegate,
  ListViewEvents,
):
  listView.reloadData()
```

The erased-delegate path uses event observers registered by receiver-bound protocols installed with `withProto`, or named event implementations installed with `withProtocol`. Direct `connectProtocol(source, observer, SomeEvents)` still works when the observer's concrete slot type is visible at the call site.

### Exporting protocols through a native library

Enable the optional `binny` feature to project protocol contracts into native
bindings. The producer modules listed in Binny's `bindingModules` config
control which contracts each generated facade exposes through Nim's public
interface.

```nim
import ./windowprotocols

export windowprotocols.WindowLifecycle
```

The consumer imports the generated facade for the protocol, its selectors, and
its signals. Signals keep their declared source type, including when the
generated binding uses an opaque handle. `connect` and `disconnect` accept
agents and opaque handles to agents. Receiver-bound declarations provide the
same contract to consumers, with selector and slot
implementations supplied by the producer. Consumers can also implement that
contract on their own agent types. For a receiver installed with `withProto`,
`connectProtocol` and `disconnectProtocol` use the observer bindings installed by
the producer. Pass an agent or an opaque handle with a shared agent base so
that the generated bindings can upcast it.

For a client that only calls selectors, import `sigils/selectors` and the
generated facade. The bindings import `sigils/selectors` for their declarations.
Import `sigils/core` in clients that use `emit` or define slots with `{.slot.}`.
This keeps the signal delivery and actor code out of selector-only clients.

Use normal Nim exports to decide which protocol names a facade publishes. Each
exported descriptor exposes its complete contract, including selectors and
signals. Exclude the descriptor itself to keep that contract private. Inherited
contracts and signature types stay available to the generated declaration,
even when the facade keeps their names private. Use Binny's `typeImports` for
shared types declared in a module that the consumer imports.
[Runnable native library example](https://github.com/elcritch/sigils/tree/main/examples/protocol_dynlib)

To expose one named implementation, select a native factory returning
`ProtocolImplementation` in Binny's `includeProcs` and project that factory
from the facade. Share `ProtocolImplementation` from `sigils/selectors` through
Binny's `typeImports`.

```nim
exportProtocolImplementation(DefaultWindowLifecycle, defaultWindowImplementation)
```

Consumers can pass `DefaultWindowLifecycle` to `withProtocol` to install the
implementation supplied by the library.

## Default Implementations

You can package a reusable protocol implementation and install it later.

```nim
protocol DefaultTextField of TextFieldDelegate:
  ## Validates nonblank text and records committed values.
  method validateText(self: TextController, text: string): bool =
    text.strip.len > 0

  method textDidCommit(self: TextController, text: string) =
    discard

let controller = TextController().withProtocol(DefaultTextField)

doAssert controller.hasAdopted(TextFieldDelegate)
```

Applications can replace a named implementation before library code calls
`withProtocol`. Both variants must refer to the same immutable protocol
binding, which can be named through `let` aliases. The replacement must
accept the same receivers.

```nim
protocol AppTextField of TextFieldDelegate:
  method validateText(self: TextController, text: string): bool =
    text.strip.len >= 3

overrideProtocol(DefaultTextField, AppTextField)
let controller = TextController().withProtocol(DefaultTextField)
doAssert controller.validateText("hello")
clearProtocolOverride(DefaultTextField)
```

The override is process-wide and applies to future typed `withProtocol` calls
for that variant. Installed receivers keep their methods and observer
bindings. Each call selects a variant once and installs it directly. Libraries
can expose a variant to their callers with an exported type alias such as
`type TextFieldImplementation* = DefaultTextField`.

Named implementations can also bind a receiver with `from`. This enables
field-backed properties while preserving the reusable implementation variant:

```nim
protocol DefaultTitledView of TitledView from View:
  property title -> string {.field: name.}
```

The generated `title` and `setTitle` methods receive `self: View`. Other
methods and slots in the variant must use the same receiver type.

For a protocol that uses Nim-style setters, repeat the pragma on a named
variant when it generates field-backed property methods:

```nim
protocol NimTitled {.setterStyle: nim.}:
  property title -> string

protocol NimTitledView {.setterStyle: nim.} of NimTitled from View:
  property title -> string {.field: name.}
```

For a default protocol attached to a receiver type, use `from` and then construct with `withProto` or `newProto`.

```nim
protocol ControllerInfo from TextController:
  method controllerLabel(self: TextController): string =
    $self.parsed

let controller = TextController().withProto()
doAssert controller.controllerLabel() == "0"
```

Protocol methods may use backticked operator names, including Nim setters:

```nim
protocol ToggleInfo from Toggle:
  method `enabled=`(self: Toggle, value: bool) =
    self.isEnabled = value

let toggle = Toggle().withProto()
toggle.enabled = true
```

## Wrapping Behavior

`pushMethod` adds a reversible wrapper around the current local method. This is useful for temporary overrides, logging, normalization, and tests.

```nim
proc trimBeforeValidation(
  self: DynamicAgent,
  invocation: var Invocation,
  next: DynamicMethod,
) =
  if next.isNil:
    return

  let text = invocation.argsAs(string).strip
  var normalized = initInvocation(invocation.selector, text)

  next(self, normalized)
  if normalized.handled:
    invocation.setResult(normalized.resultAs(bool))

method validateDigitsOnly(self: TextField, text: string): bool {.selector.} =
  text.len > 0 and text.allCharsInSet({'0' .. '9'})

discard field.replaceMethod(validateText, validateDigitsOnly)

let token = field.pushMethod(validateText, trimBeforeValidation)
doAssert field.validateText(" 42 ")
discard token.popMethod()
```

The wrapper receives the previous method as `next`. `popMethod` only restores the stack if the token still points at the current top wrapper.

With `-d:sigilsClosures`, a temporary override that does not need `next` can push a closure method directly.

```nim
let token = field.pushMethod(parseInteger) do(self: TextField, text: string) -> int:
  parseInt(text) + bonus

discard token.popMethod()
```

## Forwarding Hooks

For advanced dynamic behavior, a `DynamicAgent` can resolve or forward unhandled selectors:

- `setResolveMethod` can lazily install a method before dispatch continues.
- `setForwardingTarget` can choose another object for a selector.
- `setForwardInvocation` can handle the final invocation directly.

Prefer a normal method or responder chain first. Use forwarding hooks when the target really is dynamic.

## How They Work

Use `sig"valueChanged"` for a literal `SigilName` and `toSigilName(name)` for a
runtime string. Generated selectors are constants. If a `gcsafe` procedure
uses a manually defined module-level selector with a fixed name, declare it as
a constant too, for example `const count = selector[tuple[], int]("count")`.

A `Selector[A, R]` is a typed wrapper around a runtime `SigilName`. The `{.selector.}` macro turns an empty method declaration into a selector value plus a direct-send helper. When the method has a body, the macro wraps it as a `DynamicMethod` that unpacks invocation arguments and packs the result. With `-d:sigilsClosures`, closure installs use the same wrapper path, but store the user's closure in the generated `DynamicMethod` environment.

Sending a selector builds an `Invocation` with packed params. Dispatch tries the local method stack, optional lazy resolution, a forwarding target, the next responder, and finally `forwardInvocation`. Required sends raise `UnhandledSelectorError` when nothing handles the invocation. Optional sends return `Option[R]` or a handled `bool`.

## Scheduled Selector Sends

Import `sigils/scheduledselectors` to queue command selectors on the current
Sigils scheduler. Install and service that scheduler on the receiver's thread.
`sendLater` runs when its queue is polled, while `sendAfter` uses a one-shot
timer on a timer-capable scheduler such as `AsyncSigilThread` or a Chronos
scheduler. Hosts with their own event loop can pass a `scheduleTimer` proc as
the last argument, including when they use the default Sigils scheduler. The
proc arms a one-shot callback on the current thread and returns a proc that
cancels it. The host owns the timer and delivers the callback on that thread
after the requested delay and after registration returns. The cancellation proc
must be `gcsafe` and runs on the scheduling thread.
These operations use the current thread's scheduler and do not support
`SigilThreadPool`. Use actor proxies for work on another thread.

```nim
import std/times
import sigils/[scheduledselectors, threadAsyncs]

startLocalThreadDispatch()
view.sendLater(updateStatus("Ready"))
let pending = view.sendAfter(initDuration(seconds = 1), updateStatus("Done"))
pending.cancel() # optional, on the scheduler's thread
```

An event-loop host can pass its own `SelectorTimerScheduler` directly.

```nim
let pending = view.sendAfter(
  initDuration(seconds = 1), updateStatus("Done"), scheduleTimer = armUiTimer
)
```

Selector arguments are captured when the send is scheduled. Dispatch uses the
normal routed selector send. Scheduled work does not keep the receiver alive;
if the receiver is destroyed before delivery, the send is skipped. The call
forms accept command selectors with no return value. Explicitly typed selector
values can be passed to `enqueueSelector` and `scheduleSelector`.
`sendAfter` returns a cancellation handle. An uncancelled send runs even if
the caller drops the handle. Cancellation and scheduling happen on the same
thread as the scheduler. Dispatch errors follow the scheduler's error behavior
or propagate through the custom host timer callback.

## Sending to Collections

Import `sigils/hom` for synchronous local sends to multiple agents. The
operations accept a typed selector and the same packed argument shape as
`performLocal`. For example, `items.collect(currentCaption(), ())`
returns a `seq[Opt[string]]` with one entry per receiver.

- `collect(items, selector, args)` preserves the order and position of
  all replies. An unhandled send, including a nil receiver, produces `none`.
  A handled nil result remains `some(nil)`.
- `select(items, predicate, args)` returns receivers whose Boolean
  selector answers true. Pass a fourth argument to test the reply of any
  selector, as in `items.select(currentCaption(), (), isHeading)`.
  Unhandled sends are omitted.
- `sendEach(items, command, args)` returns one handled flag per receiver
  for commands with an empty-tuple result. You can call it as a statement
  when you only need the side effects.
- `collectEach(items, selector, arguments)` sends the corresponding
  argument to each receiver. Unequal lengths raise `ValueError` before sending.
  Pass a single receiver to send it every argument in order.

Use `sendEachTo` to pass an ordinary selector call. With `sendEach`, you can
list the receivers individually after the selector and its packed arguments.

```nim
items.sendEachTo(setTitle("Draft", true))
sendEach(setTitle(), ("Draft", true), first, second)
```

For flat collections, these operations snapshot membership before the first
send so a handler can safely change the original collection. Sends execute in
order on the caller's thread and honor local resolution and forwarding hooks.
The responder chain is skipped. Exceptions propagate immediately
and earlier side effects remain. The common argument is passed to each send,
and reference-bearing arguments and receivers retain normal Nim aliasing.

Use `collectSend` and `selectSend` to write the selector in its ordinary
call form. They bind positional arguments, named arguments, and defaults
before traversal and use the same local dispatch as `collect` and `select`.

```nim
let labels = views.collectSend(accessibilityLabel())
let accessible = views.selectSend(isAccessibilityElement())
let named = views.selectSend(accessibilityLabel(),
  proc(label: string): bool = label == "Save")
```

The call form uses a declared selector, optionally qualified by its module.
For example, `texts.collectSend(surround(suffix = "]"))` binds the named
argument and uses the declared default for `prefix`. The explicit forms
accept selector values chosen at runtime. All forms work with flat inputs
and inline iterators.

`selectWhere` takes two selector calls. The first returns a `DynamicAgent`
or a subtype, and the second asks that agent a Boolean question. It keeps
the original receiver when the second send answers true.

```nim
let matches = employees.selectWhere(employeeName(), hasPrefix(prefix = "J"))
```

Both sends use local dispatch. Nil projections and unhandled sends are
skipped. Use `selectSend` with a reply predicate to test a value such as a
plain string.

### Finding One Match

`findFirst` and `findLast` from `sigils/hom` return an `Opt[T]`
of the collection's element type. For arrays and sequences, they snapshot
membership before testing. `findFirst` searches from the start and `findLast`
searches from the end. Both stop testing at a match.

```nim
let delegate = controllers.findFirst(proc(controller: TextController): bool =
  controller.hasAdopted(TextFieldDelegate))
let validator = controllers.findFirst(validateText(), "draft")
let placeholder = controllers.findFirst(placeholderText(), (),
  proc(text: string): bool = text.len > 0)
```

The first example tests each element directly. The others send a selector
locally and test its reply. A Boolean selector can supply the test on its own.
For other result types, pass a predicate on the reply. Unhandled selectors are
skipped. An empty input or a search with no match returns `none`.

`root.findFirst(childrenOf, predicate)` searches a tree in depth-first
pre-order, beginning at `root` and visiting siblings in the order returned by
`childrenOf`. Supply a proc that returns a `seq` of direct children. The
search asks for a node's children only after the node fails the test, and it
skips nil ref nodes. The child relation must be acyclic.

`root.findLast(childrenOf, predicate)` walks the exact reverse order. It
visits the last child's subtree first and tests each parent after its children.
Both methods stop at a match and support a Boolean selector or a selector with
a predicate on its reply. An unhandled send skips the node as a match.

Use `for node in root.depthFirst(childrenOf)` to reuse the traversal in other
operations. In forward order, breaking the loop also skips expanding the
current node. Pass `reverse = true` to iterate in the order used by `findLast`.

`findFirst`, `collect`, and `select` also accept an inline iterator
directly. Each operation processes a receiver as the iterator yields it.

```nim
let labels = root.depthFirst(childrenOf).collect(accessibilityLabel(), ())
let accessible = root.depthFirst(childrenOf).select(isAccessibilityElement(), ())
```

When using an inline iterator directly, its traversal determines when members are
read. For `depthFirst`, sends in forward order happen before the iterator asks
for that node's children.

### Closure Iterators

Use `findFirstReply` when both the matching receiver and its reply are needed.
The callback receives each receiver, so it can compute receiver-specific arguments
and use the normal routed selector call.

```nim
let match = candidates.findFirstReply(
  proc(view: View): string =
    view.toolTipAtPoint(view.pointFromView(contentPoint, content)),
  proc(text: string): bool = text.len > 0,
)
```

The result is an `Opt[ReplyMatch[View, string]]` with `receiver` and `reply`
fields. `findFirstSend(toolTipAtPoint(point), predicate)` captures a selector
call with shared arguments and skips unhandled local sends. Both forms stop at
the first accepted reply. With an inline iterator, the reply predicate may be
a regular proc or a closure. Use `view.responderChain()` for a live traversal
that reads the next responder after each yield. The chain must be acyclic.
For other ref-linked structures, `first.follow(next)` yields each node and
calls `next(node)` when iteration resumes. A nil node ends traversal.

Pass a zero-argument closure iterator as a value to `findFirst`, `collect`,
`select`, or `sendEach`. The selector-call forms `collectSend`, `selectSend`,
`selectWhere`, and `sendEachTo` accept it too.

```nim
iterator candidates(): View {.closure.} =
  for view in views:
    yield view

let cursor = candidates
let firstAccessible = cursor.findFirst(isAccessibilityElement(), ())
let remainingLabels = cursor.collectSend(accessibilityLabel())
```

`findFirst` advances through the first match. The next operation on the
same iterator starts after that match. The collection operations consume the
rest of the iterator, processing each yield before requesting the next one.
A nil or exhausted iterator is treated as empty.
These overloads accept value-yielding closure iterators. Iterator aliases share
their cursor. If a predicate raises, the cursor can resume after the current
yield. A suspended iterator's `defer` can remain pending if it is abandoned.
