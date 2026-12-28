# Benchmarks

## Protocol compilation

[controls.nim](protocols/controls.nim) models Merenda's NimKit API without
requiring Merenda. Its 24 control families declare 144 protocols with 816
selectors (including 96 properties), 144 lifecycle signals and 96 named
implementations. Each family installs 17 methods. The
[client](protocols/client.nim) uses a few statically named selectors and
looks up a scoped tag on every family. Both builds check the same metadata,
optional methods and dispatch results and print `families=24 checksum=276`.

Run the following from the repository root in an Atlas workspace. Each build
uses an empty cache so the C byte count excludes files from previous runs.

```sh
measureProtocols() (
  set -e
  program=$1
  shift
  out=$(mktemp -d)
  trap 'rm -rf "$out"' EXIT
  time nim c -f --mm:arc --threads:on --mangle:nim -d:useMalloc -d:release \
    --debugger:off --path:. --nimcache:"$out/cache" --out:"$out/client" \
    "$@" "benchmarks/protocols/$program.nim"
  "$out/client"
  wc -c "$out"/cache/*.c | tail -1
  case "$(uname)" in
    Darwin) size -m "$out/client" | grep 'Section __text:' ;;
    Linux)  size -A "$out/client" | grep '^\.text ' ;;
  esac
)

# Ordinary Nim, including the control implementations
atlas install
measureProtocols client -u:features.sigils.binny -u:feature.sigils.binny

# Binny producer and bindings, then just the client
atlas --feature=binny install
nim --path:deps/binny e benchmarks/protocols/build.nims
measureProtocols client -d:protocolBindings --path:.nimcache/protocols
```

The native build requires Binny 0.15.1 or later and Nim 2.4.4 or later
with its compiler sources, `nifler` and `nifmake`. Keep the same Sigils
path and compiler for the producer and client. To vary the workload, pass
`-d:protocolGroups=N` to the ordinary build and to `nim` before `e` when
generating the bindings. The client reads the family count from the library.

### Measurements for 24 families

The first pass compared Sigils at `7a94516` with the protocol changes on an
Apple M3 Pro running macOS with Nim 2.4.4 and Binny 0.15.1. Times are
median wall times for ten forced rebuilds after three warmups per version
using Hyperfine. Both Binny client runs used identical generated bindings.
Producer time is excluded from the client measurement.

| Build | Compile and link | Generated C bytes | Machine code bytes (`__text`) |
| --- | ---: | ---: | ---: |
| Binny client | 3.218 → 2.390 s | 3,302,629 → 1,530,220 | 221,244 → 73,320 |
| Ordinary Nim | 4.378 → 3.671 s | 5,607,682 → 4,325,541 | 425,832 → 262,872 |
| Binny library | — | 5,961,502 → 4,502,499 | 418,828 → 256,368 |

The library C total counts only the objects in the `link` list of
`.nimcache/protocols/c/producer/native_backend.json`. This excludes Binny's
first pass.

The second pass compares against `30285d4` on the same machine and toolchain.
Both revisions used the same benchmark source, each with its own producer
and bindings. The table gives byte counts for the machine code section,
the entire linked file and all generated C sources.

| Build | Machine code (`__text`) | Linked file | Generated C | Compile and link |
| --- | ---: | ---: | ---: | ---: |
| Binny client | 73,320 → 45,104 | 170,104 → 124,904 | 1,559,058 → 1,083,219 | 2.428 → 2.256 s |
| Binny client with `sigils/core` | 73,320 → 72,660 | 170,104 → 169,528 | 1,558,710 → 1,556,985 | 2.344 → 2.332 s |
| Ordinary Nim | 262,872 → 197,724 | 611,688 → 526,872 | 4,344,310 → 4,003,023 | 3.751 → 3.506 s |
| Binny library | 256,368 → 191,880 | 671,264 → 566,080 | 4,529,797 → 4,197,011 | — |

The default Binny client imports `sigils/selectors`. Previously, the generated
declarations also imported `sigils/core`, which pulled in signal delivery,
actors and mailboxes. The second row measures the same client with an
explicit `import sigils/[core, selectors]`.
The ordinary program and the library both import `core` through `controls.nim`.

Sigils now folds static method tables into constants and shares the checked
conversion to each receiver type. Generated C byte counts can vary with
checkout paths.

### Protocol calls

