import std/[unittest, strutils, macros]
import sigils/selectors

type MetadataView = ref object of DynamicAgent
  title: string

protocol MetadataProperties {.selectorScope: protocol, setterStyle: nim.}:
  property title -> string
  method setCount*(value: int)
  method unrelated*(value: float)

protocol MetadataSlots from MetadataView:
  proc updateTitle*(view: MetadataView, value: string) {.slot, inline.} =
    # This implementation must never be embedded in protocol signatures.
    view.title = value & "PRIVATE_BODY_MARKER"

protocol MetadataContract:
  includes MetadataProperties, MetadataSlots
  method rowHeight*(row: int): float32 {.optional.}
  proc titleChanged*(view: MetadataView, value: string) {.signal.}

static:
  doAssert MetadataContract.requirements.len == 5
  doAssert MetadataContract.requirements[1].selector == toSigilName(
      "MetadataProperties.title=")
  doAssert MetadataContract.requirements[1].valueType == "string"
  doAssert not MetadataContract.requirements[^1].required
  doAssert MetadataContract.signals[0].name == toSigilName("titleChanged")
  doAssert MetadataContract.slots[0].name == toSigilName("updateTitle")

var runtimeParent = MetadataProperties
protocol MetadataSnapshot:
  includes runtimeParent
  method columnCount*(): int

protocol MetadataSizing:
  method titleLength*(): int

protocol DefaultSizing of MetadataSizing:
  method titleLength(view: MetadataView): int = view.title.len

protocol DoubleSizing of MetadataSizing:
  method titleLength(view: MetadataView): int = 2 * view.title.len

static:
  doAssert DefaultSizing.init().protocol.requirements ==
    DoubleSizing.init().protocol.requirements

var runtimeContract = MetadataSizing
protocol RuntimeSizing of runtimeContract:
  method titleLength(view: MetadataView): int = view.title.len

proc paddedSizing(padding: int): ProtocolImplementation =
  implement(MetadataSizing):
    method titleLength(view: MetadataView): int = view.title.len + padding

suite "compact protocol metadata":
  test "factory results own their mutable method and requirement lists":
    var first = DefaultSizing.init()
    first.methods[0].implementation = nil
    first.protocol.requirements[0].required = false
    let second = DefaultSizing.init()
    check not second.methods[0].implementation.isNil
    check second.protocol.requirements[0].required
    check DoubleSizing.init().protocol.requirements[0].required
    check MetadataSizing.requirements[0].required
    let view = MetadataView(title: "sample").withProtocol(DefaultSizing)
    check view.titleLength() == 6
    view.withProtocol(DoubleSizing)
    check view.titleLength() == 12

  test "receiver factories return independent observer lists":
    var first = MetadataView.proto()
    first.observers[0].connect = nil
    check not MetadataView.proto().observers[0].connect.isNil

  test "local implement blocks retain their own captures":
    let short = MetadataView(title: "a").withProtocol(paddedSizing(2))
    let long = MetadataView(title: "a").withProtocol(paddedSizing(9))
    check short.titleLength() == 3
    check long.titleLength() == 10

  test "a factory reads a runtime contract on each call":
    let first = RuntimeSizing.init()
    runtimeContract.requirements[0].required = false
    check first.protocol.requirements[0].required
    check not RuntimeSizing.init().protocol.requirements[0].required

  test "includes takes a snapshot of a runtime parent":
    runtimeParent = MetadataSlots
    check MetadataSnapshot.requirements.len == 5
    check MetadataSnapshot.slots.len == 0
    check MetadataSnapshot.hasRequirement(columnCount)

  test "property value types survive disabled signatures":
    check MetadataProperties.requirement(toSigilName(
        "MetadataProperties.title=")).get.valueType == "string"
    check MetadataProperties.requirement(toSigilName(
        "MetadataProperties.setCount")).get.valueType == "int"
    check MetadataProperties.requirement(toSigilName(
        "MetadataProperties.unrelated")).get.valueType == ""
    for item in MetadataProperties.requirements:
      check (item.signature.len > 0) == sigilsPreserveProtocolSignatures
  test "slot metadata contains no implementation body":
    for item in MetadataSlots.slots:
      check "PRIVATE_BODY_MARKER" notin item.signature
      check (item.signature.len > 0) == sigilsPreserveProtocolSignatures

macro checkInline(call: typed): untyped =
  let pragmas = call[0].getImpl()[4]
  var found = false
  for pragma in pragmas:
    if pragma.eqIdent("inline"):
      found = true
  doAssert found, "slot implementation must preserve inline"
  newStmtList()

checkInline updateTitle(MetadataView(), "")
