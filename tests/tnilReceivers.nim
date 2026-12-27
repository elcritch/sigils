import std/unittest

import sigils/protocol
import sigils/slots
import sigils/selectors

type
  Receiver = ref object of DynamicAgent
    value: int

proc setValue(self: Receiver, value: int) {.slot.} =
  self.value = value

proc addValue(self: Receiver, value: int): int =
  self.value + value

protocol ReceiverProtocol from Receiver:
  method readValue(self: Receiver): int = self.value

suite "nil receivers":
  test "generated protocol methods check the receiver before dispatch":
    let binding = Receiver.proto().methods[0]
    var invocation = initInvocation(binding.selector, ())
    when sigilsNilReceiverNoop:
      binding.implementation(nil, invocation)
      check not invocation.handled
    else:
      expect NilReceiverDefect:
        binding.implementation(nil, invocation)
    expect ObjectConversionDefect:
      binding.implementation(DynamicAgent(), invocation)

  test "slot dispatch to a nil receiver":
    let slot = Receiver.setValue()
    when sigilsNilReceiverNoop:
      slot(nil, rpcPack((1, )))
    else:
      expect NilReceiverDefect:
        slot(nil, rpcPack((1, )))

  test "dynamic method dispatch to a nil receiver":
    let dynamicMethod = toDynamicMethod(addValue)
    var invocation = initInvocation(toSigilName("addValue"), 1)
    when sigilsNilReceiverNoop:
      dynamicMethod(nil, invocation)
      check not invocation.handled
    else:
      expect NilReceiverDefect:
        dynamicMethod(nil, invocation)

  test "slot dispatch to a receiver of the wrong type":
    let slot = Receiver.setValue()
    expect ObjectConversionDefect:
      slot(Agent(), rpcPack((1, )))
