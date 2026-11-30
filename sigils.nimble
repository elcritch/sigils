version = "0.39.1"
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
  requires "gh:elcritch/binny#e3bee83f82170e4f47b4f11a61e6466bf6ca7922"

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
