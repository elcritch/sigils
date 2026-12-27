import std/os
import binny/native_dynlib/build

let
  source = currentSourcePath.parentDir
  output = source.parentDir.parentDir / ".nimcache" / "protocols"
var producer = initNativeDynlibBuildConfig(
  source / "controls.nim", "libcontrols",
  buildRoot = output,
  sourceRoot = source,
  exportConfigPath = source / "native_dynlib.json",
  bindingsPath = output / "controls_abi.nim",
)
producer.nimArgs = @[
  "--mm:arc", "--threads:on", "--mangle:nim", "-d:useMalloc", "-d:release",
  "--debugger:off", "--path:" & source.parentDir.parentDir,
  "-d:features.sigils.binny",
]
when defined(protocolGroups):
  const protocolGroups {.intdefine.} = 0
  producer.nimArgs.add "-d:protocolGroups=" & $protocolGroups
producer.buildNativeDynlibAndBindings()