[calls.nim](protocols/calls.nim) times two million calls per operation
after installing the methods on a control. It checks each result outside
the timed loop. The `collect` measurement includes capturing the selector
call, taking a snapshot of one receiver and allocating the replies.

```sh
measureProtocols calls -u:features.sigils.binny -u:feature.sigils.binny
measureProtocols calls -d:protocolBindings --path:.nimcache/protocols
```

Use `-d:callIterations=N` to change the loop length. When comparing
revisions, build each native client against its own producer. Alternate
the two executables and compare median nanoseconds per call.

For the second pass, both clients imported `sigils/core`. These are medians
in nanoseconds per call from 12 runs after three warmups per revision.
The benchmark alternated which revision ran first in each pair.

| Operation | Binny client | Ordinary Nim |
| --- | ---: | ---: |
| Getter | 33.16 → 30.95 | 34.60 → 32.17 |
| One argument | 33.58 → 32.00 | 51.96 → 44.55 |
| Two arguments | 35.97 → 32.02 | 41.30 → 36.09 |
| Mouse event | 52.00 → 49.65 | 55.10 → 54.11 |
| String result | 49.38 → 49.21 | 50.51 → 51.60 |
| Setter | 35.40 → 35.07 | 37.69 → 35.75 |
| Collect | 74.66 → 72.34 | 79.72 → 77.35 |

Only the ordinary string result had a higher median, by 1.09 ns (2.1%).
Individual runs overlapped for this operation.

## Dispatch specialization

`dispatchScaling.nim` generates and calls distinct selector methods, signal/slot
pairs, and typed RChans. Vary adapter count independently from payload type count
to distinguish code growth per adapter from growth per payload type. The payload
has an integer and a string; selectors/signals use a 32-byte string, and channels
transfer the integer with an empty string. A checksum verifies all operations.

From the Atlas-configured Sigils checkout:

```sh
nim c -r --mm:arc --threads:on -d:release --opt:speed --path:. \
  -d:scalingTypes=4 -d:scalingMethods=16 \
  -d:scalingSignals=16 -d:scalingChannels=4 \
  -d:scalingIterations=100000 \
  --out:/tmp/sigils-dispatch-scaling benchmarks/dispatchScaling.nim
```

Defaults are four payload types, 16 selector methods, no signals/channels, and
100,000 iterations. Counts can be zero except types and iterations. Each category
reports elapsed microseconds; initialization and connection setup are excluded.

For a size series, try 1, 16, and 64 methods with one payload type, then repeat
with the same number of types as methods. Repeat for signals and channels while
setting the other categories to zero. Keep compiler, dependency versions, flags,
and build paths identical between revisions. Measure executable machine code
(`__TEXT,__text` on macOS, `.text` on ELF/PE), separately from total file size,
which includes symbols and debug metadata.

For timing, alternate before/after binaries for several trials on an otherwise
idle machine and compare medians. This is a synchronous dispatch microbenchmark,
not a GUI performance estimate or a pass/fail timing test. RChan runs on one
thread and does not measure contention, and no allocation counter is provided.

## Persistent protocol and slot storage

`withProto()` and `withProtocol(Variant)` share trie roots for generated,
noncapturing methods. Each factory shares immutable implementation metadata
and its initial method map. When protocols are combined, the factory keeps
the previous and merged maps together in one atomic snapshot.
Per-agent method stacks handle swizzling and stateful methods.

The historical five-trial Merenda comparisons used the opt-in Thetos branch.
`git show 9cfc0c6:benchmarks/README.md` gives the commands for that revision.

### Nim strings and stack strings

These measurements use the same benchmark sources on an Apple M3 Pro
with Nim 2.4.3, ARC, threads on, Thetos 0.17.1, Chronos and IPC. The
baseline is `main` at `0d070a5` with `-d:sigilsSigilNameString`. The two
optimized builds use the new default and the `sigNameAsStackString` feature,
respectively. Each number is the median of 20 runs. Hyperfine ran each
binary ten times after three warmups, then repeated the comparison in
reverse order. All builds used `-d:release --debuginfo:on --linedir:on`.

#### Local integer slots

`seqSlots.nim` measures one emission to all receivers of the selected
signal. Heap figures include connections, listener sets and endpoints.

