when defined(features.sigils.binny):
  from binny/native_dynlib/typeidentity import binnyNamedTypesDeclaredIn
  export binnyNamedTypesDeclaredIn
else:
  template binnyNamedTypesDeclaredIn*(file: static string; names: static openArray[string];
      body: untyped): untyped =
    body

const sigilsTypeSourceRoot* =
  # The virtual path is shared by the library and its consumers on this target.
  when defined(windows): "C:/sigils-abi/sigils/"
  else: "/sigils-abi/sigils/"
