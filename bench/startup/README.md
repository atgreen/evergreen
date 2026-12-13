# Mapped REPL startup on Linux x86-64

Run from the repository root after `compiler/bootstrap/build-cold.sh`.
Select an available logical CPU or omit the affinity setting.

```sh
EGCL_BENCH_CPU=4 bench/startup/run.sh 20 >build/startup.csv
```

The driver builds four release binaries in disposable copies of HEAD,
substituting the verifier from 4103cf8 or the working tree. Each has
an ordinary build and a build with exclusive wall timers. The probes
use checked source anchors and never enter the shipping runtime.
Each binary dumps its own matching core from the same cold image.
Build and dump time are excluded.

One warm-up per binary primes the file cache. Each subsequent block
runs each variant once, rotating the order. Every observation launches
a fresh process with PATH set to /nonexistent and an explicit core,
pipes in `(+ 2 3)` followed by EOF, and requires exactly `5` and a
successful exit. The parent measures from immediately before Popen
through receipt of the result line and through wait. The difference
includes pipe scheduling and OS teardown. These are warm-file startup
results, with no inference about disk-cold launches.

The CSV contains nanoseconds. In probe builds, `startup` runs from
entry into the CLI to the REPL input loop, `input` through reading EOF
after the first result, and `shutdown` through dropping both windows
and returning from the CLI. The timers pause the enclosing phase on
entry to a nested phase. `outside` is parent wall time less the three
internal intervals, including process creation, printing the timing
report and final process teardown. Use ordinary builds for latency.
Probe output goes to stderr only after teardown.

Allocation covers explicit window and heap construction, including
the W^X window reservations, helper arena, initial pools and old-space
capacity. Allocations internal to other operations, such as a verifier
hash set, stay charged to that operation. Relocation includes rebuilding
object indexes and updating pointers. Publication includes copying text,
initializing profile storage and changing page protections.

## Results for 4103cf8 and shared stack-map validation

Intel Core Ultra 7 255H, Linux x86-64, logical CPU 4, rustc 1.94.1,
20 blocks. The cold image SHA-256 was
`782dba6e45e57be5e93aa572f864f89df668224643e2d0ab5fb3c27d650e34c6`.
See [raw samples](linux-x64.csv). The earlier 235 ms observation came
from a separate series. The matched baseline here is 208.87 ms.

| Parent timing in ms, ordinary builds | Before | After |
|---|---:|---:|
| Median through first result | 205.81 | 79.45 |
| Median from result to exit | 3.08 | 3.00 |
| Median through exit | 208.87 | 82.52 |
| p95 through exit, nearest rank | 216.74 | 86.02 |

Median paired speedup was 2.52×. All 20 blocks improved. The
instrumented builds took 206.72 and 84.15 ms through exit, respectively.
Timer costs and between-run variation matter for small differences.

| Exclusive phase in ms, probe medians | Before | After |
|---|---:|---:|
| Read and decode cold image and library batch | 5.03 | 4.96 |
| Executable fingerprint | 6.58 | 6.65 |
| Verify stack maps | 124.91 | 4.11 |
| Other verification including checkpoints | 11.86 | 11.29 |
| Allocate windows, pools, helper arena and replacement heaps | 21.14 | 21.07 |
| Link, patch and install literal graph | 2.56 | 2.44 |
| Publish native code | 5.77 | 5.71 |
| Map core and check integrity | 0.52 | 0.52 |
| Relocate heap objects and rebuild indexes | 3.14 | 3.19 |
| Other restore and startup work | 1.79 | 1.78 |
| **Total to input loop** | **183.77** | **61.77** |
| First input including compilation, execution and output | 18.86 | 18.79 |
| Shutdown in runtime | 1.82 | 1.76 |
| Outside CLI timer | 1.83 | 1.81 |

Grouped rows sum the relevant counters per sample before taking the
median. Medians need not add up. The first expression spent 17.58 ms
in the compiler and 0.99 ms copying its unit after the change.

T1 supplies the same immutable live-location slice at every safepoint
in a body. The old verifier allocated a hash set and inserted every
location again at each PC. The verifier now remembers the last validated
slice separately for polls and returns within a single frame check.
Pointer and length must both match. PC order, bounds and site agreement
are still checked at every entry. This preserves the stricter register
rules at return sites.

The helper arena setup and replacement heap construction each cost
about 9.5 ms. Both reserve old space for the compiler. Reusing that
storage requires preserving the original heap until restore succeeds
(eg2-xa3i). The measured linking and publication times give little
reason to change executable storage for this workload.