| Signals | Receivers per signal | Main, string (ns/emit) | Default string (ns/emit) | Stack (ns/emit) | Default bytes/source | Stack bytes/source |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 1 | 17.2 | 17.0 | 17.6 | 113 | 161 |
| 1 | 2 | 73.0 | 58.6 | 55.6 | 210 | 306 |
| 1 | 3 | 105.0 | 76.3 | 72.9 | 371 | 563 |
| 16 | 3 | 238.6 | 163.2 | 114.2 | 9,493 | 9,493 |
| 64 | 4 | 392.2 | 243.8 | 168.2 | 32,912 | 45,200 |
| 16 | 64 | 2,360.5 | 1,389.4 | 1,256.9 | 104,960 | 154,112 |

Across all six cases, the full connect, emit and disconnect benchmark took
652 ms on `main` with strings, 344 ms with the new default and 327 ms with
stack names. With 64 signals and four receivers per signal, the default
used 27% less heap per source than stack names. Emitting took 244 ns
versus 168 ns, while disconnecting in registration order took 269 ns
versus 327 ns per connection.

#### Protocol installation and dispatch

`protocolCacheScaling.nim` with `-d:protocolSerial` measures installation
and dispatch separately. The worker runs include installation and two
calls per agent.

| Operation | Main, string (ns) | Default string (ns) | Stack (ns) |
| --- | ---: | ---: | ---: |
| Install two protocols per agent | 321.7 | 139.8 | 132.6 |
| Generated selector call | 46.7 | 41.7 | 40.3 |
| Explicit implementation call | 52.6 | 33.1 | 29.7 |
| Per agent with 1 worker | 422.2 | 204.9 | 213.6 |
| Per agent with 2 workers | 262.3 | 204.7 | 199.2 |
| Per agent with 4 workers | 173.3 | 137.2 | 135.7 |
| Per agent with 8 workers | 274.3 | 247.6 | 249.2 |

In a separate `-d:nimAllocStats` build, the default made zero allocations
during the integer emission loops and both four-million-call dispatch loops.
The baseline with string names allocated once per selector call.

### Merenda views

Run from an Atlas-configured Merenda checkout with this branch at `../sigils`.
Set `sigilsSource` to the checkout under test. For the uncached baseline,
point it at a separate checkout of `768addaa`.
The benchmark constructs and retains real `newView()` objects,
including their default responder, view, and accessibility protocol installations.
It warms the protocol caches with one view before measuring retained heap bytes
and dispatches the real `tag` and `hidden` selectors. The heap delta includes all
per-view allocations. `-u:useMalloc` selects Nim's allocator for heap accounting.

```sh
sigilsSource=../sigils
probe=$(mktemp -d tests/sigilsThetosBench.XXXXXX)
cp ../sigils/benchmarks/thetosMerenda.nim "$probe/thetosMerenda.nim"
nim c -d:release -u:useMalloc \
  --excludePath:"$PWD/deps/sigils" --path:"$sigilsSource" \
  --excludePath:"$PWD/deps/thetos/src" --path:../sigils/deps/thetos/src \
  --out:/tmp/sigils-merenda-thetos "$probe/thetosMerenda.nim"
for sample in 1 2 3 4 5; do
  /tmp/sigils-merenda-thetos
done
rm "$probe/thetosMerenda.nim"
rmdir "$probe"
```

Historical five-trial medians on an Apple M3 Pro with Nim 2.2.12, Merenda `8a96a973`,
and Thetos `30f8c04`, using 20,000 views per trial.

| Protocol storage | Creation time (µs/view) | Retained heap (bytes/view) | Selector dispatch (ns/call) |
| --- | ---: | ---: | ---: |
| Hybrid table | 20.83 | 21,520 | 231.7 |
| Initial trie roots shared | 10.50 | 10,496 | 141.5 |
| Initial and composed roots shared | 3.80 | 5,696 | 90.6 |

The middle row is an intermediate prototype that rebuilt the same merged
trie for every new view. Remembering the merged root made repeated
construction 2.8× faster than that prototype and saved another 4,800 bytes
per view. This workload measures construction and selector dispatch in isolation.

### Single-threaded protocol installation and dispatch

With `-d:protocolSerial`, `protocolCacheScaling.nim` times installation and
dispatch separately. After warming the caches it creates and releases 500,000
agents, each with two protocols. It then times four million selector calls
on each of two receivers. The first uses `withProto().withProtocol(Adds)`.
The second installs explicit implementation values, which use per-agent
method stacks. Both alternate between the same two integer getters.

```sh
nim c -r -d:release --mm:arc --threads:on --path:. -d:protocolSerial \
  --out:/tmp/sigils-protocol-serial benchmarks/protocolCacheScaling.nim
```

