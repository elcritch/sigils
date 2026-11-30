## Projects protocol contracts through a Binny native-library facade.
from ./selectors import ProtocolImplementation

when defined(features.sigils.binny) and defined(binnyNativeDynlibProducer):
  import std/macros
  import binny/native_dynlib/declarations

macro exportProtocolImplementation*(variant: typedesc,
    factory: proc(): ProtocolImplementation): untyped =
  ## Expose one named implementation through an exported native factory.
  when defined(features.sigils.binny) and defined(binnyNativeDynlibProducer):
    variant.expectKind nnkSym
    factory.expectKind nnkSym
    let
      name = ident(variant.strVal)
      exportedName = postfix(name, "*")
      make = newCall(ident(factory.strVal))
    let client = quote do:
      from sigils/selectors import ProtocolImplementation

      type `exportedName` = object

      proc init*(_: typedesc[`name`]): ProtocolImplementation =
        `make`
    result = newCall(bindSym"nativeNim", newStmtList(newCall(ident"client", client)))
