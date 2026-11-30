import std/os
import binny/native_dynlib/build

let
  exampleDir = currentSourcePath.parentDir
  sigilsDir = exampleDir.parentDir.parentDir
  binnyDir = getEnv("BINNY_PATH", sigilsDir / "deps" / "binny")
  sharedNimArgs = @["--mm:arc", "--mangle:nim", "-d:useMalloc", "--path:" & sigilsDir]
var nativeBuild = initNativeDynlibBuildConfig(
  exampleDir / "producer.nim", "libcounter",
  buildRoot = exampleDir / "build",
  sourceRoot = exampleDir,
  exportConfigPath = exampleDir / "native_dynlib.json",
  bindingsPath = exampleDir / "build" / "counter_abi.nim",
)
nativeBuild.nimArgs = sharedNimArgs & @[
  "-d:features.sigils.binny",
  "--path:" & binnyDir,
]

task producer, "Build the counter library and bindings":
  nativeBuild.buildNativeDynlibAndBindings()

task testDynlib, "Build the library and run a separate protocol consumer":
  nativeBuild.buildNativeDynlibAndBindings()
  let args = @[nativeBuild.compiler, "c", "-r"] & sharedNimArgs &
    @["--path:" & exampleDir / "build", "--out:" & exampleDir / "build" / "consumer",
      exampleDir / "consumer.nim"]
  exec quoteShellCommand(args)