Add `-d:nimAllocStats` in a separate build to count allocations during
each dispatch loop. The counters add overhead, so use the first build for
timings. Nim strings are the default. To repeat with stack names, enable
`sigNameAsStackString` in Atlas and rebuild.

On an Apple M3 Pro, the same serial benchmark ran against `0d070a5` and
the optimized implementation with Nim 2.4.3, Thetos 0.17.1, and stack names.
Both release builds used the flags above plus `--debuginfo:on --linedir:on`.
The machine was busy, so the table reports process CPU time and instructions
for the whole benchmark. These are medians of ten runs after three warmups
with Hyperfine 2.0. Allocation counts come from separate instrumented builds.

| Metric | `0d070a5` | Optimized |
| --- | ---: | ---: |
| CPU time | 783 ms | 494 ms |
| Instructions retired | 12.50 billion | 6.56 billion |
| Allocations in four million generated calls | 4,000,000 | 0 |
| Allocations in four million explicit calls | 4,000,000 | 0 |

### Protocol cache scaling

`protocolCacheScaling.nim` measures concurrent installation of two generated
protocols and two selector calls per agent. Each worker owns its agents and
creates 50,000 of them after warming the caches.

```sh
nim c -r -d:release --mm:arc --threads:on --path:. \
  --out:/tmp/sigils-protocol-cache-scaling benchmarks/protocolCacheScaling.nim
```

Medians from 20 release runs per build on an Apple M3 Pro with Nim 2.2.12 and
ARC. Each binary ran once to warm up. The measured runs used one process at a
time and rotated the order of the five builds. Merenda `a5f18939` used 20,000
views and string names. The worker benchmark used stack names and reports wall
time divided by the total number of agents across all workers.

The baseline is the per-agent hybrid table on `main` (`768addaa`). The four
cached builds used Thetos 0.9.0. The per-thread cache is `03b039c`, the mutex
is `2a89d47`, and the bounded slots are `79abe17`. The run used fresh builds
of `main` and `79abe17` and the saved binaries for the other three designs.
The single shared atomic snapshot was an intermediate prototype.

| Metric | Uncached `main` | Per-thread cache | Shared mutex | Single atomic snapshot | Bounded slots |
| --- | ---: | ---: | ---: | ---: | ---: |
| Merenda creation (µs/view) | 19.997 | 3.818 | 3.842 | 3.880 | 3.890 |
| Merenda retained heap (bytes/view) | 21,520 | 5,696 | 5,696 | 5,696 | 5,696 |
| Merenda dispatch (ns/call) | 218.0 | 93.1 | 90.9 | 88.3 | 89.9 |
| 1 worker (ns/agent) | 1,791.6 | 517.9 | 507.7 | 527.0 | 529.1 |
| 2 workers (ns/agent) | 913.3 | 266.2 | 293.9 | 313.1 | 275.2 |
| 4 workers (ns/agent) | 469.1 | 137.6 | 265.8 | 189.8 | 140.5 |
| 8 workers (ns/agent) | 277.0 | 80.9 | 331.6 | 278.0 | 89.5 |

All four caches made view creation 5.14–5.24× faster and retained 73.5% less
heap per view than `main`. At eight workers, the mutex took 19.7% more time
per agent than `main`, and the single snapshot was within 1% of `main`.
Bounded slots delivered 3.10× the throughput of `main` and 3.7× that of the
mutex on the same eight-worker workload.

After simplifying the implementation to one atomic snapshot per factory, six
interleaved Merenda runs measured 3.90 µs/view for the single snapshot,
3.89 µs/view for bounded slots, and 20.17 µs/view for uncached `main`.
Selector dispatch took 83.9, 83.6, and 213.0 ns/call respectively. Both
cached builds retained 5,696 bytes/view, compared with 21,520 on `main`.

### Merenda layout and collection rows

Merenda's existing headless benchmarks exercise more of the widget lifecycle.
`benchmark_layout_pipeline.nim` runs the DirectView task demo through cached
render builds, counter changes, title edits, reordering, and resizing.
`benchmark_collection_rows.nim` measures mounting and scrolling interactive
rows in materialized and virtualized collections. Both builds use Merenda's
usual allocator. The collection benchmark enables Merenda's profiling
instrumentation for both builds.

