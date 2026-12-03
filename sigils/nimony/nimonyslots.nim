## Expands the Nimony signal and slot declaration pragmas.

import plugins

type Payload = object
  params: seq[Local]
  emptyType: NifCursor

proc addPayload(tree: var NifBuilder, payload: Payload, asType: bool,
    info: LineInfo) =
  if payload.params.len == 0:
    if asType:
      tree.addSubtree(payload.emptyType)
    else:
      tree.withTree CallX, info:
        tree.addSubtree(payload.emptyType)
  else:
    tree.withTree TupX, info:
      for param in payload.params:
        tree.addSubtree(if asType: param.typ else: param.name)

proc addTypedName(tree: var NifBuilder, name, receiverType: NifCursor,
    payload: Payload, info: LineInfo) =
  tree.withTree AtX, info:
    tree.addSubtree(name)
    if receiverType.hasMore:
      tree.addSubtree(receiverType)
    tree.addPayload(payload, true, info)

proc addDescriptorHeader(tree: var NifBuilder, decl: Routine, receiver: Local,
    descriptor, receiverType: NifCursor, payload: Payload, info: LineInfo) =
  tree.addSubtree(decl.name)
  tree.addSubtree(decl.exported)
  tree.addEmptyNode()
  tree.addSubtree(decl.typevars)
  tree.withTree ParamsU, info:
    tree.withTree ParamU, info:
      tree.addSymDef(genSym(), info)
      tree.addEmptyNode2()
      tree.withTree AtX, info:
        tree.bindSym("typedesc")
        tree.addSubtree(receiver.typ)
      tree.addEmptyNode()
  tree.addTypedName(descriptor, receiverType, payload, info)
  tree.addEmptyNode2()

proc addSignal(tree: var NifBuilder, decl: Routine, receiver: Local,
    payload: Payload, descriptor, callType, factory, makeCall: NifCursor,
        info: LineInfo) =
  let key = genSym()
  tree.withTree ProcS, info:
    tree.addDescriptorHeader(decl, receiver, descriptor, default(NifCursor),
        payload, info)
    tree.withTree StmtsS, info:
      # Use a routine address so Nimony mangles the identity with its module.
      tree.withTree ProcS, info:
        tree.addSymDef(key, info)
        tree.addEmptyNode3()
        tree.withTree ParamsU, info: discard
        tree.addEmptyNode()
        tree.withTree PragmasU, info:
          tree.addIdent("nimcall")
          tree.addIdent("noinline")
        tree.addEmptyNode()
        tree.withTree StmtsS, info:
          tree.withTree DiscardS, info:
            tree.addEmptyNode()
      tree.withTree RetS, info:
        tree.withTree CallX, info:
          tree.addTypedName(factory, default(NifCursor), payload, info)
          tree.addStrLit(renderNode(decl.name))
          tree.withTree CastX, info:
            tree.bindSym("pointer")
            tree.addSymUse(key, info)
  tree.withTree ProcS, info:
    tree.addSubtree(decl.name)
    tree.addSubtree(decl.exported)
    tree.addSubtree(decl.pattern)
    tree.addSubtree(decl.typevars)
    tree.addSubtree(decl.params)
    tree.addTypedName(callType, receiver.typ, payload, info)
    tree.addSubtree(decl.pragmas)
    tree.addSubtree(decl.effects)
    tree.withTree StmtsS, info:
      tree.withTree RetS, info:
        tree.withTree CallX, info:
          tree.addSubtree(makeCall)
          tree.addSubtree(receiver.name)
          tree.withTree CallX, info:
            tree.addSubtree(decl.name)
            tree.addSubtree(receiver.typ)
          tree.addPayload(payload, false, info)

