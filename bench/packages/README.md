# Package lookup during JSON decoding

Run from the repository root after building each version.

```sh
target/release/egcl <bench/packages/intern.lisp
sbcl --noinform --no-sysinit --no-userinit --script bench/packages/intern.lisp
```

Require INTERN-PASSED. After 40,000 warmup calls each of the three
samples checks 400,000 successful lookups in the keyword package.
This matches the number of object keys in the CL-JSON workload
(5 rounds × 20,000 records × 4 keys). The probe uses existing strings.
The application also parses and converts each key.

## Removing repeated package checks

The reference is 337d1935. The candidate validates the package once
per INTERN hit and uses the compiler world's keyword package identity.
The same lookup still checks which keywords are visible in that world.

On Linux x86-64, four fresh process pairs alternated execution order,
starting with the reference. The probe column reports the third sample
to allow promotion. JSON used the standard five-round workload. The
separate Alexandria workload compiled and loaded the system in a fresh
cache and checked FLATTEN. Both applications used bench/apps/run.py's
sample function, with automatic tiering. All times are seconds.

| Pair | Probe before | Probe after | JSON before | JSON after | Alexandria before | Alexandria after |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 0.4244 | 0.1884 | 14.171 | 12.877 | 1.231 | 1.150 |
| 2 | 0.3520 | 0.1490 | 13.083 | 12.883 | 1.201 | 0.997 |
| 3 | 0.3474 | 0.1437 | 12.957 | 12.607 | 1.001 | 0.912 |
| 4 | 0.3515 | 0.1444 | 13.627 | 12.622 | 0.864 | 1.008 |

The probe and JSON used CPUs 0 and 1 in separate runs. The probe
median fell from 352 to 147 ms and allocation fell from 19,200,000
bytes to zero. SBCL 2.6.10 took 16 ms in one final sample. A noisier
probe run on CPUs 8 and 9 also improved (588 to 264 ms). Alexandria
on CPUs 4 and 5 improved in three pairs but regressed in the fourth.
Its median fell from 1.101 to 1.003 seconds. Shared load limits precision.

Before the change, 241 of 4,349 perf samples included TARGET-INTERN,
all under the decoder's key handler. The estimated saving from removing
redundant package checks was up to 0.49 seconds. Afterward, 112 of
4,138 samples included TARGET-INTERN. Scaling each share by its
corresponding unprofiled median suggests about 0.40 seconds saved.
These are inclusive stacks. Adding hash lookup time again would count
some samples twice. JSON fell from 13.355 to 12.750 seconds (4.5%).
About 0.21 seconds of that difference remains unexplained. The probe,
profile and application measurements are separate estimates.

## Checking temporary bindings

Run `target/release/egcl <bench/packages/progv.lisp` and require
BIND-PASSED. Each sample binds an existing symbol one million times
and checks the sum and the restored value. Until a symbol is imported
into the keyword package, an existing writable cell rules out a keyword.
After an import, validation must check the live package even for symbols
that already had a value before the import.

Here the reference is ae5935ac. Pair order alternated as above. The
probe used CPUs 10 and 11 and the fourth timed sample. Each timed
sample allocated 48 MB with either build. JSON used CPUs 0 and 1.

| Pair | Probe before | Probe after | JSON before | JSON after |
| --- | ---: | ---: | ---: | ---: |
| 1 | 0.3732 | 0.1667 | 12.848 | 13.147 |
| 2 | 0.4340 | 0.1680 | 13.608 | 12.378 |
| 3 | 0.2746 | 0.1701 | 13.479 | 12.536 |
| 4 | 0.2753 | 0.1664 | 12.923 | 12.623 |

The probe median fell from 324 to 167 ms. The JSON median fell from
13.201 to 12.579 seconds, including one slower pair. Only 102 of
4,138 reference samples had %SELF-VALUED-P on the stack, equivalent
to about 0.33 seconds. The measured difference exceeds that estimate.
Shared load and sampling variability limit attribution.

## Reading temporary and global bindings

```sh
target/release/egcl <bench/packages/reads.lisp
EGCL_AUTO_T2=0 target/release/egcl <bench/packages/reads.lisp
sbcl --noinform --no-userinit --no-sysinit --non-interactive \
  --eval '(declaim (optimize (speed 3) (safety 1)))' --load bench/packages/reads.lisp
```

Require READS-PASSED. COST gives the expected value (1 for global,
2 for dynamic), CATCH depth, symbol count, repetitions, elapsed ticks
and ticks per second. Each sample sums 500,000 reads. Timing excludes
binding, control setup and checksum verification. The caller checks
restoration after PROGV. Use the median of the last three of five
samples. The sixteen symbols share a print name but have distinct
identities.

On Linux x86-64, a separate counter build at 8a0a9444 subtracted
setup-only totals from a checked CL-JSON run with the same warm
compiled-file cache. There were 35,370,173 value reads. Of those,
32,870,155 used movable symbols and 17,135,045 found a temporary
binding. The eight-entry cache missed 8,301,154 times. The stacks
at those misses contained 269,844,709 records in total. A lookup
can stop early, so this is an upper bound on records examined.
Increasing the cache to 32 entries still left 6,201,656 misses.
YASON had 1,380,034 value reads and only 69 movable cache misses.

A single linked list of movable bindings removed the dependence on
CATCH depth but slowed shallow reads with sixteen active bindings
from about 33 to 45 ns. Splitting the Rust entry point to reduce
register saves made little difference in the simple read loop.
Expanding the Lisp check into both callers lost all four YASON pairs.
The selected implementation indexes active bindings by address and
links only the records in each bucket.

