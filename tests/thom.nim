import std/unittest
import sigils/[hom, selectors]
import ./selectorPublicProtocolsFixture as fixture

type Item = ref object of DynamicAgent
  name: string
  active: bool
  children: seq[Item]

protocol ItemProtocol from Item:
  method itemName(self: Item): string =
    self.name

  method isActive(self: Item): bool =
    self.active

  method rename(self: Item, name: string) =
    self.name = name

  method label(self: Item, name: string, active: bool = true) =
    self.name = name
    self.active = active

  method peer(self: Item): Item =
    nil

  method childAt(self: Item, index: int = 0): Item =
    if index in 0 ..< self.children.len:
      self.children[index]
    else:
      nil

  method wrapName(self: Item, prefix: string = "(",
      suffix: string = ")"): string =
    prefix & self.name & suffix

  method scaledWidth(self: Item, scale: float32): float32 =
    self.name.len.float32 * scale

  method paddedWidth(self: Item, left, right: int16): int =
    self.name.len + int(left) + int(right)

protocol OptionalItemProtocol:
  method optionalLabel(): string {.optional.}

proc itemCursor(items: varargs[Item]): iterator(): Item {.closure.} =
  let members = @items
  result = iterator(): Item {.closure.} =
    for item in members:
      yield item

suite "higher-order local messages":
  test "first reply preserves receiver and stops after an accepted callback":
    let first = Item(name: "").withProto()
    let second = Item(name: "chosen").withProto()
    let third = Item(name: "later").withProto()
    var seen: seq[Item]
    proc query(item: Item): string =
      seen.add item
      item.name
    proc present(value: string): bool = value.len > 0
    let match = [first, second, third].findFirstReply(query, present)
    check match.isSome
    check match.get().receiver == second
    check match.get().reply == "chosen"
    check seen == @[first, second]
    let empty: seq[Item] = @[]
    check empty.findFirstReply(query, present).isNone
    let inlineMatch = [first, second].findFirstReply(
      proc(item: Item): string = item.name,
      proc(value: string): bool = value.len > 0,
    )
    check inlineMatch.get().receiver == second

  test "first reply callback searches inline iterators":
    let first = Item(name: "").withProto()
    let second = Item(name: "found").withProto()
    let firstAgent = DynamicAgent(first)
    first.setNextResponder(second)
    proc present(reply: string): bool {.inline.} = reply.len > 0
    let found = firstAgent.responderChain().findFirstReply(
      proc(receiver: DynamicAgent): string = receiver.itemName(),
      present,
    )
    check found.get().receiver == DynamicAgent(second)
    check found.get().reply == "found"

  test "first local reply skips unhandled sends and resumes closure cursors":
    let first = Item(name: "").withProto()
    let second = Item(name: "chosen").withProto()
    let third = Item(name: "later").withProto()
    let cursor = itemCursor(Item(), first, second, third)
    proc present(value: string): bool = value.len > 0
    let match = cursor.findFirstSend(itemName(), present)
    check match.isSome
    check match.get().receiver == second
    check match.get().reply == "chosen"
    check cursor() == third
    let viaChain = first.responderChain().findFirstSend(itemName(), present)
    check viaChain.isNone
    first.setNextResponder(second)
    proc nonempty(value: string): bool {.inline.} = value.len > 0
    let viaChain2 = first.responderChain().findFirstSend(itemName(), nonempty)
    check viaChain2.get().receiver == second
    check viaChain2.get().reply == "chosen"

  test "responder chain follows changes made after a yield":
    let first = Item(name: "first").withProto()
    let old = Item(name: "old").withProto()
    let replacement = Item(name: "replacement").withProto()
    first.setNextResponder(old)
    var visited: seq[DynamicAgent]
    for receiver in first.responderChain():
      visited.add receiver
      if receiver == first:
        first.setNextResponder(replacement)
    check visited == @[DynamicAgent(first), DynamicAgent(replacement)]
    check Item(nil).responderChain().findFirst(
      proc(receiver: DynamicAgent): bool = true).isNone

  test "follow reads the next link lazily":
    let first = Item()
    let second = Item()
    var nextCalls = 0
    proc next(node: Item): Item =
      inc nextCalls
      if node == first: second else: nil
    proc matches(node: Item): bool = node == first
    check first.follow(next).findFirst(matches).get() == first
    check nextCalls == 0
    var nodes: seq[Item]
    for node in first.follow(next):
      nodes.add node
    check nodes == @[first, second]
    check nextCalls == 2

  test "closure iterator search resumes after the first match":
    iterator numbers(): int {.closure.} =
      yield 1
      yield 2
      yield 3

    let cursor = numbers
    proc isEven(value: int): bool = value mod 2 == 0
    check cursor.findFirst(isEven) == Opt.some(2)
    check not cursor.finished()
    check cursor() == 3
    check cursor.findFirst(isEven).isNone
    check cursor.finished()
    check cursor.findFirst(isEven).isNone

  test "closure iterator selector searches resume and collect the remaining replies":
    let
      missing = Item()
      active = Item(name: "active", active: true).withProto()
      inactive = Item(name: "inactive").withProto()
      last = Item(name: "last").withProto()
      cursor = itemCursor(missing, active, inactive, nil, last)
    missing.setNextResponder(active)

    check cursor.findFirst(isActive(), ()) == Opt.some(active)
    proc namedInactive(name: string): bool = name == "inactive"
    check cursor.findFirst(itemName(), (), namedInactive) == Opt.some(inactive)
    check cursor.collect(itemName(), ()) == @[Opt.none(string), Opt.some("last")]
    check cursor.finished()
    check cursor.collect(itemName(), ()).len == 0

  test "closure iterator selection and collection accept selector call syntax":
    let
      active = Item(name: "active", active: true).withProto()
      inactive = Item(name: "inactive").withProto()
      parent = Item(children: @[active]).withProto()
      missing = Item()

    check itemCursor(missing, active, inactive).select(isActive(), ()) == @[active]
    check itemCursor(missing, active, inactive).selectSend(isActive()) == @[active]
    proc namedInactive(name: string): bool = name == "inactive"
    let selected = itemCursor(active, inactive).selectSend(itemName(), namedInactive)
    check selected == @[inactive]
    check itemCursor(missing, parent).selectWhere(childAt(), isActive()) == @[parent]
    check itemCursor(missing, active).collectSend(itemName()) ==
      @[Opt.none(string), Opt.some("active")]

  test "closure iterator commands dispatch before requesting the next receiver":
    let
      first = Item().withProto()
      last = Item().withProto()
      cursor = iterator(): Item {.closure.} =
        yield first
        check first.name == "streamed"
        yield nil
        yield last

    check cursor.sendEach(rename(), "streamed") == @[true, false, true]
    check cursor.finished()
    check last.name == "streamed"
    itemCursor(first, last).sendEachTo(label("changed"))
    check first.name == "changed"
    check last.active

  test "a nil closure iterator is empty":
    let cursor: iterator(): Item {.closure.} = nil
    check cursor.findFirst(isActive(), ()).isNone
    check cursor.collect(itemName(), ()).len == 0
    check cursor.select(isActive(), ()).len == 0
    check cursor.sendEach(rename(), "unused").len == 0

  test "an adoption predicate returns the first explicit adopter":
    let
      absent = Item()
      first = Item(name: "first").withProto()
      second = Item(name: "second").withProto()
    first.adopt(OptionalItemProtocol)
    second.adopt(OptionalItemProtocol)

    check absent.canConformTo(OptionalItemProtocol)
    let items = [Item(nil), absent, first, second]
    proc adopted(item: Item): bool = item.hasAdopted(OptionalItemProtocol)
    let found: Opt[Item] = items.findFirst(adopted)
    check found == Opt.some(first)
    check [Item(nil), absent].findFirst(adopted).isNone

  test "predicate search stops at a match and handles empty input":
    let items = [1, 2, 3, 4]
    var visited: seq[int]
    proc isEven(value: int): bool =
      visited.add value
      value mod 2 == 0

    check items.findFirst(isEven) == Opt.some(2)
    check visited == @[1, 2]
    visited.setLen(0)
    check items.findLast(isEven) == Opt.some(4)
    check visited == @[4]
    let empty: seq[int] = @[]
    check empty.findLast(isEven).isNone

  test "selector search skips false and unhandled replies without routing":
    let
      first = Item(active: true).withProto()
      last = Item(active: true).withProto()
      inactive = Item().withProto()
      missing = Item()
    missing.setNextResponder(first)
    let items = [missing, inactive, first, last, Item(nil)]
    check items.findFirst(isActive(), ()) == Opt.some(first)
    check items.findLast(isActive(), ()) == Opt.some(last)
    check [missing, inactive].findFirst(isActive(), ()).isNone
    check not compiles(items.findFirst(itemName(), ()))

  test "selector search tests handled replies including nil":
    let
      first = Item(name: "draft").withProto()
      last = Item(name: "published").withProto()
      missing = Item()
      items = [missing, first, last]
    proc published(name: string): bool = name == "published"
    proc noPeer(value: Item): bool = value.isNil
    check items.findFirst(itemName(), (), published) == Opt.some(last)
    check items.findLast(itemName(), (), published) == Opt.some(last)
    check items.findFirst(peer(), (), noPeer) == Opt.some(first)
    check [missing].findFirst(peer(), (), noPeer).isNone
    check items.select(itemName(), (), published) == @[last]
    check items.select(peer(), (), noPeer) == @[first, last]

  test "tree searches traverse from opposite ends and stop at a match":
    var visited, expanded: seq[int]
    proc childrenOf(node: int): seq[int] =
      expanded.add node
      case node
      of 1: @[2, 3]
      of 2: @[4]
      else: @[]
    proc matches(node: int): bool =
      visited.add node
      node in [3, 4]

    check 1.findFirst(childrenOf, matches) == Opt.some(4)
    check visited == @[1, 2, 4]
    check expanded == @[1, 2]
    check 1.findFirst(childrenOf, proc(node: int): bool = node == 1) ==
        Opt.some(1)
    check expanded == @[1, 2]

    expanded.setLen(0)
    visited.setLen(0)
    for node in 1.depthFirst(childrenOf):
      visited.add node
    check visited == @[1, 2, 4, 3]
    check expanded == visited

    expanded.setLen(0)
    visited.setLen(0)
    check 1.findLast(childrenOf, matches) == Opt.some(3)
    check visited == @[3]
    check expanded == @[1, 3]

    visited.setLen(0)
    for node in 1.depthFirst(childrenOf, reverse = true):
      visited.add node
    check visited == @[3, 4, 2, 1]

  test "tree selector search visits descendants of unhandled receivers":
    let
      target = Item(name: "target", active: true).withProto()
      group = Item(children: @[Item(nil), target])
      root = Item(children: @[group])
    group.setNextResponder(target)
    proc childrenOf(node: Item): seq[Item] = node.children
    proc matches(name: string): bool = name == "target"

    check root.findFirst(childrenOf, itemName(), (), matches) == Opt.some(target)
    check root.findFirst(childrenOf, isActive(), ()) == Opt.some(target)
    check root.findLast(childrenOf, itemName(), (), matches) == Opt.some(target)
    check root.findLast(childrenOf, isActive(), ()) == Opt.some(target)
    check root.findFirst(childrenOf, proc(node: Item): bool = false).isNone
    check root.findLast(childrenOf, proc(node: Item): bool = false).isNone
    check Item(nil).findLast(childrenOf, isActive(), ()).isNone

  test "tree iterators compose with collection sends and searches":
    let
      first = Item(name: "first", active: true).withProto()
      second = Item(name: "second").withProto()
      root = Item(children: @[first, second])
    proc childrenOf(node: Item): seq[Item] = node.children
    proc matches(name: string): bool = name == "second"

    check root.depthFirst(childrenOf).collect(itemName(), ()) ==
        @[Opt.none(string), Opt.some("first"), Opt.some("second")]
    check root.depthFirst(childrenOf).select(isActive(), ()) == @[first]
    check root.depthFirst(childrenOf).select(itemName(), (), matches) == @[second]
    check root.depthFirst(childrenOf).findFirst(isActive(), ()) == Opt.some(first)
    check root.depthFirst(childrenOf, reverse = true)
      .findFirst(itemName(), (), matches) == Opt.some(second)
    check root.depthFirst(childrenOf).collectSend(wrapName()) ==
        @[Opt.none(string), Opt.some("(first)"), Opt.some("(second)")]
    check root.depthFirst(childrenOf).selectSend(isActive()) == @[first]

  test "selector call syntax binds defaults and named arguments once":
    let
      first = Item(name: "first", active: true).withProto()
      second = Item(name: "second").withProto()
      items = [first, Item(), second]
    var evaluated = 0
    proc openBracket(): string =
      inc evaluated
      "["

    check items.collectSend(wrapName(suffix = "]", prefix = openBracket())) ==
        @[Opt.some("[first]"), Opt.none(string), Opt.some("[second]")]
    check evaluated == 1
    check first.wrapName(suffix = "]") == "(first]"
    check items.collectSend(wrapName(suffix = "]")) ==
        @[Opt.some("(first]"), Opt.none(string), Opt.some("(second]")]
    check items.selectSend(isActive()) == @[first]
    check items.selectSend(wrapName(), proc(value: string): bool =
      value == "(second)") == @[second]
    let renamed = items.collectSend(rename("updated"))
    check renamed[0].isSome
    check renamed[1].isNone
    check second.name == "updated"
    check not compiles(items.collectSend(wrapName(1)))
    check not compiles(items.selectSend(wrapName()))

  test "direct and captured selectors convert literals to the declared types":
    let item = Item(name: "abc").withProto()
    check item.scaledWidth(2) == 6'f32
    check [item].collectSend(scaledWidth(2)) == @[Opt.some(6'f32)]
    check item.paddedWidth(1, 2) == 6
    check [item].collectSend(paddedWidth(1, 2)) == @[Opt.some(6)]
    check not compiles(item.scaledWidth("2"))
    check not compiles([item].collectSend(scaledWidth("2")))

  test "call syntax supports module-qualified selectors":
    let view = fixture.PublicView(caption: "Caption").withProto()
    check [view].collectSend(fixture.currentCaption()) == @[Opt.some("Caption")]
    discard view.addMethod(fixture.surroundedCaption(),
        fixture.surroundStoredCaption)
    check fixture.surroundedCaption(view, suffix = "!") == "[Caption!"
    check [view].collectSend(fixture.surroundedCaption(suffix = "!")) ==
        @[Opt.some("[Caption!")]

  test "selectWhere keeps original receivers after two local sends":
    let
      active = Item(active: true).withProto()
      inactive = Item().withProto()
      forwarded = Item()
      first = Item(children: @[inactive, active]).withProto()
      second = Item(children: @[active, inactive]).withProto()
      missingPredicate = Item(children: @[inactive, forwarded]).withProto()
      nilReply = Item().withProto()
      missingProjection = Item()
      items = @[missingProjection, first, nilReply, missingPredicate, second]
      root = Item(children: items)
    forwarded.setNextResponder(active)
    missingProjection.setNextResponder(first)
    proc childrenOf(node: Item): seq[Item] = node.children
    var evaluated = 0
    proc chosenIndex(): int =
      inc evaluated
      1

    check items.selectWhere(childAt(index = chosenIndex()), isActive()) == @[first]
    check evaluated == 1
    check items.selectWhere(childAt(), isActive()) == @[second]
    check root.depthFirst(childrenOf).selectWhere(childAt(), isActive()) == @[second]
    check not compiles(items.selectWhere(itemName(), isActive()))
    check not compiles(items.selectWhere(childAt(), itemName()))

  test "collect and select preserve order, missing replies, and nil results":
    let
      first = Item(name: "first", active: true).withProto()
      second = Item(name: "second").withProto()
      missing = Item()
      items = @[first, missing, second, Item(nil)]
    check items.collect(itemName(), ()) ==
      @[Opt.some("first"), Opt.none(string), Opt.some("second"), Opt.none(string)]
    check items.select(isActive(), ()) == @[first]
    let peers = items.collect(peer(), ())
    check peers[0].isSome
    check peers[0].get().isNil
    check peers[1].isNone
    let empty: seq[Item] = @[]
    check empty.collect(itemName(), ()).len == 0
    check not compiles(items.select(itemName(), ()))
    check not compiles(items.collect(itemName(), 123))

  test "local dispatch does not walk the responder chain":
    let
      target = Item(name: "target", active: true).withProto()
      missing = Item()
    missing.setNextResponder(target)
    check missing.trySend(itemName()).get() == "target"
    check @[missing].collect(itemName(), ())[0].isNone
    check [missing].select(isActive(), ()).len == 0

  test "commands and paired arguments report handling":
    let
      first = Item().withProto()
      missing = Item()
      last = Item().withProto()
      items = @[first, missing, last]
    check items.sendEach(rename(), "same") == @[true, false, true]
    check items.collectEach(rename(), ["a", "b", "c"])[1].isNone
    check first.name == "a"
    check last.name == "c"
    expect ValueError:
      discard items.collectEach(rename(), ["unexpected"])
    check first.name == "a"
    items.sendEach(rename(), "applied")
    check first.name == "applied"
    check last.name == "applied"

  test "command call form accepts named arguments and defaults":
    let
      item = Item().withProto()
      items = [item, Item()]
    var evaluated = 0
    proc nextName(): string =
      inc evaluated
      "updated"

    items.sendEachTo(label(nextName()))
    check item.name == "updated"
    check item.active
    check evaluated == 1
    check items.sendEachTo(label(active = false, name = "assigned")) == @[true, false]
    check item.name == "assigned"
    check not item.active
    check not compiles(items.sendEachTo(itemName()))

  test "selector-first commands accept variadic receivers":
    let
      first = Item().withProto()
      last = Item().withProto()
      missing = DynamicAgent()
    check sendEach(label(), ("paired", false), first, missing, last) ==
      @[true, false, true]
    check first.name == "paired"
    check last.name == "paired"
    sendEach(rename(), "single", last)
    check last.name == "single"
    check sendEach(rename(), "unused").len == 0
    check not compiles(sendEach(rename(), "invalid", 5))

  test "command call form evaluates receivers before arguments":
    let items = [Item().withProto(), Item().withProto()]
    var index = 0
    proc receivers(): seq[Item] = @[items[index]]
    proc nextName(): string =
      inc index
      "first"

    receivers().sendEachTo(rename(nextName()))
    check items[0].name == "first"
    check items[1].name == ""
    check index == 1

  test "dispatch snapshots membership before calling handlers":
    let
      original = Item(name: "original").withProto()
      replacement = Item(name: "replacement").withProto()
    var items = @[Item(), original]
    items[0].setForwardInvocation(proc(self: DynamicAgent,
        call: var Invocation): bool =
      items[1] = replacement
      call.setResult("forwarded")
      true
    )
    check items.collect(itemName(), ()) ==
      @[Opt.some("forwarded"), Opt.some("original")]
    check items[1] == replacement

  test "paired dispatch snapshots arguments before calling handlers":
    let last = Item().withProto()
    var labels = @["first", "last"]
    let first = Item()
    first.setForwardInvocation(proc(self: DynamicAgent,
        call: var Invocation): bool =
      labels[1] = "replacement"
      call.setResult(())
      true
    )
    discard [first, last].collectEach(rename(), labels)
    check last.name == "last"

  test "exceptions stop later sends after earlier side effects":
    let first = Item(name: "before").withProto()
    let failing = Item()
    let last = Item(name: "before").withProto()
    failing.setForwardInvocation(proc(self: DynamicAgent,
        call: var Invocation): bool =
      raise newException(ValueError, "failed")
    )
    expect ValueError:
      discard @[first, failing, last].sendEach(rename(), "after")
    check first.name == "after"
    check last.name == "before"
