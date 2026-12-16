# Include this file from the *application's* config.nims. Nim does not run
# dependencies' project configs. Resolve the patch relative to this script.
when defined(chronosOpenSSL) or defined(features.sigils.httpChronosOpenSSL):
  from std/os import parentDir, `/`
  patchFile("chronos", "tlsstream",
    currentSourcePath().parentDir / "openssl" / "tlsstream.nim")
  when defined(features.sigils.httpChronosOpenSSL):
    switch("define", "features.sigils.httpChronos")
