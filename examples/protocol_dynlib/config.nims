import std/[os, strutils]
import binny/native_dynlib/build

let
  exampleDir = currentSourcePath.parentDir
  sigilsDir = exampleDir.parentDir.parentDir
  binnyDir = getEnv("BINNY_PATH", sigilsDir / "deps" / "binny")
  sharedNimArgs = @["--mm:arc", "--mangle:nim", "-d:useMalloc",
    "-d:features.sigils.binny", "--path:" & binnyDir] &
    (when defined(features.sigils.ipc):
        @["-d:features.sigils.ipc", "--path:" & sigilsDir / "deps" / "cborious" / "src"]
      else: @[])
var nativeBuild = initNativeDynlibBuildConfig(
  exampleDir / "producer.nim", "libcounter",
  buildRoot = exampleDir / "build",
  sourceRoot = exampleDir,
  exportConfigPath = exampleDir / "native_dynlib.json",
  bindingsPath = exampleDir / "build" / "counter_abi.nim",
)
nativeBuild.nimArgs = sharedNimArgs & @["--path:" & sigilsDir]
when defined(features.sigils.ipc) and (defined(features.sigils.chronos) or defined(features.sigils.httpChronos)):
  when defined(macosx):
    nativeBuild.linkerArgs.add "-L" & gorge("brew --prefix openssl@3").strip / "lib"
  nativeBuild.linkerArgs.add @["-lssl", "-lcrypto"]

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
  # The consumer's identity checks must also hold when compiled from a
  # different working directory than the producer.
  withDir(consumerDeps):
    exec quoteShellCommand(args)
