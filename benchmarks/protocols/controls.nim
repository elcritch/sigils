## Synthetic NimKit-style surface. Each family has one receiver-bound view,
## four contracts with partial implementations and a lifecycle signal group.
import std/[macros, strutils]
import sigils/[core, selectors]

const protocolGroups {.intdefine.} = 24

macro declareControls(): untyped =
  doAssert protocolGroups > 0
  result = newStmtList()
  var factory = "proc makeControl(index: int): DynamicAgent =\n  case index\n"
  for i in 0 ..< protocolGroups:
    let suffix = $i
    result.add parseStmt("""
type
  Control# = ref object of DynamicAgent
    xTag: int
    xTitle: string
    xHidden: bool
    xFrame: array[4, float32]
  MouseEvent#* = object
    x*, y*: int
    text*: string

protocol View# {.selectorScope: protocol, setterStyle: nim.} from Control#:
  property tag# -> int {.field: xTag.}
  property title# -> string {.field: xTitle.}
  property hidden# -> bool {.field: xHidden.}
  property frame# -> array[4, float32] {.field: xFrame.}
  method visible#*(self: Control#): bool = not self.xHidden
  method hitTest#*(self: Control#, x, y: int): bool = x >= 0 and y >= 0

protocol Lifecycle#:
  proc willMove#*(view: DynamicAgent, parent: DynamicAgent) {.signal.}
  proc didMove#*(view: DynamicAgent) {.signal.}
  proc didAdd#*(view: DynamicAgent, child: DynamicAgent) {.signal.}
  proc didRemove#*(view: DynamicAgent, child: DynamicAgent) {.signal.}
  proc needsLayout#*(view: DynamicAgent) {.signal.}
  proc selectionChanged#*(view: DynamicAgent, row: int) {.signal.}

protocol Responder#:
  method mouseDown#*(event: MouseEvent#): bool {.optional.}
  method mouseUp#*(event: MouseEvent#): bool {.optional.}
  method mouseDragged#*(event: MouseEvent#): bool {.optional.}
  method mouseEntered#*(event: MouseEvent#): bool {.optional.}
  method mouseExited#*(event: MouseEvent#): bool {.optional.}
  method mouseMoved#*(event: MouseEvent#): bool {.optional.}

protocol Events# of Responder#:
  method mouseDown#(self: Control#, event: MouseEvent#): bool =
    self.xTag == event.x
  method mouseUp#(self: Control#, event: MouseEvent#): bool =
    self.xTag == event.y

protocol DataSource# {.selectorScope: protocol.}:
  method rows#*(): int
  method valueAt#*(row, column: int): string
  method rowHeight#*(row: int): float32 {.optional.}
  method columnTitle#*(column: int): string {.optional.}
  method canEdit#*(row, column: int): bool {.optional.}
  method selectedRows#*(): seq[int] {.optional.}

protocol Rows# of DataSource#:
  method rows#(self: Control#): int = self.xTag
  method valueAt#(self: Control#, row, column: int): string = self.xTitle

protocol Delegate# {.selectorScope: protocol.}:
  method shouldSelect#*(row: int): bool {.optional.}
  method didSelect#*(row: int) {.optional.}
  method willDisplay#*(row: int, value: string) {.optional.}
  method shouldResize#*(width: float32): bool {.optional.}
  method didResize#*(width: float32) {.optional.}
  method didScroll#*(dx, dy: float32) {.optional.}

protocol Selection# of Delegate#:
  method shouldSelect#(self: Control#, row: int): bool = row >= 0

protocol Accessibility#:
  method label#*(): string
  method helpText#*(): string {.optional.}
  method enabled#*(): bool {.optional.}
  method children#*(): seq[DynamicAgent] {.optional.}
  method performAction#*(action: string): bool {.optional.}
  method actions#*(): seq[string] {.optional.}

protocol Labels# of Accessibility#:
  method label#(self: Control#): string = self.xTitle
  method enabled#(self: Control#): bool = not self.xHidden
""".replace("#", suffix))
    factory.add """
  of #:
    result = Control#(xTag: #).withProto().withProtocol(Events#)
      .withProtocol(Rows#).withProtocol(Selection#).withProtocol(Labels#)
""".replace("#", suffix)
  result.add parseStmt(factory & "  else: discard\n")

declareControls()

proc newControl*(index: int): DynamicAgent =
  makeControl(index)

proc controlCount*(): int =
  protocolGroups