These results use the same machine and revisions as the historical five-trial
Merenda view comparison.
The layout numbers are medians of 25 timed operations per case across five
process launches. All 750 layout samples per build completed with matching
frame, priority, and diagnostic hashes.

| Operation on 100 tasks | Live baseline (ms/op) | Live Thetos (ms/op) | With preview baseline (ms/op) | With preview Thetos (ms/op) |
| --- | ---: | ---: | ---: | ---: |
| Update counter | 0.828 | 0.822 | 0.874 | 0.837 |
| Edit title | 2.103 | 2.023 | 42.717 | 25.392 |
| Reverse rows | 4.378 | 3.999 | 45.965 | 27.507 |
| Resize | 13.759 | 13.531 | 56.496 | 38.144 |

The collection results are medians of five runs with a 180-pixel viewport.
The 1,000-row materialized case hit the layout constraint limit in both
builds, so the table reports the completed cases.

| Collection | Items | Baseline mount (ms) | Thetos mount (ms) | Baseline scroll (ms) | Thetos scroll (ms) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Materialized | 100 | 46.230 | 29.528 | 1.238 | 1.224 |
| Virtualized | 100 | 5.837 | 4.026 | 6.611 | 4.769 |
| Virtualized | 1,000 | 7.065 | 4.998 | 6.694 | 4.775 |

Run from the same Atlas-configured Merenda checkout.

```sh
bench_out=$(mktemp -d /tmp/sigils-merenda-workloads.XXXXXX)

nim c -d:release --path:../sigils/deps/thetos/src \
  --nimcache:"$bench_out/cache-layout" \
  --out:"$bench_out/layout" tests/benchmark_layout_pipeline.nim &&
nim c -d:release --path:../sigils/deps/thetos/src -d:merendaProfile \
  --nimcache:"$bench_out/cache-rows" \
  --out:"$bench_out/rows" tests/benchmark_collection_rows.nim &&
for sample in 1 2 3 4 5; do
  "$bench_out/layout" "$bench_out/layout-$sample.csv" &&
  "$bench_out/rows" > "$bench_out/rows-$sample.log" || break
done
```

### Ordinary slots

`thetosSlots.nim` compares the existing sorted subscription sequence with
signal-keyed `TrieMap` variants whose buckets use a boxed sequence or
`TrieVec`. Each trial builds at most 20,000 owners and exercises 1, 4, 16,
and 64 signal names with one to four receivers per signal. The larger
buckets use 64 receivers per signal and one or 16 signals. Those cases
use 62,500 lookups to cap the number of slot calls. Lookup includes walking
the matched buckets and calling a minimal slot. One quarter of lookups miss.
The benchmark uses prepared subscriptions and measures registration and lookup primitives.
The full connect and emit paths also do listener bookkeeping and payload handling.

For both sets of slot benchmarks, run `atlas --keepFeatures --feature=sigNameAsStackString install`
in the Sigils checkout to make both representations available. The commands
below clear the two Atlas defines for the builds that use Nim strings.

```sh
nim c -d:release --mm:arc --threads:on --path:. \
  --out:/tmp/sigils-slots-stack-names benchmarks/thetosSlots.nim
nim c -d:release --mm:arc --threads:on --path:. \
  -u:features.sigils.sigNameAsStackString -u:feature.sigils.sigNameAsStackString \
  --out:/tmp/sigils-slots-string-names benchmarks/thetosSlots.nim
for sample in 1 2 3 4 5; do
  /tmp/sigils-slots-stack-names
  /tmp/sigils-slots-string-names
done
```

Five-trial medians from the boxed-trie comparison. Each cell gives the
sorted sequence followed by the boxed trie.