proc addSlot(tree: var NifBuilder, declaration: NifCursor, decl: Routine,
    receiver: Local, payload: Payload, descriptor, invocation,
        factory: NifCursor,
    info: LineInfo) =
  let thunk = genSym()
  let call = genSym()
  tree.addSubtree(declaration)
  tree.withTree ProcS, info:
    tree.addDescriptorHeader(decl, receiver, descriptor, receiver.typ, payload, info)
    tree.withTree StmtsS, info:
      tree.withTree ProcS, info:
        tree.addSymDef(thunk, info)
        tree.addEmptyNode3()
        tree.withTree ParamsU, info:
          tree.withTree ParamU, info:
            tree.addSymDef(call, info)
            tree.addEmptyNode2()
            tree.addSubtree(invocation)
            tree.addEmptyNode()
        tree.addEmptyNode()
        tree.withTree PragmasU, info:
          tree.addIdent("nimcall")
        tree.addEmptyNode()
        tree.withTree StmtsS, info:
          # Retain the receiver for the callback, which may drop its last owner.
          let liveReceiver = genSym()
          tree.withTree LetS, info:
            tree.addSymDef(liveReceiver, info)
            tree.addEmptyNode3()
            tree.withTree CastX, info:
              tree.addSubtree(receiver.typ)
              tree.withTree DotX, info:
                tree.addSymUse(call, info)
                tree.addIdent("receiver")
          tree.withTree CallX, info:
            tree.addSubtree(decl.name)
            tree.addSymUse(liveReceiver, info)
            for index in 0..<payload.params.len:
              tree.withTree AtX, info:
                tree.withTree AtX, info:
                  tree.withTree CastX, info:
                    tree.withTree PtrT, info:
                      tree.addPayload(payload, true, info)
                    tree.withTree DotX, info:
                      tree.addSymUse(call, info)
                      tree.addIdent("args")
                tree.addIntLit(index)
      tree.withTree RetS, info:
        tree.withTree CallX, info:
          tree.addTypedName(factory, receiver.typ, payload, info)
          tree.addSymUse(thunk, info)

proc isEmptySignalBody(body: NifCursor): bool =
  if body.stmtKind != StmtsS:
    return false
  var stmt = body.firstChild()
  if stmt.stmtKind != DiscardS or stmt.firstChild().kind != DotToken:
    return false
  skip stmt
  not stmt.hasMore

proc isValueParameter(param: Local): bool =
  let typ = param.typ
  if typ.typeKind in {MutT, OutT}:
    return false
  case typ.exprKind
  of CmdX:
    let head = typ.firstChild()
    not (head.eqIdent("sink") or head.eqIdent("lent"))
  of AtX:
    let head = typ.firstChild()
    not (head.eqIdent("varargs") or head.eqIdent("openArray"))
  else:
    true

proc expand(root: NifCursor): NifBuilder =
  var arg = callArgs(root)
  if arg.stmtKind != StmtsS:
    return errorTree("expected a signal or slot proc declaration", arg)
  let declaration = firstChild(arg)
  let signal = pluginName(root) == "expandSignal"
  var following = declaration
  if declaration.hasMore:
    skip following
  if declaration.stmtKind != ProcS or following.hasMore:
    return errorTree("expected one signal or slot proc declaration", arg)
  let decl = asRoutine(declaration)
  if signal and (decl.retType.kind != DotToken or not isEmptySignalBody(decl.body)):
    return errorTree("declare signals with no return type and an '= discard' body", declaration)
  if not signal and (decl.retType.kind != DotToken or decl.body.kind == DotToken):
    return errorTree("slots require a void proc with a body", declaration)

  if decl.params.otherKind != ParamsU:
    return errorTree("expected an Agent as the first parameter", declaration)
  var parameters = firstChild(decl.params)
  if not parameters.hasMore:
    return errorTree("expected an Agent as the first parameter", declaration)
  let receiver = asLocal(parameters)
  if not receiver.isValueParameter:
    return errorTree("expected an Agent value as the first parameter", parameters)
  skip parameters
  skip arg
  var payload = Payload(params: @[], emptyType: arg)
  while parameters.hasMore:
    let param = asLocal(parameters)
    if not param.isValueParameter:
      return errorTree("signal and slot payloads require ordinary value parameters", parameters)
    payload.params.add param
    skip parameters

  skip arg
  let descriptor = arg
  skip arg
  result = createTree()
  result.withTree StmtsS, declaration.info:
    if signal:
      let callType = arg
      skip arg
      let factory = arg
      skip arg
      result.addSignal(decl, receiver, payload, descriptor, callType, factory,
          arg, declaration.info)
    else:
      let invocation = arg
      skip arg
      result.addSlot(declaration, decl, receiver, payload, descriptor,
        invocation, arg,
        declaration.info)

saveTree expand(loadPluginInput())
