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

## Repeated reads of movable symbols

At 0d2456f4 both x86-64 tiers check the [active control
chain](../../docs/developer/abi.md#reading-special-variables-on-linux-x86-64)
before building the argument buffer for `%READ-CELL`. The extra 512
bytes per chain hold 32 symbol and value pairs. A global hit still
reads the symbol's atomic word. A local hit selects the current
binding. In both cases an unbound marker selects the caller's default.

The same 16-symbol probe at depth zero took 21.34 / 21.31 ns for
global reads and 21.81 / 22.15 ns for local reads before the change.
With automatic promotion these fell to 17.53 / 16.45 and 16.97 /
17.08 ns respectively. With T1 alone they fell from 24.26 / 24.21
and 25.06 / 24.82 to 20.63 / 20.81 and 20.26 / 20.18 ns.
SBCL took about 2 ns in both cases.

A separate instrumented run counted helper calls, subtracting a
setup-only process. Of 35,370,173 CL-JSON reads, 6,702,158 still
reached the helper. These included 2,500,018 image symbols and
4,202,140 movable symbols. YASON still called the helper 1,080,096
times, only 69 for movable symbols. Saving about 5 ns on 28.7 million
CL-JSON hits predicts roughly 0.14 seconds, before miss overhead.

The five-round benchmark ran in fresh processes on CPUs 0 and 1.
The first four pairs were effectively tied by median. The second
four reversed the starting order. Times are seconds.

| Pair | e38559cd | 0d2456f4 |
| --- | ---: | ---: |
| 1 | 15.0282 | 14.9310 |
| 2 | 14.8259 | 14.7124 |
| 3 | 14.7924 | 15.4116 |
| 4 | 14.7691 | 14.7062 |
| 5 | 15.1919 | 14.8651 |
| 6 | 15.1561 | 15.2595 |
| 7 | 15.2278 | 14.7667 |
| 8 | 14.6939 | 14.7156 |

Five pairs improved. The median paired saving was 0.080 seconds.
The difference of medians was 0.111 seconds (14.927 to 14.816,
0.7%). Host variation exceeds the estimated effect in some pairs.
YASON on CPUs 2 and 3 split evenly. Its median rose 0.6% from
2.384 to 2.397 seconds. The small expected saving on 300,000
movable reads is below the observed variation.

| YASON pair | e38559cd | 0d2456f4 |
| --- | ---: | ---: |
| 1 | 2.5151 | 2.4494 |
| 2 | 2.3454 | 2.4252 |
| 3 | 2.3344 | 2.3581 |
| 4 | 2.4227 | 2.3698 |

## Cumulative comparison at 0d2456f4

Both EGCL builds were rebuilt for this comparison. The original
came from a fresh archive of eeef5066. All runs used fresh processes
in alternating order on the same shared Linux x86-64 host (Intel
Core Ultra 7 255H, SBCL 2.6.10). The standard five-round CL-JSON
workload ran on CPUs 4 and 5. The three-encode YASON workload ran
on CPUs 2 and 3. Other validation jobs ran concurrently. Compare
within each experiment because the earlier pairs used different CPUs.

| Workload | Run | eeef5066 (s) | 0d2456f4 (s) | SBCL (s) |
| --- | ---: | ---: | ---: | ---: |
| CL-JSON round trip | 1 | 21.1752 | 15.2011 | 1.7143 |
| CL-JSON round trip | 2 | 20.1538 | 15.4323 | 1.7020 |
| CL-JSON round trip | 3 | 20.1138 | 15.4216 | 1.7394 |
| CL-JSON round trip | 4 | 20.2370 | 14.6913 | 1.6866 |
| YASON encoding | 1 | 2.8812 | 2.3505 | 0.0500 |
| YASON encoding | 2 | 2.9139 | 2.3746 | 0.0430 |
| YASON encoding | 3 | 2.8847 | 2.3532 | 0.0450 |
| YASON encoding | 4 | 2.9061 | 2.3882 | 0.0470 |

CL-JSON fell from 20.195 to 15.311 seconds at the median, down
24.2%. SBCL took 1.708 seconds. This closes 26.4% of the original
gap and leaves an 8.96× ratio. A further 5.21 seconds would reach
the first milestone on this host. YASON fell from 2.895 to 2.364
seconds, down 18.4%. SBCL took 0.046 seconds. This closes 18.7%
of that gap and leaves a 51.4× ratio.

A separate 499 Hz user CPU profile on CPUs 12 and 13 recorded
7,810 samples between BENCH-READY and BENCH-DONE. Of these, 511
belonged to the T2 worker. Perf reported no lost events. The
renderer retained 7,808 stacks with median depth 19 and maximum
depth 47. Only 5,384 included RUN. There were 1,116 single-frame
stacks and 5,384 with at least one unmapped frame, including 55
unmapped leaves. Treat caller attribution as incomplete.

The largest observed paths include ENCODE-JSON through generic
dispatch (2,945 stacks) and DECODE-JSON-OBJECT (2,273). Fixed
decimal formatting appeared in 431 stacks. GET-OUTPUT-STREAM-STRING
and REPLACE accounted for 147 and 121 leaf samples respectively.
These counts locate work. Inclusive counts overlap and cannot be
added to estimate savings.

## Single special bindings on x86-64

Run [bind.lisp](bind.lisp) through each executable. Require BIND-PASSED.
The test times five batches of 500,000 LET bindings after 100,000
warmup calls. Each iteration calls a non-inlined reader and adds its
result to a checksum. The final read checks restoration.

```sh
target/release/egcl <bench/packages/bind.lisp
EGCL_AUTO_T2=0 target/release/egcl <bench/packages/bind.lisp
sbcl --noinform --no-sysinit --no-userinit --script bench/packages/bind.lisp
```

At 64c0610b the resident compiler passes a symbol and a value
directly to the control helper. Before this change each binding
allocated a three-element vector and pushed a PROGV group marker.
The [PROGV probe](progv.lisp) still exercises the separate path
for a runtime list of symbols.

Median elapsed times on CPUs 6 and 7 of a shared Linux x86-64 host
were 82.860 to 28.865 ms with automatic promotion and 78.075 to
30.967 ms with T1 alone. Both modes eliminated 24,000,000 bytes
per batch. SBCL 2.6.10 took 12 ms at the median (6 to 17 ms).

Separate TIME runs of five CL-JSON rounds allocated 1,972,082,704
bytes before and 1,876,081,744 after. The difference corresponds
to 2,000,020 vectors of 48 bytes each. At the probe's 108 ns
saving per binding that predicts about 0.216 seconds saved.
YASON binds *READ-DEFAULT-FLOAT-FORMAT* for each float. Its
[decimal workload](../numbers/yason-decimals.lisp) fell from
154,541,728 to 151,661,728 bytes, exactly 60,000 vectors. That
predicts only 0.0065 seconds saved. The [integer workload](../dispatch/yason.lisp)
uses the integer method and stayed at 396,247,504 bytes.

The first prototype used a separate runtime branch for relocated
symbols. Across four alternating pairs it reduced median CL-JSON
time from 13.728 to 13.546 seconds, winning three pairs. Decimal
YASON fell from 1.028 to 0.995 seconds in four wins. Integer YASON
rose from 2.375 to 2.386 seconds. The final version shares
validation and binding code with the existing runtime paths.

The following runs compare the final build to the 0c367678 executable
(the intervening commits changed tests and documentation). Each row
uses fresh processes with automatic promotion, starting in column
order and reversing on alternate rows. CL-JSON used CPUs 0 and 1.
Both YASON workloads used CPUs 2 and 3. Concurrent tests changed
host load. We repeated both YASON workloads in reverse starting order after
the first four noisy pairs. All times are seconds.

| Workload | Pair | 0c367678 | 64c0610b | SBCL |
| --- | ---: | ---: | ---: | ---: |
| CL-JSON | 1 | 16.0056 | 13.9782 | 1.7123 |
| CL-JSON | 2 | 13.6561 | 13.5068 | 1.7170 |
| CL-JSON | 3 | 13.8234 | 16.1460 | 1.7189 |
| CL-JSON | 4 | 13.7324 | 13.4501 | 1.7033 |
| YASON integers | 1 | 2.3869 | 2.5379 | 0.0470 |
| YASON integers | 2 | 2.3879 | 2.5122 | 0.0520 |
| YASON integers | 3 | 2.3835 | 2.3909 | 0.0470 |
| YASON integers | 4 | 2.3533 | 2.3927 | 0.0470 |
| YASON integers | 5 | 2.3769 | 2.4714 | 0.0450 |
| YASON integers | 6 | 2.3875 | 2.4315 | 0.0530 |
| YASON integers | 7 | 2.4174 | 2.4808 | 0.0460 |
| YASON integers | 8 | 2.4206 | 2.3991 | 0.0450 |
| YASON decimals | 1 | 1.4141 | 1.2620 | 0.0780 |
| YASON decimals | 2 | 1.1571 | 1.2818 | 0.0540 |
| YASON decimals | 3 | 1.1682 | 1.1857 | 0.0530 |
| YASON decimals | 4 | 1.0374 | 1.0564 | 0.0630 |
| YASON decimals | 5 | 1.0302 | 1.0412 | 0.0520 |
| YASON decimals | 6 | 1.1592 | 1.1683 | 0.1180 |
| YASON decimals | 7 | 1.3430 | 1.0307 | 0.1700 |
| YASON decimals | 8 | 1.0564 | 1.0086 | 0.0510 |

| Workload | Faster pairs | Before | After | SBCL | After / SBCL | Gap closed |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| CL-JSON | 3/4 | 13.7779 | 13.7425 | 1.7146 | 8.01× | +0.29% |
| YASON integers | 1/8 | 2.3872 | 2.4515 | 0.0470 | 52.16× | -2.75% |
| YASON decimals | 3/8 | 1.1581 | 1.1123 | 0.0585 | 19.01× | +4.16% |

The CL-JSON median saving was 0.035 seconds, about 0.18 seconds
short of the projection. Two pairs differed by over two seconds
in opposite directions. Decimal YASON won only three pairs despite
the lower median. Its median process CPU time fell from 1.080 to
1.070 seconds. Both elapsed time estimates are uncertain.

Integer YASON slowed in seven pairs. Its median process CPU time
rose from 2.453 to 2.489 seconds, so scheduling delays alone may
not explain the difference. The allocation count did not change.
The cause remains unresolved. These runs establish the allocation
saving for special LET and the speedup in the binding loop. They
provide weak evidence for an application speedup.

## Reading a known symbol in resident code

At 86f349ee live code and saved files use the same variable reader.
A bound cell usually needs one Lisp frame. An unbound marker or
keyword adoption in the active registry sends the request through
SYMBOL-VALUE. Explicit SYMBOL-VALUE calls keep their argument checks.

```sh
target/release/egcl <bench/packages/resident.lisp
EGCL_AUTO_T2=0 target/release/egcl <bench/packages/resident.lisp
sbcl --noinform --no-sysinit --no-userinit --script bench/packages/resident.lisp
```

Require RESIDENT-PASSED. After a warmup the loop alternates global
and local reads with two million additions each. On CPUs 6 and 7
the median nanoseconds per iteration across five samples were

| Mode | Binding | 64c0610b | 86f349ee | SBCL |
| --- | --- | ---: | ---: | ---: |
| Automatic | Global | 31.81 | 19.28 | 6.00 |
| Automatic | Local | 29.81 | 17.48 | 6.00 |
| T1 | Global | 27.33 | 17.40 | 6.00 |
| T1 | Local | 27.79 | 19.55 | 6.00 |

If all 35.37 million reads counted in the earlier CL-JSON study
saved 12 ns, the saving would be about 0.42 seconds. This overstates
coverage because explicit calls and closed image reads take other
paths. Four fresh processes per build ran with automatic promotion
on shared x86-64 Linux and SBCL 2.6.10. Order alternated from left
to right in the first row of each workload. CL-JSON ran on CPUs 0
and 1 and YASON on CPUs 2 and 3. Times are seconds.

| Workload | Pair | 64c0610b | 86f349ee | SBCL |
| --- | ---: | ---: | ---: | ---: |
| CL-JSON | 1 | 14.8598 | 13.4818 | 1.7757 |
| CL-JSON | 2 | 13.5504 | 13.5030 | 1.7513 |
| CL-JSON | 3 | 13.3785 | 13.6081 | 1.7340 |
| CL-JSON | 4 | 13.5974 | 13.4305 | 1.7205 |
| YASON integers | 1 | 2.5127 | 2.4568 | 0.0470 |
| YASON integers | 2 | 2.6024 | 2.7211 | 0.0540 |
| YASON integers | 3 | 2.4035 | 2.3927 | 0.0440 |
| YASON integers | 4 | 2.4113 | 2.3686 | 0.0470 |
| YASON decimals | 1 | 1.0236 | 0.9956 | 0.0500 |
| YASON decimals | 2 | 1.0519 | 1.0573 | 0.0500 |
| YASON decimals | 3 | 1.0437 | 1.0413 | 0.0520 |
| YASON decimals | 4 | 1.0309 | 1.0275 | 0.0520 |

| Workload | Faster pairs | Before | After | SBCL | After / SBCL | Gap closed |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| CL-JSON | 3/4 | 13.5739 | 13.4924 | 1.7426 | 7.74× | +0.69% |
| YASON integers | 3/4 | 2.4620 | 2.4247 | 0.0470 | 51.59× | +1.54% |
| YASON decimals | 3/4 | 1.0373 | 1.0344 | 0.0510 | 20.28× | +0.29% |

The observed CL-JSON saving was 0.082 seconds at the median.
Workload coverage and run variation leave most of the projection
unexplained. Integer YASON process CPU time barely moved (2.468 to
2.467 seconds). Decimal YASON CPU time fell from 1.064 to 1.047
seconds. Neither comparison establishes a reliable elapsed time gain.

A separate perf recording retained 4,123 stacks, 2,908 with RUN.
The new T2 reader had 88 leaf samples. Of 87 RUN stacks containing
pop_value, at least 19 included SUBSEQ immediately above the
runtime operation. The helper also drains argument packets. A
sample there cannot by itself identify a multiple-value return.

## Comparing the special read in generated code

From the repository root with a release build, run
`python3 bench/packages/assembly.py > resident-assembly.txt`.
This requires x86-64 Linux, SBCL and GNU objdump. The script runs
the same SUM-CURRENT definition on both implementations, checks
promotion and exercises a local binding in EGCL. Its EGCL listings
use offsets from the start of each function. Addresses printed for
external references by objdump are relative to this artificial base.

With 67f55f27 and SBCL 2.6.10 the loop in resident.lisp contains
the following SBCL sequence for the special read. Addresses are
replaced by names here.

```asm
mov   edi, [tls_index]
mov   rdi, [rdi+r13]
cmp   rdi, -1
cmove rdi, [global_value]
cmp   dil, 9
je    unbound
```

EGCL T2 saves the limit and index at offsets 0x47 and 0x4b,
passes the symbol and calls the reader at 0x70. It reloads the
total, limit and index at 0x7c through 0x84. In the reader,
0x68 through 0x91 select a binding cache slot, check its symbol
and select a local or global value. Even on a hit with a bound
value, the code starting at 0x108 looks up the registry and calls
its adopted-keyword accessor at 0x16a. This protects the case
where a previously bound symbol becomes a keyword through import.
Dropping the check would break that case.

SBCL reports 174 bytes for SUM-CURRENT. EGCL emits 497 bytes
for SUM-CURRENT and 477 for the shared reader. Those sizes include
error and fallback paths. SBCL also calls generic arithmetic inside
the loop. The timings above include addition and loop control, so
the difference cannot all be charged to the special read. A useful
experiment would keep the adoption guard and move the common
binding lookup into the caller, then measure the same loop and
the JSON workloads again.

## T2 inline reads in resident callers

Commit 8e3f9199 recognizes a direct link to the immutable reader
and verifies the argument came from a symbol instruction. On a
cache hit the caller selects the local or global word. Pinned
symbols, collisions, unbound cells and reads after keyword adoption
use the mapped call. One adoption disables the shortcut for that
image. The ABI changed to share this flag between threads.

The first build passed the interactive test but had **zero** inline
reads in the timed CL-JSON functions. During a long request the
worker receives a smaller description of the function. Commit
e6c01cd6 includes the same immutable import identities there.
The long-input regression checks the machine code for that case.

### Warming the caller

Run `taskset -c 12,13 python3 bench/packages/assembly.py --egcl PATH`
with each release executable on Linux x86-64. The script waits for
SUM-CURRENT to reach T2. Each EGCL entry is the median elapsed time
per iteration for eight requests with two million iterations each.
It includes one REPL round trip per request. SBCL 2.6.10 uses the
five internal TIME measurements per binding in resident.lisp.
The shared machine was busy, so compare adjacent runs. These figures
include arithmetic and loop control. They do not isolate load latency.

| Order | EGCL build | Global ns | Local ns | SBCL global ns | SBCL local ns |
| ---: | --- | ---: | ---: | ---: | ---: |
| 1 | 67f55f27 | 29.13 | 29.45 | 12 | 12 |
| 2 | e6c01cd6 | 8.64 | 9.01 | 12 | 12 |
| 3 | e6c01cd6 | 8.72 | 8.64 | 12 | 13 |
| 4 | 67f55f27 | 29.10 | 29.03 | 12 | 13 |

The loop body grew from 497 to 572 bytes. The hit skips two calls,
including the registry accessor. The original call and its root
map remain available on a miss. At 0x68 the new code loads the
address of the adoption flag. At 0x83 it compares the cache key.
At 0x9d CMOVE selects the global word when there is no local binding.
At 0xa6 a bound value branches over the reader call.

### Application coverage

In separate 499 Hz user CPU profiles the reader appeared in 219 of
5,380 RUN stacks before the live worker fix and 114 of 6,296 after
it (4.07% to 1.81%). The final jitdump contained 42 fast paths in
14 T2 JSON functions. DECODE-JSON-STRING had seven, and
STRING-STREAM-ACCUMULATOR-ADD had two. These are static sites,
not dynamic execution counts. Even eliminating the entire sampled
reader cost could explain only a small fraction of the SBCL gap.

Four fresh processes per engine ran each workload with automatic
promotion on CPUs 0 and 1 for CL-JSON and 2 and 3 for YASON.
The column order reversed each round. Timings are elapsed seconds.

| Workload | Pair | 67f55f27 | e6c01cd6 | SBCL |
| --- | ---: | ---: | ---: | ---: |
| CL-JSON | 1 | 14.2472 | 14.5259 | 1.8284 |
| CL-JSON | 2 | 13.5327 | 14.3439 | 1.9316 |
| CL-JSON | 3 | 13.7701 | 13.3746 | 1.6969 |
| CL-JSON | 4 | 14.7353 | 14.6570 | 1.7628 |
| YASON integers | 1 | 2.9446 | 2.6690 | 0.0500 |
| YASON integers | 2 | 2.5507 | 2.8155 | 0.0470 |
| YASON integers | 3 | 2.5898 | 2.8679 | 0.0470 |
| YASON integers | 4 | 2.6319 | 2.6930 | 0.0520 |
| YASON decimals | 1 | 1.3058 | 1.1014 | 0.0500 |
| YASON decimals | 2 | 1.3897 | 1.0853 | 0.0520 |
| YASON decimals | 3 | 1.1515 | 1.1009 | 0.0560 |
| YASON decimals | 4 | 1.0880 | 1.1988 | 0.0800 |

| Workload | Faster pairs | Before | After | SBCL | After / SBCL | Gap closed |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| CL-JSON | 2/4 | 14.0086 | 14.4349 | 1.7956 | 8.04× | -3.49% |
| YASON integers | 1/4 | 2.6108 | 2.7542 | 0.0485 | 56.79× | -5.60% |
| YASON decimals | 3/4 | 1.2287 | 1.1012 | 0.0540 | 20.39× | +10.85% |

CL-JSON and integer YASON elapsed medians regressed by 3.0% and
5.5%. Decimal YASON improved by 10.4%, but its median process CPU
time only fell from 1.073 to 1.068 seconds. Integer YASON CPU time
rose from 2.432 to 2.465 seconds. The application results are mixed.

A second CL-JSON run on CPUs 0 and 1 recorded Linux process CPU
time (user plus system ticks in /proc/PID/stat) around the same
GO and BENCH-DONE markers, including worker time. This run
alternated only the two EGCL builds. Times are seconds.

| Pair | Before elapsed | After elapsed | Before CPU | After CPU |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 13.5448 | 13.4072 | 13.57 | 13.30 |
| 2 | 13.5351 | 13.2419 | 13.46 | 13.27 |
| 3 | 13.4066 | 13.1841 | 13.47 | 13.31 |
| 4 | 15.5940 | 13.1732 | 13.60 | 13.33 |
| Median | 13.5400 | 13.2130 | 13.52 | 13.305 |

The median CPU saving was 0.215 seconds (1.6%). All four pairs
used less CPU. The elapsed results changed direction between runs,
so these data support a modest CPU saving with uncertain wall time.

### Protected package identity and PROGV on Linux x86-64

At ef5ba028, 392 of 5,276 sampled CL-JSON RUN stacks included
TARGET-INTERN. Of those paths, 137 samples passed through
PUBLIC-PACKAGE-NAME under REQUIRED-TARGET-PACKAGE. Its T1 code had
indirect calls at offsets 0x60, 0x8a, 0xe8 and 0x112 for the two
registry accessors and their hash lookups. SBCL 2.6.11's %INTERN
calls %FIND-SYMBOL at offset 0x23. In d7c4320a an exact match with
the protected keyword package skips both registry probes. The world
visibility check and live symbol lookup remain. In four alternating
pairs of 400,000 hits the elapsed median fell from 99 to 64 ms
(last sample per process). SBCL took 7 ms. The new profile after
ab373a14 included TARGET-INTERN in 104 of 1,895 RUN stacks.

For the [binding probe](progv.lisp), SBCL emits the binding walk
inside BIND-VALUES. EGCL builds a vector and enters the runtime.
In 786751ad the x86-64 control handler calls Objects::read for the
count, then once per symbol and value and once to detect the end.
In a820bff2 the handler borrows a checked vector once. The loop
loads successive words directly. Reproduce the comparison with

```sh
sbcl --noinform --no-userinit --no-sysinit --non-interactive \
  --load bench/packages/progv.lisp --eval "(disassemble 'bind-values)"
objdump -Cd target/release/egcl | sed -n '/<egcl_runtime::code::control::control>:/,/^$/p'
```

Elapsed ns per temporary binding on CPUs 2 and 3, median of four
million-binding samples per fresh process, with reversed order in
even pairs. The last two columns cover the standard CL-JSON workload
in separate processes under changing host load.

| Pair | Before | After | SBCL | JSON before (s) | JSON after (s) |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1 | 63.31 | 59.55 | 11 | 4.515 | 5.608 |
| 2 | 64.13 | 60.34 | 11 | 7.047 | 7.558 |
| 3 | 65.17 | 58.15 | 11 | 4.544 | 4.445 |
| 4 | 64.72 | 59.60 | 11 | 4.471 | 6.783 |

The application lost three pairs. To separate clock variation from
work, five additional pairs counted user instructions with perf from
just before GO through BENCH-DONE. Billions before/after were
64.73/63.88, 65.02/64.35, 65.17/65.03, 65.09/64.31 and 64.99/64.21.
The last three pairs took 22.43/22.63, 22.26/22.16 and 22.13/22.15
billion cycles. These results establish a reduction in work, with
inconclusive application speed.

A separate experiment built one- and two-binding vectors directly
in Lisp. The T1 packet helper grew from 6,336 to 10,197 bytes.
The full binding probe retired 9.41 versus 7.92 billion instructions,
but CL-JSON cycles fell by under 0.3% in each of two pairs. The
additional special cases were discarded.
