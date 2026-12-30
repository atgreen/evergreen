# Three standalone Evergreen Lisps on Linux x86-64

## Reproduce the run

Check out `fe2797b4f6a2b208d2cae498ad64c08f5d25f319` on `eg-lisp`.
Install the [build and reference tools](README.md#acceptance-on-linux-x86-64)
and run these commands from the repository root.

```sh
cargo fetch --locked
make lisps
make test-lisps
```

The [user guide](../../docs/user/lisps.md) shows how to start each REPL,
pass script arguments and investigate errors. The [test guide](README.md)
lists the reference versions, licenses, adaptations and limitations.
Java, Chibi and the build tools are test-host dependencies.

The initial [hosted run](https://github.com/atgreen/evergreen/actions/runs/52835354219)
and a local clean build both passed at
`9e649fc0575527e1e63313d3d1ee2c7cade59513`. The local final build used
`d74ca24a29d82afefbd56898fde3781af641c779` with cached dependencies,
`cargo fetch --locked --offline` and `CHIBI_SCHEME` pointing at a clean
checkout of the pinned revision. The changes through `6e3577e91` add
packaging, CI, documentation and a Common Lisp reader check. At
`fe2797b4f` the Python test accepts the older division-by-zero wording
from CPython 3.12 and 3.13 while checking Evergreen's exact output.
The compiler, runtime and language sources are identical from
`d74ca24a2` through `fe2797b4f`. The [final hosted language run](https://github.com/atgreen/evergreen/actions/runs/52840012328)
passed both `make test-lisps` and `make test-egpy`.

## What the binaries share

Each executable ran alone in a temporary directory with a new home and
`PATH=/nonexistent`. Each defined a function at a terminal and called it
at the next prompt, read a file, preserved arguments including an empty
string and returned status 1 with a line and column for a bad call.
The only ELF dependencies observed were the system loader, libc and libgcc.

| File in `target/release` | Bytes in the local default build | Example result |
| --- | ---: | --- |
| `egcl` | 54,445,200 | `(add2 40)` returned `42` |
| `egscm` | 60,962,736 | [Closure](../../examples/scheme/adder.scm) printed `42` |
| `egclj` | 59,333,936 | [Vector update](../../examples/clojure/vector.clj) printed `[40 42 :ok]` |

[Binary inspection](compiler.py) compared the complete runtime against
`egcl-bootstrap` and the embedded compiler unit across all three files.
These local SHA-256 values identify the measured build. Build paths,
tools and release settings can change the bytes.

| Shared component | Bytes | SHA-256 |
| --- | ---: | --- |
| Runtime | 9,080,736 | `f853233841a55910ae41e4b84523f9d24d9451b148a71bdb980413f931728bc0` |
| Compiler unit | 41,289,888 | `18b6d534459cd96ddffab27355c97b4ba0f6bfab38c8bb38e27add88a6ca0772` |

All three resolved `EMIT-CORE-T1` to body 7005, `BUILD-ASSIGNED-MACHINE`
to 8564, `EMIT-ASSIGNED-X64` to 9343 and `COMPILE-LINKED-T2` to 8970.
The language definitions and entry points live in separate saved heaps.
The [Core truth test](truth.py) checked nine conditions in two native
tiers. The real readers also distinguish Scheme's true empty list,
Clojure's false `nil` and `false`, and Common Lisp's true zero.

[Automatic recovery](recovery.py) checked the same function within each
language. It started in the baseline compiler (T1), became hot enough for
the optimizer (T2), survived full garbage collection and returned to T1
after eight distinct large integers broke a small-integer assumption.
Recording the previous input before addition detects duplicated writes.
Each result retained the captured 40. EGCL kept its definition path and
offset. Scheme and Clojure kept the original error location at all stages.

## Language checks

* Scheme ran all 1,325 checks from Chibi
  `56295fae015e25f790f6a71b8ae64643ec663df0` in each of T1, T2 and
  automatic mode. The adapter also compared results with live Chibi.
  All 557 export entries across 16 libraries matched the expected lists.
  This [suite](README.md#r7rs-small-tests) cannot establish exhaustive
  R7RS-small conformance.
* [Continuation tests](continuations.py) resumed saved work more than once
  after return, collection and a tier change. They checked multiple values,
  exceptions and the order of `dynamic-wind` callbacks. The
  [escape example](../../examples/scheme/escape.scm) printed `(42 100)`.
* [Tail calls](scheme-tail.py) alternated one and seven arguments under a
  2 MiB stack limit. From 10,000 to ten million calls the answer stayed
  42, peak pending work stayed at one, the final native frame count was
  eight and the stack mapping stayed at 132 KiB. Live memory after GC
  grew from 8,693,216 to 8,867,440 bytes in each mode. The non-tail control
  grew from two to 65 pending calls. Mapping size has page granularity.
* Native Clojure ran a ten-million-step `loop/recur` on a 2 MiB stack.
  The [vector test](clojure-vectors.py) retained old versions across GC.
  Mean bytes allocated per update rose from 513 at size 32 to 1,329 at
  size 32,769, in steps at tree boundaries. The [map tests](clojure-maps.py)
  covered collisions and equal keys. The 28 reference groups used JVM Clojure
  1.12.5, including forced transaction retry and worker failures.
  The [concurrent example](../../examples/clojure/histogram.clj) printed
  `[[cedar 2] [fir 4] [pine 2]]`. The [native dialect](README.md#native-clojure)
  excludes Java interop and arbitrary JVM libraries.
* [Word counts](words.py) matched an independent Python counter byte for
  byte on four UTF-8 inputs. The sample had ten rows ending in `雪 2`.
  The [Python preview](README.md#native-python) also participates in
  recovery and word counts. Its additional command is `make test-egpy`.

## Linux distributions

The [package run](https://github.com/atgreen/evergreen/actions/runs/52840012017)
at `fe2797b4f6a2b208d2cae498ad64c08f5d25f319` built four RPMs, four DEBs,
four compressed archives and one shared source RPM. The
[build and install guide](../../packaging/linux/README.md) includes the
offline rebuild and verification commands. Use the combined
`egcl-linux-x86_64` artifact. It expires after 30 days.

Fedora 44 rebuilt the RPMs from the source RPM with networking disabled.
The Ubuntu 24.04 and Fedora 44 checks ran the Scheme, Clojure and Python
examples before installing Common Lisp, then exercised EGCL diagnostics
and ASDF. The downloaded inventory contained exactly the 13 expected
files plus `SHA256SUMS`. All 13 hashes matched. The [standalone checks](standalone.py)
passed on binaries extracted from the downloaded RPMs, DEBs and tarballs.
The four DEB executables matched their tarball copies byte for byte.
These are unsigned test builds for Linux x86-64. No release was published.

## Common Lisp regressions

The [baseline](README.md#egcl-reference-measurements) was
`21d88cd4022b4e54e7729e40fbd7218b80d849c2`. The local host used Linux
7.3.9 x86-64, Intel Core Ultra 7 255H, SBCL 2.6.11, Rust/Cargo 1.94.1,
GCC 16.2.1 and OpenJDK 27.0.1.1. Local regression builds used the default
sparse profiling configuration. The full `test-all` run used a source
export at `9e649fc05` with the decoder change from `d74ca24a2` applied.
A directory comparison confirmed the same ABI, compiler, runtime, Lisp
library and regression sources. The only Makefile difference was the
help text for `make packages`.

```sh
make
make -k -j4 test-all
EGCL_GOLDEN_JOBS=2 make test-golden
cargo test --release --locked --offline --lib --bin egcl-bootstrap --bin egclctl --test abi --test heap --test templates
tests/targets/run.sh --linux-x64-only
tests/targets/jit.sh
make test-ansi ANSI_CHAPTERS=-j2
python3 tests/ansi.py --loop-final-index last --trap-underflow iteration numbers
```

`make test-all` passed. All 122 compiler preview tests ran, and 25
self-hosted modules matched SBCL in T1 and allocated mode. Library,
diagnostics, bootstrap, cold image, ASDF, FFI, sockets, threads and port
interface checks also passed.

All 32 golden comparisons and object verifiers matched on x86-64,
AArch64, s390x, ppc64le and wasm64. No expected hashes changed.
These checks generate and validate objects on the host. Native execution
here covers Linux x86-64 only.

The Rust selection passed 249 library, 17 bootstrap, one diagnostics
client, eight ABI, 20 heap and two template tests. Of five ignored tests,
the JIT probe ran separately with debugger access. The other four are
manual measurements of card pauses, identity lookup, multiple-value
binding and generic arithmetic. The native x86-64 target and JIT probes
passed. The socket checks need loopback access.

At ANSI suite revision `941290a6151b1c0e5ede819739fe5f46d4b3d6b6`,
all 24 chapters finished. The default command exited nonzero with 21,942
passes and 12 failures. A comparison by test name found exactly the same
failures as the original run, `LOOP.1.40` through `LOOP.1.43` and cases
8–11 of both `EXP.ERROR` and `EXPT.ERROR`. The second command passed all
2,287 cases in the two affected chapters with the
[documented choices](../../docs/user/ansi.md).

## Performance comparison

Use [the same script](measure-egcl.sh) from this checkout on both
default builds. Pass the absolute path to each executable in turn.

```sh
tests/languages/measure-egcl.sh 6 /path/to/target/release/egcl
```

CPU 6 was pinned. Each launch starts a new process with a warm filesystem
cache, evaluates `(+ 3 4)`, checks for 7 and exits. Each workload warms
up three times before five measured runs. Takeuchi checks the sum 1,400.
Sort checks a million elements for order and extrema. The measured bytes
include the cost of the allocation snapshots.

The first comparison at `9e649fc05` found a small startup slowdown.
Alternating 80 pairs of individual launches gave medians of 339.00 ms
at baseline and 344.44 ms with the new image support. A build with the
original runtime and updated Lisp sources was within 0.3 ms of the
original in a separate 40-pair comparison. Linux perf showed time
in the native object verifier and its small record decoder. Inlining
the decoder kept the bounds checks intact and reduced median startup
from 345.66 to 340.78 ms in 32 more paired launches on this machine.

After the heavy tests finished, the final comparison ran six batches on
CPU 6 in the order baseline, final, final, baseline, baseline, final.
Each build contributed 48 launches and 15 measured runs per workload.
The table reports medians with minimum and maximum times in milliseconds.

| Measurement | Rebuilt baseline | Final | Allocation per run in both |
| --- | ---: | ---: | ---: |
| Launch through exit | 342.333 (337.077–355.643) | 340.816 (331.751–355.938) | Unmeasured |
| Takeuchi | 53.547 (53.381–53.746) | 53.443 (53.340–53.923) | 1,264 bytes |
| Sort | 176.080 (168.718–198.237) | 172.959 (168.905–180.845) | 16,003,360 bytes |

The rebuilt baseline was 54,434,032 bytes. The final EGCL added 11,168
bytes (0.021%). The original baseline measurement was 192 bytes larger
than the rebuilt baseline. Both builds used fresh sibling directories for
this comparison. No repeatable slowdown remained on this host. The timing
ranges overlap and this machine was shared, so the small differences
provide little evidence of a speedup.

These SHA-256 checksums identify the inputs. The workloads and launch
script are unchanged since baseline. Both builds used the same new driver.

```text
1a87612cbc895b81512dace2b8bc91b2bdaf750c633881eb2dcb857a22c7f16c  bench/apps/workloads/tak/run.lisp
8dad30b87efb28058d5f234f5ef2dee825f8f10e4fbd5e33e7c4005f11493cf9  bench/apps/workloads/sort/run.lisp
d0db8e1789cb6d57055b97155400fa77788505de0399c49663c1fea48e3b2a96  bench/startup/lisp.py
b5db97cbf05336a186989e4da43b4764f530a3725e33fb7379cec18b07c5486c  tests/languages/measure-egcl.sh
```
