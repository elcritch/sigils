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
  requires "gh:elcritch/binny#68ec7c9a2c6fe3a67a293eb404d08e45e2418b75"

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
