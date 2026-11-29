## Projects protocol contracts through a Binny native-library facade.
from ./selectors import Agent, DynamicAgent

when defined(features.sigils.binny) and defined(binnyNativeDynlibProducer):
  import std/macros
  import binny/native_dynlib/declarations

template protocolSignalSource*(T: typedesc): typedesc =
  ## Opaque native handles dispatch signals through the underlying agent.
  when T is Agent:
    T
  else:
    DynamicAgent

macro exportProtocols*(protocols: varargs[typed]): untyped =
  ## Emit these protocol contracts in the generated header for this module.
  when defined(features.sigils.binny) and defined(binnyNativeDynlibProducer):
    let names = newStmtList()
    for symbol in protocols:
      names.add symbol
    result = newCall(bindSym"nativeNim", newStmtList(newCall(ident"project", names)))
