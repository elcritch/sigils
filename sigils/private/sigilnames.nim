import ../features

when sigilsSigilNameStackEnabled:
  import std/hashes
  import stack_strings
  export stack_strings

when sigilsSigilNameStringEnabled:
  type SigilName* = string
else:
  type SigilName* = StackString[48]

  func hash*(name: SigilName): Hash {.inline.} =
    ## Match StackString equality even when bytes after the end differ.
    hash(name.toOpenArray())

type SigilId* = distinct int

func compareSigilName*(a, b: SigilName): int {.inline.} =
  when sigilsSigilNameStackEnabled:
    cmp($a, $b)
  else:
    cmp(a, b)

const sigilsMaxSignalLength* {.intdefine.} = 48

when sigilsSigilNameStringEnabled:
  when not defined(nimony):
    proc toSigilName*(name: static string): SigilName =
      return name

  proc toSigilName*(name: string): SigilName =
    return name

else:
  proc toSigilName*(name: IndexableChars): SigilName =
    return toStackString(name, sigilsMaxSignalLength)

  proc toSigilName*(name: static string): SigilName =
    return toStackString(name, sigilsMaxSignalLength)

  proc toSigilName*(name: string): SigilName =
    return toStackString(name, sigilsMaxSignalLength)

template sig*(name: static string): SigilName =
  ## Create a sigil name from a string literal.
  toSigilName(name)

template sigName*(name: static string): SigilName {.deprecated: "use sig\"name\"".} =
  sig(name)

template sn*(name: static string): SigilName {.deprecated: "use sig\"name\"".} =
  sig(name)

const AnySigilName* = toSigilName(":any:")
