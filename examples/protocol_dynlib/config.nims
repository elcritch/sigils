import std/os
import binny/native_dynlib/build

let
  exampleDir = currentSourcePath.parentDir
  sigilsDir = exampleDir.parentDir.parentDir
  binnyDir = getEnv("BINNY_PATH", sigilsDir / "deps" / "binny")
  sharedNimArgs = @["--mm:arc", "--mangle:nim", "-d:useMalloc",
    "-d:features.sigils.binny", "--path:" & binnyDir]
var nativeBuild = initNativeDynlibBuildConfig(
  exampleDir / "producer.nim", "libcounter",
  buildRoot = exampleDir / "build",
  sourceRoot = exampleDir,
  exportConfigPath = exampleDir / "native_dynlib.json",
  bindingsPath = exampleDir / "build" / "counter_abi.nim",
)
nativeBuild.nimArgs = sharedNimArgs & @["--path:" & sigilsDir]

task producer, "Build the counter library and bindings":
  nativeBuild.buildNativeDynlibAndBindings()

task testDynlib, "Build the library and run a separate protocol consumer":
  nativeBuild.buildNativeDynlibAndBindings()
  # A separate installation must recognize the producer's shared agent types.
  let consumerDeps = exampleDir / "build" / "consumerDeps"
  cpDir(sigilsDir / "sigils", consumerDeps / "sigils")
  let args = @[nativeBuild.compiler, "c", "-r"] & sharedNimArgs &
    @["--excludePath:" & sigilsDir, "--path:" & consumerDeps,
      "--path:" & exampleDir / "build", "--out:" & exampleDir / "build" / "consumer",
      exampleDir / "consumer.nim"]
  exec quoteShellCommand(args)