| Signals per owner | Receivers per signal | Stack-name lookup (ns) | String-name lookup (ns) | Stack-name retained heap (bytes/owner) | String-name retained heap (bytes/owner) |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 1 | 14 → 45 | 14 → 45 | 192 → 288 | 176 → 272 |
| 1 | 2 | 28 → 54 | 20 → 53 | 304 → 336 | 272 → 320 |
| 1 | 3 | 40 → 62 | 25 → 68 | 528 → 432 | 432 → 416 |
| 1 | 4 | 54 → 68 | 29 → 73 | 528 → 528 | 464 → 512 |
| 4 | 1 | 56 → 46 | 25 → 47 | 528 → 800 | 464 → 736 |
| 4 | 2 | 103 → 63 | 39 → 57 | 976 → 992 | 848 → 928 |
| 4 | 3 | 155 → 66 | 57 → 75 | 1,872 → 1,376 | 1,488 → 1,312 |
| 4 | 4 | 723 → 114 | 101 → 110 | 1,872 → 1,760 | 1,616 → 1,696 |
| 16 | 1 | 727 → 186 | 92 → 147 | 1,872 → 2,880 | 1,616 → 2,624 |
| 16 | 2 | 880 → 129 | 267 → 111 | 3,664 → 3,648 | 3,152 → 3,392 |
| 16 | 3 | 1,053 → 97 | 338 → 91 | 8,256 → 5,184 | 9,792 → 4,928 |
| 16 | 4 | 1,164 → 144 | 386 → 134 | 8,256 → 6,720 | 10,304 → 6,464 |
| 64 | 1 | 1,166 → 219 | 381 → 186 | 8,256 → 11,488 | 10,304 → 10,464 |
| 64 | 2 | 1,295 → 175 | 348 → 137 | 16,448 → 14,560 | 16,448 → 13,536 |
| 64 | 3 | 1,330 → 147 | 372 → 142 | 32,832 → 20,704 | 26,688 → 19,680 |
| 64 | 4 | 1,326 → 101 | 382 → 103 | 32,832 → 26,848 | 28,736 → 25,824 |

With string names, setup went from 42 to 87 ns/connection for one signal
and one receiver, and from 198 to 127 ns/connection for 64 signals and four
receivers. The small cases favor the sorted sequence. Large groups benefit
from storing the signal name once per bucket. At the time of this comparison,
binary search converted stack names to strings. It now compares the bytes
directly. The boxed trie lives in this benchmark.

#### TrieVec buckets

The vector variant runs the same signal-keyed lookup with `TrieVec`
buckets. The two trie variants append to each bucket in connection order.
The trie lookup and wildcard handling stay the same across both bucket types.

Five-trial medians with string names. Each cell lists the sorted sequence,
boxed trie, and vector trie in that order.

| Signals per owner | Receivers per signal | Setup (ns/connection) | Lookup (ns) | Retained heap (bytes/owner) |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 1 | 43 / 94 / 254 | 16 / 47 / 76 | 176 / 272 / 1,792 |
| 1 | 2 | 45 / 104 / 130 | 22 / 55 / 80 | 272 / 320 / 1,792 |
| 1 | 3 | 50 / 113 / 138 | 28 / 70 / 83 | 432 / 416 / 1,792 |
| 16 | 4 | 137 / 136 / 180 | 491 / 151 / 184 | 10,304 / 6,464 / 26,592 |
| 64 | 4 | 202 / 143 / 193 | 441 / 119 / 153 | 28,736 / 25,824 / 106,288 |
| 1 | 64 | 162 / 350 / 251 | 806 / 579 / 270 | 10,304 / 8,400 / 3,648 |
| 16 | 64 | 1,378 / 352 / 252 | 1,007 / 563 / 259 | 102,464 / 132,672 / 56,288 |

`TrieVec` allocates room for 32 entries with the first subscription in a
bucket. This drove up retained heap in the one-to-four receiver cases.
With 64 receivers per signal, the vector trie had the fastest lookup and
lowest retained heap in both measured cases with stack and string names.
The allocation tradeoff follows receivers per signal, so 64 signals
with four receivers each used more vector heap than 16 signals with 64
receivers each.

#### Sorted sequence through the signal API

`seqSlots.nim` uses plain `Agent` objects with their sorted subscription
sequence with stack and string names. It measures the real `connect`, `emit`,
and `disconnect` paths using declared signals and a local integer slot.
Every emit hits a connected signal. The benchmark verifies the delivered
values and checks that all listener links are removed. The heap delta
starts after allocating the agents and includes subscription entries,
listener sets, and endpoints created during connection.

Use a separate build with `-d:nimAllocStats` to print allocation and
deallocation totals for each phase. The table sums allocations across all
six cases with stack names on an Apple M3 Pro, Nim 2.4.3, ARC, threads on
and `-d:release`. Both versions used the same instrumented benchmark.
Retained heap per source stayed the same in every case.

| Phase | Before (`093a5ef`) | With direct name comparisons |
| --- | ---: | ---: |
| Connect | 2,594,751 | 29,675 |
| Emit | 17,779,496 | 0 |
| Disconnect | 5,020,950 | 0 |