A separate jitdump showed READ-VALUES and %CURRENT-VALUE installed
at T2 while %SYMBOL-VALUE remained at T1. Both tiers of %CURRENT-VALUE
still call the symbol helper at execution offset 312 and the control
helper at offset 160 for the registry. SBCL 2.6.10 loaded a symbol
index, read the thread slot, compared it with -1 and conditionally
loaded the global value before checking for an unbound variable.
The table uses automatic promotion, not a guarantee of T2 throughout.

Nanoseconds per read including loop overhead on CPUs 6 and 7.
Each EGCL column averages two process medians taken in opposite order.
The one SBCL process ran between the pairs. Its clock resolves about
2 ns per read at this sample size. The machine was under load.

| Value | Symbols | Depth | Auto before | Auto after | T1 before | T1 after | SBCL |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Global | 1 | 0 | 68.3 | 68.5 | 67.9 | 68.5 | 10.0 |
| Local | 1 | 0 | 73.9 | 67.6 | 68.9 | 68.4 | 10.0 |
| Global | 16 | 0 | 67.4 | 45.5 | 62.7 | 48.7 | 4.0 |
| Local | 16 | 0 | 58.9 | 47.0 | 60.4 | 51.0 | 4.0 |
| Global | 16 | 64 | 107.1 | 40.3 | 111.0 | 48.6 | 4.0 |
| Local | 16 | 64 | 106.0 | 41.3 | 109.9 | 50.0 | 4.0 |

With the new index, the same number of movable reads visited
22,035,055 bucket records. The 224 index rebuilds scanned 8,631
records in total. YASON had 62 rebuilds scanning 867 records.
Those diagnostic counts were collected separately from timing.

Application seconds on the same shared host, relative to 8a0a9444.
The usual five-round JSON workload ran on CPUs 2 and 3. The checked
[YASON workload](../dispatch/README.md) ran on CPUs 4 and 5. Each
pair used fresh processes with automatic tiering. Order alternated.

| Pair | JSON before | JSON after | YASON before | YASON after |
| --- | ---: | ---: | ---: | ---: |
| 1 | 16.1109 | 15.2945 | 2.4806 | 2.4484 |
| 2 | 15.3690 | 15.1458 | 2.3635 | 2.3882 |
| 3 | 15.3582 | 15.0451 | 2.3846 | 2.4081 |
| 4 | 15.2872 | 15.1317 | 2.3695 | 2.3839 |

JSON improved in all four pairs. Its median fell from 15.364 to
15.139 seconds (1.5%). That is about 6.8 ns per movable read
if the entire difference came from reads. The larger savings at
depth 64 cannot be applied to all calls. YASON rose from 2.377
to 2.398 seconds (0.9%), with three slower pairs. Its old cache
already served almost all movable reads. The change trades a larger
index per active control chain for less sensitivity to stack depth.

## Reading an image special directly on x86-64

A call to `SYMBOL-VALUE` can do two lookups. In the installed
`%CURRENT-VALUE`, the first reads the requested cell. The second
reads the package registry to check whether keyword adoption could
have changed the answer. Before f39aa2b5 both crossed into Rust.

The shared T1 and T2 emitter now checks an eight-slot table on the
active control chain for a known image special. Only an exact match
can supply the address of the global word. The code reads the word
again on every hit so another thread's update remains visible.
Binding the symbol clears the slot. Root walks and stack switches
clear the table. Misses and the unbound marker use the old helper.
Disassembly of both tiers showed the guarded load and the remaining
call through offset 0x138 for the requested cell.

For [reads.lisp](reads.lisp), each number below is the median of the
last three scans in one process, in ns per read. Each scan reads 16
movable symbols 31,250 times at depth zero. The two runs reversed
engine order on CPUs 4 and 5. The improvement even for locally bound
symbols comes from the shared registry read.

| Mode | Binding | e207ecfb | f39aa2b5 | SBCL |
| --- | --- | ---: | ---: | ---: |
| Automatic | Global | 28.16 / 27.27 | 21.39 / 21.72 | 2.00 |
| Automatic | Local | 27.96 / 28.06 | 22.98 / 21.72 | 2.00 |
| T1 | Global | 31.04 / 30.11 | 24.01 / 24.51 | 2.00 |
| T1 | Local | 32.63 / 30.96 | 24.93 / 25.30 | 2.00 |

Application times in seconds compare the same revisions in fresh
processes with automatic tiering. Order alternated within each
workload. CL-JSON used five rounds on CPUs 0 and 1, and YASON used
CPUs 2 and 3. The host was shared.

| Pair | JSON before | JSON after | YASON before | YASON after |
| --- | ---: | ---: | ---: | ---: |
| 1 | 15.5204 | 15.0177 | 2.5265 | 2.4684 |
| 2 | 15.2300 | 14.7347 | 2.4818 | 2.4513 |
| 3 | 15.1781 | 15.0777 | 2.4039 | 2.3634 |
| 4 | 15.4780 | 15.3204 | 2.3520 | 2.3633 |

CL-JSON improved in four pairs. Median time fell from 15.354 to
15.048 seconds (2.0%). The matching SBCL harness ran immediately
afterward on the same CPUs in 1.6863, 1.6880, 1.7271 and 1.6942
seconds. EGCL still took 8.90 times the SBCL median. YASON improved
in three pairs, from 2.443 to 2.407 seconds at the median (1.5%).

An earlier prototype also cleared the parent cache at worker startup.
It won three JSON pairs but lost one 15.2715 to 17.0412 seconds.
YASON split evenly. The final build leaves the parent's private
cache alone. These samples support a small gain on CL-JSON. The
YASON effect is less certain. Compare only within each experiment
because host load varies.
