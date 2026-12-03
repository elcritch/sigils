type
  SigilName* = string
  SigilId* = distinct int

func compareSigilName*(a, b: SigilName): int {.inline.} =
  cmp(a, b)

const sigilsMaxSignalLength* {.intdefine.} = 48

proc toSigilName*(name: string): SigilName =
  name

template sig*(name: static string): SigilName =
  ## Create a sigil name from a string literal.
  toSigilName(name)

template sigName*(name: static string): SigilName {.deprecated: "use sig\"name\"".} =
  sig(name)

template sn*(name: static string): SigilName {.deprecated: "use sig\"name\"".} =
  sig(name)

const AnySigilName* = toSigilName(":any:")