This benchmark disconnects in registration order. That shifts the rest of
the sorted sequence on each removal. Removing the last entry avoids the
shift, but a successful disconnect still checks for other subscriptions to
the same receiver before dropping its link back to the source.

```sh
nim c -d:release --mm:arc --threads:on --path:. \
  --out:/tmp/sigils-seq-slots-stack benchmarks/seqSlots.nim
nim c -d:release --mm:arc --threads:on --path:. \
  -u:features.sigils.sigNameAsStackString -u:feature.sigils.sigNameAsStackString \
  --out:/tmp/sigils-seq-slots-string benchmarks/seqSlots.nim
for sample in 1 2 3 4 5; do
  if [ "$((sample % 2))" -eq 1 ]; then
    /tmp/sigils-seq-slots-stack
    /tmp/sigils-seq-slots-string
  else
    /tmp/sigils-seq-slots-string
    /tmp/sigils-seq-slots-stack
  fi
done
```

Historical five-trial medians before the signal lookup and delivery changes.
Each cell lists StackString followed by plain string.

| Signals per source | Receivers per signal | Connect (ns/connection) | Emit (ns/emission) | Disconnect (ns/connection) | Retained heap (bytes/source) |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 1 | 118 / 102 | 26.0 / 19.0 | 83.0 / 57.2 | 161 / 113 |
| 1 | 2 | 171 / 115 | 85.9 / 71.1 | 95.9 / 66.3 | 306 / 210 |
| 1 | 3 | 210 / 124 | 125 / 99 | 110 / 74 | 563 / 371 |
| 16 | 3 | 406 / 134 | 940 / 226 | 797 / 273 | 9,493 / 9,493 |
| 16 | 64 | 1,071 / 287 | 3,821 / 2,137 | 5,708 / 3,752 | 154,112 / 104,960 |
| 64 | 4 | 561 / 143 | 1,356 / 358 | 2,019 / 992 | 45,200 / 32,912 |

### Receiver teardown and listener updates

`listening.nim` measures full connection and disconnection, receiver teardown,
closure chains and actor listener updates. A closure chain owns each successive
source from the preceding source's slot environment. Explicit chain disconnect
also releases its connection handle, which owns that environment. Actor listener
updates repeatedly insert and remove one reverse link on a pre-initialized
actor; they do not measure a complete connection.

The table compares PR #102's initial snapshot fix (`c4cb4df`) with the later
teardown and type-identity changes. These are medians in nanoseconds from 16
interleaved runs after four warmups on an Apple M3 Pro with Nim 2.4.4, ARC,
threads enabled, `-d:release -d:sigilsClosures -d:useMalloc`, and string signal
names. Teardown and closure-chain values are per receiver or chain. Independent
disconnect values are per connection. The eight-source and larger closure-chain
samples had overlapping interquartile ranges.

| Workload | Initial fix | With teardown changes |
| --- | ---: | ---: |
| Independent disconnect, 1 source | 47.8 | 50.9 |
| Receiver teardown, 1 source | 326.3 | 331.4 |
| Receiver teardown, 16 independent sources | 690.4 | 771.9 |
| Receiver teardown, 64 independent sources | 2311.4 | 2650.8 |
| Explicit disconnect, 1-source closure chain | 81.6 | 86.4 |
| Explicit disconnect, 2-source closure chain | 228.5 | 234.0 |
| Explicit disconnect, 4-source closure chain | 520.1 | 518.5 |
| Receiver teardown, 4-source closure chain | 806.2 | 808.3 |

A follow-up of the named closure-environment implementation used ten alternating
runs after three warmups. The original and final implementations respectively
measured 81.4 and 84.1 ns for a one-source closure disconnect, 804.7 and
814.3 ns for a four-source closure teardown, and 687.8 and 769.6 ns for
teardown with 16 independent sources.

`seqSlots.nim` also measured the public connect, emit and disconnect paths
with Nim's allocator and otherwise the same build settings. Over ten alternating
runs after three warmups, the one-signal, one-receiver case had medians of
125.4 → 124.2 ns per connect, 17.56 → 17.51 ns per emit and 64.9 → 65.7 ns per
disconnect. Results for larger fan-outs varied more between runs. These are
wall-clock microbenchmarks, so they do not establish end-to-end application
impact.

```sh
nim c -d:release -d:sigilsClosures -d:useMalloc --mm:arc --threads:on \
  --path:. --out:/tmp/sigils-listening benchmarks/listening.nim
/tmp/sigils-listening
```
