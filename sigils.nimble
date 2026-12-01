version = "0.39.4"
author = "Jaremy Creechley"
description = "A slot and signals implementation for the Nim programming language"
license = "MIT"
srcDir = "."

requires "nim >= 2.2.12"
requires "threading >= 0.2.1"
requires "stack_strings"
requires "results >= 0.5.1"
# Thetos 0.10.0 fails to compile the string-name protocol cache.
requires "gh:elcritch/thetos#cef29ed2044eaf51e131cb2d35425d806f71e5b1"

feature "sigNameAsString":
  discard

feature "closures":
  discard

feature "binny":
  requires "gh:elcritch/binny#38eace4a67f8092f29423e1d9043e43409f36c69"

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
