const
  sigilsSigilNameStackEnabled* =
    defined(sigilsSigilNameStack) or
    defined(sigils.sigNameAsStackString) or
    defined(feature.sigils.sigNameAsStackString) or
    defined(features.sigils.sigNameAsStackString)
  sigilsSigilNameStringEnabled* = not sigilsSigilNameStackEnabled
  sigilsClosuresEnabled* =
    defined(sigilsClosures) or
    defined(sigils.closures) or
    defined(features.sigils.closures)
  sigilsThetosEnabled* = true ## Generated protocol storage uses Thetos.
  sigilsCborSerdeEnabled* = defined(sigilsCborSerde)
  sigilsCborRpcEnabled* =
    defined(features.sigils.cbor) or
    defined(features.sigils.ipc)
