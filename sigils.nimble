version = "0.42.1"
author = "Jaremy Creechley"
description = "A slot and signals implementation for the Nim programming language"
license = "MIT"
srcDir = "."

requires "nim >= 2.2.12"
requires "threading >= 0.2.1"
requires "results >= 0.5.1"
requires "gh:elcritch/thetos >= 0.10.1"

feature "sigNameAsStackString":
  requires "stack_strings"

# Keep existing dependent manifests working with the new default.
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

feature "httpAsync":
  discard

feature "httpChronos":
  requires "https://github.com/status-im/nim-chronos >= 4.4.0"

feature "httpChronosOpenSSL":
  requires "https://github.com/status-im/nim-chronos >= 4.4.0"
