version = "0.39.0"
author = "Jaremy Creechley"
description = "A slot and signals implementation for the Nim programming language"
license = "MIT"
srcDir = "."

requires "nim >= 2.2.12"
requires "threading >= 0.2.1"
requires "stack_strings"
requires "results >= 0.5.1"
requires "gh:elcritch/thetos >= 0.9.0"

feature "sigNameAsString":
  discard

feature "closures":
  discard

feature "binny":
  # Public native facade projection, pending the Binny 0.10.0 release.
  requires "gh:elcritch/binny#c8fc9461f3f4df90e42434d6d6129014e42448c4"

feature "cbor":
  requires "cborious"

feature "mummy":
  requires "mummy"

feature "siwin":
  requires "siwin"

feature "chronos":
  requires "https://github.com/status-im/nim-chronos >= 4.2.0"

feature "ipc":
  requires "cborious"
