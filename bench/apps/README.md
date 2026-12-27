# Application comparison with SBCL

## CL-JSON and full suite after the stream layout change · 24 December 2026

![Median elapsed time for EGCL and SBCL across 19 applications](scoreboard-performance-20261224.svg)

EGCL recorded lower medians on **11 of 15 warm workloads and 2 of 3
cold builds**. SBCL started faster. CL-JSON was close in both directions.
In the three suite trials its median was 688.17 ms on EGCL and 682.22 ms
on SBCL.

We also measured CL-JSON in separate processes with 24 warmups per engine.
Each row compares the two engines in the same session. These runs are
excluded from the chart.

| EGCL revision | Pairs | EGCL median | SBCL median | EGCL wins | EGCL instructions (median) |
| --- | ---: | ---: | ---: | ---: | ---: |
| `9d71ad08` (upstream) | 15 | 712.94 ms | 669.97 ms | 0 | 13.63 billion |
| `74f3a387` (port) | 15 | 669.60 ms | 669.81 ms | 10 | 12.99 billion |
| `74f3a387` (repeat) | 25 | 662.00 ms | 668.89 ms | 18 | 13.10 billion |

The first port run took 6.1% less time than upstream and used 4.7%
fewer instructions. The runs were sequential, and thermal throttle
counters increased during the first port run. The small differences
against SBCL varied across sessions.

We used CPU 3 on an Intel Core Ultra 7 255H with Fedora 44 x86-64,
TuneD's `throughput-performance` profile, SBCL 2.6.11-2.fc44 and
[pinned dependencies](ocicl.csv). Both EGCL builds used `--bundle`.
Executable SHA-256 prefixes were `01335f01288a` for upstream and
`3a8ed9db045b` for the port. Each bar shows the median of three
alternating trials on the port. The suite retried Babel twice, mix and
compression once each, and package search three times as T2 code changed.
Package search used fresh processes after the first warmup ended before
its driver reached T2. Hardware counters ran separately.

[Chart data](scoreboard-performance-20261224.tsv) · [Suite trials](scoreboard-performance-20261224-trials.csv) · [CL-JSON trials](scoreboard-performance-20261224-json.csv)

## Full suite in Fedora Performance mode · 23 December 2026

![Median elapsed time for EGCL and SBCL across 19 applications](scoreboard-performance-20261223.svg)

**EGCL recorded lower medians on 12 of 15 warm workloads and 2 of 3
cold builds.** SBCL started faster and led on Alexandria compilation,
both CL-PPCRE log workloads and package search. Two of EGCL's leads
were within 5%, CL-JSON and row validation.

CL-JSON took **648.47 ms on EGCL and 674.09 ms on SBCL**. EGCL won all
three suite pairs. In [two independent CL-JSON runs](scoreboard-performance-20261223-json.csv)
under the same power profile, EGCL won 25 of 25 pairs and 13 of 15.
Those runs used 24 warmups per implementation and are excluded from
the chart.

The suite ran on CPU 3 of an Intel Core Ultra 7 255H under Fedora 44
x86-64 with TuneD's `throughput-performance` profile. EGCL used a local
build on `a81fda73` with dynamic binding and string stream optimizations
(binary SHA-256 prefix `e24579b4ef15`). SBCL was 2.6.11-2.fc44.
Compare the two engines within this run. Earlier charts used different
power settings or combined measurements from several runs.

Each bar shows the median of three trials with alternating order.
The scoreboard retried Babel twice and gzip once as the T2 code changed.
Package search ran again in fresh processes with the same settings
because the first warmup ended before its driver reached T2. All 19
workloads used the [pinned dependencies](ocicl.csv). Hardware counters
were collected separately.

[Chart data](scoreboard-performance-20261223.tsv) · [Individual trials](scoreboard-performance-20261223-trials.csv)

## Babel UTF-8 and UTF-16LE · 22 December 2026

![Elapsed times for all 19 applications with updated Babel measurements](scoreboard-babel.svg)

EGCL won all seven warmed Babel pairs. The median was **31.90 ms for
EGCL and 63.45 ms for SBCL** (1.99×). Only Babel was remeasured for
this chart. The other 18 rows come from the [SORT update](scoreboard-fixnum-sort.tsv).
The combined chart puts EGCL ahead on 11 of 15 warm applications and
2 of 3 cold builds. SBCL started faster.

| Babel median | EGCL before | EGCL after | SBCL paired with after |
|---|---:|---:|---:|
| Elapsed | 113.42 ms | 31.90 ms | 63.45 ms |
| Instructions | 1,765 M | 407 M | 712 M |
| Branches | 522 M | 141 M | 147 M |
| Allocated | 37.25 MB | 37.25 MB | 37.87 MB |

T2 now checks flat vector layouts and cursor bounds before running the
interior of a scan. It keeps both cursors unboxed, combines adjacent
little-endian byte loads and checks for GC requests each iteration.
Short tails and unsupported paths return to ordinary T2 code before any
store from that iteration. All eight converters used the new loop.
The [workload](workloads/babel/run.lisp) and Babel `75fc291` were unchanged.
Each run checked both round trips and the 10,800,000-byte total.

Both local bundles used base `aed811c2` with the SORT changes above
the base. The updated bundle also included the scan optimization.
The Linux x86-64 scoreboard ran on CPU 3 of an Intel Core Ultra 7 255H
with SBCL 2.6.11, 64 warmups per process, alternating execution order
and separate timing and counter passes. The harness discarded two
unstable passes in each comparison when the T2 set changed. SBCL's
earlier median was 55.37 ms. The final timing ranges were 28.39–35.35 ms
for EGCL and 60.68–71.69 ms for SBCL.

[Chart data](scoreboard-babel.tsv) · [Before and after trials](babel-scan-trials.csv)

## Fixnum SORT update · 22 December 2026

![Elapsed times for all 19 applications with updated SORT measurements](scoreboard-fixnum-sort.svg)

EGCL led on **10 of 15 warm applications** and **2 of 3 cold builds**.
SBCL started faster. The unchanged million-fixnum SORT workload took
75.14 ms on EGCL and 356.62 ms on SBCL. Only SORT was remeasured,
using ten fresh process pairs with 12 warmups per process. The other
18 rows retain the three-trial medians from `e6641f56`.

[Chart data](scoreboard-fixnum-sort.tsv) · [SORT measurements and method](../sort/README.md#million-fixnum-sort-22-december-2026)

## All 19 programs after the T2 allocator changes · 22 December 2026 · e6639c0f

![Warmed application speed, cold startup and compilation](scoreboard-e6639c0f.svg)

[Report and allocator comparison](scoreboard-e6639c0f.md) · [228 scoreboard trials](scoreboard-e6639c0f-trials.csv) · [Speed data](scoreboard-e6639c0f.tsv) · [Allocator pairs](scoreboard-e6639c0f-pairs.csv)

EGCL led SBCL on **6 of 15 warmed programs**. CL-JSON took 2.23 s
against 1.25 s for SBCL. The 3.31% drop in EGCL instructions for
CL-JSON since the previous scoreboard spans several changes.

Comparing [PR #1628](https://github.com/atgreen/evergreen/pull/1628)
directly with #1627, audio mix ran 0.95% faster on one core and 2.59%
faster on another. The first CL-JSON comparison showed a 2.24%
slowdown that did not repeat. Timing intervals included zero for
13 of 15 programs on the first core, including SORT. The
[all-T2 SORT test](../sort/README.md) measures a narrower operation
on a prebuilt vector.

### Focused T2 measurements

- [Gzip round trips](gzip.md) took 38.06 ms against 42.66 ms for SBCL.
  Folding four checksum blocks in parallel saved another 5.3% over
  the eight-lookup implementation.
- [Row Validation](row-validation.md) took 2.501 ms for 11,000 fields
  against 2.878 ms for SBCL. EGCL won all eight process pairs and cut
  allocation by 88% compared with the previous build.
- [EQUAL hash tables with fresh keys](equal-keys.md) took 88.07 ms after
  the printer and hash changes, down from 167.27 ms. SBCL took 118.72 ms.
  Prebuilt keys show how much of the gain came from formatting integers.
- [Primitive receiver counts](../dispatch/README.md) compares CL-JSON,
  YASON and six receiver types after removing repeated registry lookups.
- [Filter response after a change to doubles](response.md) follows the
  first eight exits through reoptimization and compares the active loop
  with SBCL.
- [Incrementing a checked index](index-increments.md) compares four warmed
  programs on two cores and shows the removed instructions in Babel.
- [Squared error between two images](frame-error.md) compares checked
  multiplication in the caller with the previous named call and SBCL.
- [Polygon coverage](polygon.md) measures re-optimization after integer
  coordinates change to doubles.

## All 19 programs after checked index increments · 20 December 2026 · 3e091f1d

![Warmed application speed, cold startup and compilation](scoreboard-3e091f1d.svg)

[Instruction breakdown and exits](scoreboard-3e091f1d.md) · [All 228 trials](scoreboard-3e091f1d-trials.csv) · [Speed data](scoreboard-3e091f1d.tsv)

EGCL led on 6 of 15 warmed programs. CL-JSON took 2.46 s against 1.46 s
for SBCL. EGCL still retired 2.39× as many instructions. Runtime helpers
and libraries accounted for about 7.0 billion of the 12.3 billion extra
instructions. Babel retired 1.65% fewer instructions than at the previous
milestone. CL-PPCRE retired 1.78% more. No warmed diagnostic request
recorded a deoptimization.

This chart covers [PR #1598](https://github.com/atgreen/evergreen/pull/1598).
The filter retry and receiver cache measurements below came later. The full-suite charts run from newest
to oldest.

## All 19 programs after counted-loop guards · 20 December 2026 · 805fd48b

![Warmed application speed, cold startup and compilation](scoreboard-805fd48b.svg)

[Instruction breakdown and exits](scoreboard-805fd48b.md) · [All 228 trials](scoreboard-805fd48b-trials.csv) · [Speed data](scoreboard-805fd48b.tsv)

EGCL led on 6 of 15 warmed programs. CL-JSON took 2.48 s against
SBCL’s 1.40 s. The time gap narrowed to 1.77× as both implementations
slowed on the shared machine. EGCL still retired 2.38× as many
instructions. Babel took 160 ms against 67 ms, with all eight converters
in T2. None of the 15 warmed diagnostic requests recorded a deoptimization.

This chart uses the performance branch at [PR #1594](https://github.com/atgreen/evergreen/pull/1594).
It predates the separate allocator change and the checked multiplication
experiment above. Earlier charts follow in reverse chronological order.

## All 19 programs with checked byte sums · 20 December 2026 · c46370a5

![Warmed application speed, cold startup and compilation](scoreboard-c46370a5.svg)

[Instruction breakdown and exits](scoreboard-c46370a5.md) · [All 228 trials](scoreboard-c46370a5-trials.csv) · [Speed data](scoreboard-c46370a5.tsv)

EGCL led on 6 of 15 warmed programs. Pixel Sum took 10.1 ms against
184 ms for SBCL. Both compilers saw the same source. The chart keeps
the original program, which already used SIMD. [PR #1588](https://github.com/atgreen/evergreen/pull/1588)
also keeps SIMD when the programmer declares the accumulator a fixnum.
That separate case ran about ten times faster than the previous EGCL
compiler. The [assembly comparison](#why-pixel-sum-is-faster-on-egcl)
explains both effects.

CL-JSON took 1.73 s against 0.807 s, a 2.14× gap. Its instruction
count rose 1.2% from the previous scoreboard. Two further comparisons
gave mixed instruction counts and slower elapsed medians. [Two additional
runs](scoreboard-c46370a5.md#how-much-of-the-cl-json-slowdown-was-time-waiting-for-a-core)
found slightly lower CPU times in both. In one run, waiting for the
core explained a 14.4% elapsed slowdown. Babel took 161 ms against 66.2 ms with
all eight converters in T2. Package search took 78.5 ms against 8.20 ms.
No measured warm diagnostic request recorded a deoptimization.

## Why Pixel Sum is faster on EGCL

The [image scan](workloads/brightness/run.lisp) adds 268,435,456 bytes.
Each of 64 frames must total 534,773,760. Both compilers see the same
byte-array declaration, speed 3 and safety 1. The running sum has no
declaration. Each tile has 65,536 pixels, so its sum can reach at most
16,711,680. SBCL 2.6.11 inferred only that the sum is nonnegative.
Its compiler notes reported `UNSIGNED-BYTE` even when the array length
was explicitly fixed at 65,536 in a separate diagnostic.

The sampled code at [7c4d3ed8](scoreboard-7c4d3ed8.md) shows where
the extra calls come from. SBCL saves three registers and calls
`GENERIC-+` for each byte. The helper tests the tags, adds and checks
for overflow. EGCL [checks a chunk](../../docs/developer/tiering.md#summing-octets-with-sse2)
of up to 256 bytes, then adds 16 bytes per SIMD iteration. Subtracting
zero from each unsigned byte lets `PSADBW` sum two groups of eight.

```asm
EGCL T2, 16 pixels                 SBCL, one pixel
+215  movdqu xmm2,[rdi]            +30  mov [rbp-8],rdx
+219  psadbw xmm2,xmm1             +34  mov [rbp-16],r8
+21d  paddq  xmm0,xmm2             +38  mov [rbp-24],r9
+221  add    rdi,16                +3c  movzx edi,byte [r8+rdx+1]
+225  cmp    rdi,rcx               +42  shl edi,1
+228  jb     +215                  +44  mov rsi,rcx
                                   +47  call GENERIC-+
                                   +4f  mov rcx,rdi
                                   +52  mov r9,[rbp-24]
                                   +56  mov r8,[rbp-16]
                                   +5a  mov rdx,[rbp-8]
                                   +5e  inc rdx
                                   +61  mov rbx,r9
                                   +64  sar rbx,1
                                   +67  cmp rdx,rbx
                                   +6a  jb +30
```

### What happens with a declared sum

For this separate experiment, insert `(declare (type fixnum sum))`
inside the LET that binds SUM. This gives SBCL the bound it needs
to use an inline addition and overflow branch. Calls fall from
268.52 million to 82 thousand. SBCL still processes one byte at a time.

The same declaration exposed a regression in EGCL’s loop recognition.
An extra check after the addition prevented both tiers from seeing
the reduction. At `c46370a5`, the compiler recognizes that its existing
overflow guard covers the entire fixnum range. A narrower declaration
keeps its checks. The original benchmark source is unchanged.

| Warm Pixel Sum on CPU 1 | EGCL instructions | SBCL instructions | EGCL time | SBCL time |
|---|---:|---:|---:|---:|
| Original | 166 M | 6,179 M | 8.72 ms | 176 ms |
| FIXNUM sum | 166 M | 2,689 M | 8.49 ms | 58.8 ms |

These medians come from the four-way retest on one pinned core with
30 warmups, three counter passes and seven unprofiled timings per
variant. The same host ran SBCL’s original loop in 373 ms in the
earlier series. Compare times within each series.

On CPUs 3 and 0, two separate comparisons with `e67d255e` saved
94.4% of instructions on the declared pixel sum and 96.3% on the
[packet checksum](checksum.lisp) with the same declaration. Each
application ran about ten times faster. Packet branch misses rose
from 37,000 to 51,000–53,000. Both original programs stayed within
0.06% on instructions. The original packet checksum took 3–6% longer
in the two short runs. On CPU 2, the median of 31 paired changes was
+0.1%, while the ratio of separate medians was +8.4%. The short
timings remain sensitive to host load.

[All 398 observations](byte-sums-c46370a5-trials.csv) include the
two EGCL launches in opposite orders with eight counter and seven
timing pairs each, the longer packet control and both SBCL comparisons.
All used 30 warmups with stable T2 maps in the measured interval.

### Could T2 resume in T1 on overflow?

In the merged compiler, both tiers have a scalar fallback. T2 jumps
from +0x26e to +0x28a if the chunk guard fails. It skips directly
to +0x4a0 after the last full chunk. A guard miss leaves the sum
and the first unread index intact. The scalar loop handles a tail,
a different array layout or a potential overflow without changing tier.

A test started at `most-positive-fixnum − 65,280` and added 513
bytes of value 255. The first chunk reached the fixnum limit exactly.
The ordinary loop returned a bignum 65,535 above that limit. With a
declared sum, byte 257 signaled a type error with the first offending
value. Both paths recorded zero exits with no dropped events. A
deliberately failed speculation in the same process recorded eight.

Two private experiments reused T1’s scalar loop. Neither is in the
charted executable. Sizes cover the installed x86-64 function body.

| Pixel Sum | T2 bytes | One true overflow in a seeded loop | Repeated 513-byte scans |
|---|---:|---|---|
| Merged compiler | 1,767 | No exit | Stays in T2 |
| Resume in T1 for every miss | 997 | One exit | Demoted after eight exits |
| Keep a short byte loop for the last 1–15 bytes | 1,054 | One exit | Stays in T2 |

The last version handled lengths 0–1,050 and resumed after 768 bytes
without repeating a side effect before the loop. It cut packet
instructions by 8.1–8.2% and pixel instructions by 0.5–1.3% across
two launches. Elapsed changes varied in direction. On a mixture of
byte arrays and ordinary vectors, eight exits sent the function back
to T1 for the remaining five batches. The merged version stayed in
T2. This limits the case for dropping the general loop to callers
where failures really are rare.

## All 19 programs with scalar T2 loops · 20 December 2026 · 7c4d3ed8

![Warmed application speed, cold startup and compilation](scoreboard-7c4d3ed8.svg)

[Instruction breakdown and exits](scoreboard-7c4d3ed8.md) · [All 228 trials](scoreboard-7c4d3ed8-trials.csv) · [Speed data](scoreboard-7c4d3ed8.tsv)

EGCL ran six of 15 warmed programs faster than SBCL in these trials.
CL-JSON took 2.26 s against 1.27 s. Babel took 137 ms against 55.8 ms
with all eight converters in T2. The largest warm gap was package search
at 135 ms against 10.3 ms. Startup and three library builds ran cold.
The chart measures the compiler change in [PR #1586](https://github.com/atgreen/evergreen/pull/1586).

**EGCL ran the float recurrence in 4.18 ms against SBCL’s 10.67 ms.
The low-pass filter took 4.67 ms against 11.96 ms.** Both use ordinary
Lisp with no numeric declarations. The [earlier nine-program chart](numeric-7c4d3ed8.svg)
uses the same runs. The [19-program main comparison](#all-19-programs-on-main--20-december-2026)
below predates the numeric changes.

| Warm program | Main instructions | New instructions | SBCL instructions | New / SBCL time |
|---|---:|---:|---:|---:|
| Float recurrence | 1,106 M | 13.7 M | 33.6 M | 0.39× |
| Low-pass filter | 507 M | 9.86 M | 79.6 M | 0.39× |
| CL-JSON | 20,958 M | 20,889 M | 8,839 M | 1.79× |
| Package search | 1,562 M | 1,596 M | 110 M | 13.08× |

On the recurrence, three changes removed different costs. Decoding both
floating operands once in the runtime cut instructions by 35.5%. Keeping
immutable double literals in traced roots saved another 28.5%. Extending
T2’s existing scalar loop lowering to local initial values and invariant
operands then removed 97.4% of the remaining instructions. The loop now
polls at most 256 iterations apart. If arithmetic traps, it resumes the
original loop at the failing iteration with the last completed value.

| Installed loop | Floating arithmetic | Loop control |
|---|---|---|
| Earlier T2 | Construct literal boxes at +11a and +1a6. Enter the runtime to calculate each result. | Per-iteration poll and type checks |
| Current T2 | `addsd xmm3,xmm1` at +21f and `mulsd xmm3,xmm2` at +223, then commit to XMM0 | Tagged index add, compare and branch at +22b through +232 |
| SBCL | `addsd` and `mulsd` in XMM1 at +50 and +58 | Save XMM1 around calls at +6d and +8d for increment and comparison |

Two independent EGCL launches alternating main and the candidate on
CPU 0 measured 94.0–94.5% lower elapsed time on the recurrence and
90.9–91.6% lower time on the filter. Each used eight counter and seven
clean timing pairs. Float sensor calibration also saved 28% of instructions
with just the runtime change on CPU 2. The chart uses a separate three-pair
comparison against SBCL. Each engine warmed up on the same core. No
measured warm request recorded an exit on the application thread.

CL-JSON’s elapsed changes were −1.4% and +0.3%. Its branch misses
rose 13.9% and 7.7%. Two processes running the same candidate differed
by 6% in misses. The cause remains open. Package search retired 2.1%
more instructions in the suite and still needs much more work.

[Paired EGCL trials](numeric-7c4d3ed8-trials.csv) · [Nine-program subset](numeric-7c4d3ed8.tsv) · [Method](scoreboard.md)

## All 19 programs on main · 20 December 2026

![Application speed at the merge of PR 1585](scoreboard-d376c8da.svg)

[Instruction breakdown and exits](scoreboard-d376c8da.md) · [All 228 trials](scoreboard-d376c8da-trials.csv) · [Speed data](scoreboard-d376c8da.tsv)

The chart covers the source tree merged in [PR #1585](https://github.com/atgreen/evergreen/pull/1585).
CL-JSON took 2.28 s against 1.34 s for SBCL. All eight Babel converters
were in T2. No speculative exits were recorded in any measured warm
request on the application thread. Startup and compilation run cold.

Three workloads are new here. Package search matches 512 of 2,048
symbols in a private package with a precompiled regular expression,
48 times. Row validation processes 11,000 fields, recovering 1,000
out-of-range values through two restarts. The low-pass filter applies
500,000 updates to a constant input and checks its final value.

## Short string copies on x86-64

![Paired medians before and after short string copies](short-character-copy.svg)

**The EQUAL hash-table program retired 4.1% and 4.5% fewer
instructions in two launches.** It constructs 500,000 short keys.
CL-PPCRE retired 1.9% fewer instructions on its access log. CL-JSON
saved 0.7% and 0.3%. Timing varied on this shared machine, particularly
in the second hash trial. These timings compare two EGCL builds.

| Warm workload | Instructions | Calls | Branch misses | Median time |
|---|---:|---:|---:|---:|
| EQUAL hash A | −4.06% | −9.84% | +5.42% | −8.81% |
| EQUAL hash B | −4.54% | −10.47% | −0.46% | +0.67% |
| Access log, CL-PPCRE | −1.88% | −4.45% | +14.35% | −3.61% |
| Log file, CL-PPCRE | −0.13% | −0.61% | +0.81% | −5.60% |
| CL-JSON A | −0.71% | −2.22% | −6.46% | −8.13% |
| CL-JSON B | −0.29% | −0.87% | −1.02% | −3.51% |

The [baseline](scoreboard-c4fcb0cb.md) attributed about 2.85 million
calls from %COPY-INTO-BUFFER to a shared runtime helper per CL-JSON
request. The new T1 and T2 code handles one to eight full-width
characters directly. In the installed T2 body at +14f and +153,
two unaligned loads precede both stores, allowing overlaps. Shorter
copies use narrower loads. The original helper is still at +1c1 for
longer ranges, other representations and failed checks.

CL-PPCRE had about 168,000 more branch misses in the counter run.
A separate diagnostic with 86 matching T2 bodies recorded 3,926
versus 3,888 samples of costly retired misses. The new one-character
branch at +16b accounted for 79 candidate samples. We could not match
1,408 and 1,456 samples to a branch. The increase did not reproduce
in that profile and its cause remains open.

[Individual trials](short-character-copy.csv) compare the runtime at
`4ce0463f1` (egcl-count) with the inline path (copy-fast), alternating
on CPU 2. A used six counter pairs and five timing pairs. B reversed
the initial order with twelve and seven. The CL-PPCRE access log used
five and four after matching all 87 T2 bodies. Runs with late
promotions were discarded. The earlier Babel control had all eight
converters in T2, but different background promotions, so it is
excluded. In CL-JSON B, the median fell 3.51% while the mean rose
1.39%. Instruction and call reductions repeated across
both applications and launches.

## All 16 programs at c4fcb0cb5

![EGCL and SBCL elapsed times for all 16 programs](comparison.svg)

**EGCL led on four of the 12 warmed workloads** — pixel sum, audio
mixing, Fibonacci and TAK. It also compiled CL-PPCRE and Ironclad
faster. SBCL led on the other eight warmed workloads, Alexandria
compilation and REPL startup.

| Warmed workload | EGCL | SBCL | EGCL time / SBCL time |
| --- | ---: | ---: | ---: |
| CL-JSON round trip | 2.553 s | 1.432 s | 1.78× |
| UTF-8/16 with Babel | 172.5 ms | 75.8 ms | 2.27× |
| CL-PPCRE access log | 672.4 ms | 222.4 ms | 3.02× |
| CL-PPCRE log file | 265.6 ms | 94.3 ms | 2.82× |
| gzip round trip | 399.6 ms | 95.9 ms | 4.17× |

CL-JSON needs another 1.12 seconds per request to reach SBCL's
time here. The largest warmed ratios were gzip (4.17×)
and the floating-point recurrence (3.78×). The separate
cold startup measurement includes the first REPL response.

[All medians](comparison.tsv) · [96 measurements and T2 counts](suite-c4fcb0cb.csv) · [Previous full suite](#full-suite-at-fe28f929)

Each bar is the median of three fresh processes on shared x86-64
Linux. We used the same pinned dependencies and checked workloads
from [run.py](run.py) with startup files disabled. One process pair
ran on each of CPUs 0–1, 2–3 and 4–5. The three pairs ran concurrently.
We varied which Lisp ran first and repeated samples with late
promotions or unequal warmup counts. Shared load and CPU frequency
can move these medians. Use the paired investigations below to
attribute a speed change to a particular patch.

Both engines ran 12 checked warmups for each throughput sample,
except Fibonacci and CL-JSON (24), Babel (30), gzip (100), CL-PPCRE
access log (116) and CL-PPCRE log file (140). Early trials exposed late
promotions. We required the installed EGCL T2 map to stay unchanged
during each timed request. All three JSON runs had 44 promoted JSON
bodies and Babel had all eight converters. Automatic promotion leaves
some code at T1. In the raw file, `installed_t2` counts all installed
T2 bodies. `workload_t2` counts JSON or CL-PPCRE bodies for those
programs, the eight Babel converters, Chipz and Salza2 bodies for
gzip, or BENCH-APP bodies for the remaining warmed programs.
Startup and the three empty-cache compilation tests
had no warmup.

## Performance investigations

New results appear first. Jump to [walking package tables](#walking-package-tables-without-sorting),
[returning one value across labels](#returning-one-value-across-labels),
[decimal parsing and direct branches](#decimal-parsing-and-direct-branches),
[plain number formatting](#plain-number-formatting),
[control dispatch and symbol reads](#control-dispatch-and-symbol-reads),
[small strings and structures](#small-strings-and-structures),
[local exits across special bindings](#local-exits-across-special-bindings),
[live T1 stack maps and shorter tag checks](#live-t1-stack-maps-and-shorter-tag-checks),
[ratio conversion and finite arithmetic](#ratio-conversion-and-finite-arithmetic),
[direct stream calls](#direct-string-stream-calls),
[T1 copy forwarding](#forwarding-temporary-copies-in-t1),
[runtime handlers](#splitting-runtime-handlers),
[loop branches](#direct-branches-for-numeric-loops),
[numeric trials](#numeric-comparisons-and-t2-eligibility),
[character I/O](#character-io-with-explicit-streams),
[warmed JSON stacks](#comparing-warmed-json-stacks),
[string copying](#separating-string-copying-from-runtime-changes),
[runtime dispatch](#runtime-dispatch-and-character-conversion),
[direct searches](#direct-list-searches),
[combined experiments](#combining-compiler-and-runtime-changes),
[saved-call fix](#warmed-applications-after-the-saved-call-fix),
[CL-JSON lookup trials](#cl-json-lookup-and-character-trials),
[package search](#reusing-the-package-symbol-snapshot),
[byte stores in T2](#using-proven-byte-ranges-in-t2),
[direct branch comparison](#direct-type-branches-compared-with-sbcl),
[direct type branches](#direct-type-branches-in-t1-helpers),
[control dispatch and string copying](#shorter-control-dispatch-and-string-copying),
[thread slots for dynamic variables](#thread-slots-for-dynamic-variables),
[two shorter instruction sequences](#two-shorter-instruction-sequences),
[young cons writes](#updating-young-cons-cells),
[the CL-JSON gap](#where-the-cl-json-time-goes),
[local exits](#returning-one-value-at-local-exits),
[tier coverage](#t2-coverage-and-executed-calls),
[dynamic bindings](#direct-slots-for-dynamic-bindings),
[structure tests](#branching-directly-on-structure-tests),
[optional arguments](#passing-optional-arguments-in-registers),
[reusing registers across branches](#reusing-registers-across-branches),
[direct character codes and byte-vector entry checks](#direct-character-codes-and-byte-vector-entry-checks),
[shifts and byte writes](#shifts-and-byte-writes), [direct LOGIOR](#direct-logior), [CL-JSON verification](#cl-json-after-direct-character-writes),
[direct character writes](#direct-character-writes),
[guarded loop arithmetic](#guarded-loop-arithmetic), [the UTF-8 loop](#one-utf-8-loop-iteration),
[Babel compiler changes](#keeping-byte-ranges-through-branches),
[warmed Babel](#babel-after-automatic-t2-promotion),
[the symbol read trial](#symbol-reads-across-fresh-processes),
[list guard experiment](#reusing-list-tests-in-t2),
[loop timings](#elapsed-test-of-loop-across),
[repeat timings](#collection-repeat-with-local-builds-stopped),
[assembly comparison](#assembly-comparison-for-cl-json-character-output),
[collection results](#paired-collection-thresholds-at-5f477a24),
[instruction audit](#cl-json-instruction-audit-at-976beac7),
[gzip profile](#faster-gzip-round-trips-with-direct-array-reads-and-bulk-copies),
[earlier full suite](#full-suite-at-fe28f929),
[previous CL-JSON profiles](#cl-json-at-fe28f929), [earlier T2 timings](#earlier-t2-compilation-at-fe28f929)
or [earlier results](#earlier-results).

## Walking package tables without sorting

![Package iteration and application controls](table-walk-speed.svg)

**Package search took 36–37% less time.** CL-PPCRE's
[REGEX-APROPOS-LIST workload](package-search-run.lisp) went from
253 to 161 ms and from 247 to 156 ms. Removing the sort closed
38–39% of the previous gap. At 12.7–12.9× SBCL's time, the remaining
cost is substantial. Retired instructions dropped 43%, cycles 37%
and calls 20–21%.

A separate [inventory of COMMON-LISP exports](package-exports-run.lisp)
fell from 96 to 16 ms in both launches. Each request counts the
978 exports and 11,271 characters in their names 96 times. SBCL
took about 0.9 ms.

**CL-JSON still took 1.84× SBCL's time** in the four rounds where
the new build and SBCL both averaged within 3% of 2.3 GHz.
The medians were 2.605 and 1.414 seconds, leaving 1.19 seconds
to recover. The chart includes every round. In launch B, round 1,
the previous build averaged 4.74 GHz and the new one 2.62 GHz.
Both JSON intervals and the regular CL-PPCRE interval include gains
and losses. Babel was flat in elapsed time, with 1.9% more cycles
and essentially unchanged instructions.

![Warmed package search before the change](table-walk-flames.svg)

The profiles show each engine's share of its own samples. EGCL
spent 336 of 865 samples under `RUN` collecting symbols, including
212 merging sorted runs. SBCL spent 52 of 416 in `PACKAGE-ITER-STEP`.
In the installed code, SBCL advances the index at +0x85, compares
it with the limit at +0x9e and branches at +0xa1. EGCL's
`%MERGE-SYMBOLS` calls the comparator at +0x154 and jumps back at
+0x249. Neither search nor inventory needs alphabetical order.

The resident library now collects each present symbol directly,
checks locally masked names when visiting inherited exports and
deduplicates re-exports from multiple parents. It still takes a
snapshot so the loop body can unintern the current symbol safely.
**Iteration order can change.** Host compiler and keyword registry
enumeration are unchanged.

[Times](table-walk-times.csv), [counters](table-walk-counters.csv)
and [summary](table-walk-summary.csv) compare `c2edd5632`,
`480f7901` and SBCL 2.6.11 on a shared x86-64 Linux machine.
Use the regular CL-PPCRE setup for search and an empty setup for
the export inventory, replacing the run file with the linked source.
We rotated process order on one CPU per launch and reversed starting
order for B. We used CPU 2 for search, exports and JSON B, CPU 4
for the other controls. After warmup and three settling requests,
installed code was stable. The two EGCL builds matched on application
T2 functions within each launch. Both promoted `LEXER-POS` only in
search A. The 95% intervals resample paired rounds 10,000 times
within each launch. The separate CPU profiles use frame pointers
and cover nine EGCL requests and 130 SBCL requests.

## Returning one value across labels

![Paired speed results for primary value forwarding](primary-result-speed.svg)

**The field reader saved 7.8% and 8.9%.** Both launches of
[read-fields.lisp](read-fields.lisp) eliminated about 1.70 million calls
per request, down from 5.93 million to 4.23 million. Retired instructions
fell 8.84%. These gains are on top of the previous decimal parser change.
Clock speeds were higher than in the previous report. Compare builds
within the same launch.

**CL-JSON took about 1.88× SBCL's time** in the three rounds where
both engines ran within 3% of 2.3 GHz. Separate medians were 2.654
and 1.416 seconds. EGCL needs to save another 1.24 seconds to reach
parity at that speed. Only two rounds matched all three builds.

The paired elapsed estimates for JSON were 6.3% faster and 0.3%
slower. Both intervals include zero. Calls fell 5.0% and 3.0%,
instructions fell 2.29% and 1.38%, and cycles fell 3.40% and 0.05%.
Those measurements leave the effect on elapsed time uncertain.

Babel saved 1.5% in one launch. Removing 88.6% of its calls saved
only 0.99% of its instructions. CL-PPCRE was flat with a wide
interval. In round 3 the baseline averaged 4.43 GHz and the new
build 2.29 GHz. We kept those observations in the chart.

### What the compiler skips

An ordinary exit from DOLIST can fall through the label used by
an early return. Even if only the first value mattered, EGCL would
save the values in a runtime packet, cross the label and restore
the packet. The compiler already knew how to bypass that work
on an explicit jump. It now checks the fallthrough path too.
The other paths can still enter at the shared label with a packet.

Here is the installed T1 code at the end of the loop in `%MIN`.
The new jump skips the restore call at +0x402. RAX receives the
minimum and ECX receives the result count.

```asm
Before                         After
420  call *0x88(%r15)          3fa  jmp  0x428
427  mov  %r15,%rdi            ...
42a  call *0x90(%r15)          428  mov  -8(%rbp),%rax
431  mov  (%rax),%rcx          42c  mov  $1,%ecx
```

In the installed T2 `READ-JSON-NUMBER-TOKEN`, all three calls
to capture results disappeared. For example, the old code called
capture at +0xe3e and restore at +0xe48. The new code jumps from
+0xe45 to +0xe76. SBCL's same function can return two values in
RDI and RDX at +0x177 through +0x189. EGCL still has much larger
code here, 13,134 bytes against 1,706. This includes cold paths.
The new EGCL body grew by 103 bytes despite the reduced work.

### Warm JSON profiles

![Warmed CL-JSON call paths on both engines](primary-result-flames.svg)

The [path totals](primary-result-paths.csv) put association list
encoding at 864 ms of user CPU against 291 ms in SBCL, including
269 versus 69 ms for keys. Number parsing took 182 versus 30 ms
and token reading took 113 versus 27 ms. Parent totals include
children. GC has a separate row. The previous profile supplies the
baseline. The new profiles used two requests after 14 warmups on
CPU 4, with frame pointers in EGCL. RUN was present in 2,512 of
2,515 EGCL samples and 1,039 of 1,041 SBCL samples. These profiles
locate costs and are sensitive to clock speed.

### Measurement details

The [raw timings](primary-result-times.csv), [hardware counters](primary-result-counters.csv)
and [summary](primary-result-summary.csv) compare `61e9f4e5` with
`76f5f2535` on shared x86-64 Linux. We used the same workload and
checks in SBCL and both EGCL builds. JSON A, Babel and CL-PPCRE
ran on CPU 4. JSON B and both field reader launches ran on CPU 2.
Fresh processes warmed up for 12 JSON, 116 CL-PPCRE and 18 other
requests, then made three requests through the driver. Each launch
held 44 JSON functions, 53 CL-PPCRE functions, eight Babel converters
or two field reader functions in T2. Counters ran separately.

The chart shows median paired changes and time ratios. Each round
varied request order. Intervals resample within each launch 10,000
times with seed 5066. Summaries also give separate medians.

## Decimal parsing and direct branches

![Paired changes in warmed elapsed time](direct-branches-speed.svg)

**Reading fields took 13.2–14.3% less time and filtering words took
6.3–7.1% less.** The [field reader](read-fields.lisp) went from about
45 to 39 ms against 9.3 ms in SBCL. The [word filter](filter-words.lisp)
went from 27.8 to 26 ms against 13.7–14.1 ms. Both results repeated
in fresh processes. The field reader retired 16.8% fewer instructions
and made 20.6% fewer calls. The filter retired 2.84% fewer instructions.

**CL-JSON still takes about 1.94× SBCL's time.** Separate medians
were 2.764 and 1.428 seconds in the five rounds where both ran
within 3% of 2.3 GHz. Parity requires saving roughly 1.34 seconds,
or 48% of EGCL time. Only one round matched all three builds.
The four launches gave paired changes from 3.5% slower to 6.9%
faster and every interval includes zero. We found no reliable
JSON speedup.

CL-PPCRE took 4.7% less time in the chart. The [three-way repeat](regex-steps-summary.csv)
on another core saved 0.6% with a 95% interval from −2.1% to +0.7%.
The decimal change alone initially cost 2.8% and then saved 0.9%.
The regex results varied across launches. Babel was flat at 159 ms
against 65 ms in SBCL.

### What changed in the installed code

In the original `%PARSE-INTEGER`, EGCL called `%DIGIT-CHAR-P` for
each digit at +0xf28. SBCL's `PARSE-INTEGER10` used LEA at +0x4e4
to subtract the character code for zero, followed by CMP against 9
and JA to reject a non-digit. EGCL now selects the decimal loop
once and checks the digit range directly. It retains the signed
accumulator and bignum path. We compared 4,130 inputs with SBCL.
[Decimal parsing alone](decimal-scan-speed.svg) saved 11.8% and
11.9% in the field reader.

The T1 whitespace predicate in the token reader compared each
character against a series of constants. The compiler now compares
the literal still in RAX to the other operand in its stack slot.
A successful match jumps directly to the shared result. A miss
falls through to the next test. The first comparison looks like this
after saving the literal for recovery.

```asm
Original EGCL T1                  New EGCL T1
2a  mov -0x10(%rbp),%rax          2a  cmp -0x10(%rbp),%rax
2e  mov -0x20(%rbp),%rdx          2e  je  0x85
32  cmp %rdx,%rax                 34  mov $0x99,%eax
35  je  0x40
3b  jmp 0x45
40  jmp 0xd0
45  mov $0x99,%eax
```

The body shrank from 343 to 308 bytes with [just the comparison](direct-compare-speed.svg)
and to 268 with direct branches. The comparison alone saved 0.04%
and 2.0% on the word filter. SBCL's general whitespace predicate
uses an indexed table. We have not established that this was the
exact SBCL predicate on the timed path.

### Where JSON still spends time

![Warmed CL-JSON stacks in EGCL and SBCL](direct-branches-flames.svg)

The [path totals](direct-branches-paths.csv) estimate 796 ms of user
CPU time encoding association lists against 285 ms in SBCL. This
includes 261 versus 88 ms encoding keys. Parsing numbers took 196
versus 29 ms. The totals exclude GC from application paths and
include child calls in each parent. These two-request profiles used
CPU 2 after 14 warmups and frame pointers in EGCL. RUN was visible
in 2,448 of 2,451 EGCL samples and 1,096 of 1,098 SBCL samples.
Clock variation and profiling overhead limit direct comparisons.
The baseline column comes from the previous profile.

### A list check that did not save time

On the writer path in `%RASSOC-EQ`, SBCL tests the pair tag at +0x2b
before loading the CDR at +0x32. EGCL tested the same SSA value
at +0x15a and +0x16b. A trial reused the successful CONSP check,
moving the load from +0x179 to +0x16b. It saved 6.49 million
instructions per request on [list lookups](list-lookups.lisp).
[Elapsed time](list-proof-speed.svg) rose by 0.7% and 2.8%.
We left this trial out.

### Measurements and data

The chart compares `f19e81d4` to `01b63bde0` on shared x86-64 Linux.
The word filter starts at `4f301786` to isolate the compiler changes.
All builds use the same application inputs and validation. Each
launch rotated and reversed request order after 12 warmups for JSON,
116 for CL-PPCRE and 18 for other workloads, followed by three
driver requests. The installed sets stayed stable with 44 JSON
functions, 53 CL-PPCRE functions, eight Babel converters, two
field reader functions or three word filter functions in T2.
Counters were collected separately. The chart shows median paired
changes and ratios. The intervals resample paired changes 10,000
times within each launch with seed 5066. The summaries also give
separate medians.

JSON A, B and C, Babel and the primary regex run used CPU 4.
JSON D and the independent readers used CPU 2. We omitted frequency
readings for C because the monitor sampled the wrong core. An earlier
B launch ended during counter collection before the tier check.
Its [18 timings](direct-branches-interrupted.csv) are separate.

| Experiment | Times | Counters | Summary |
| --- | --- | --- | --- |
| Combined | [Rounds](direct-branches-times.csv) | [Passes](direct-branches-counters.csv) | [Results](direct-branches-summary.csv) |
| Decimal scan | [Rounds](decimal-scan-times.csv) | [Passes](decimal-scan-counters.csv) | [Results](decimal-scan-summary.csv) |
| Comparison only | [Rounds](direct-compare-times.csv) | [Passes](direct-compare-counters.csv) | [Results](direct-compare-summary.csv) |
| Regex repeat | [Rounds](regex-steps-times.csv) | [Passes](regex-steps-counters.csv) | [Results](regex-steps-summary.csv) |
| List proof trial | [Rounds](list-proof-times.csv) | [Passes](list-proof-counters.csv) | [Results](list-proof-summary.csv) |

## Plain number formatting

![Paired speed changes for plain numeric formatting](plain-format-speed.svg)

**Exporting sensor records took 12.4% and 13.4% less time.**
The [sensor workload](sensors.lisp) writes and checks 200,000 rows.
The two launches took 183 and 185 ms before, 160 ms in both after,
and 76 ms on SBCL. EGCL retired 6.46% fewer instructions and used
12.5% and 13.4% fewer cycles.

**CL-JSON still takes about 1.95× SBCL's time.** In seven rounds with
the new build and SBCL within 3% of 2.3 GHz, separate medians were
2.778 and 1.428 seconds. Parity requires saving another 1.35 seconds,
or about 49% of EGCL time. Only two rounds matched across all three
builds. CL-PPCRE's paired estimate was 6.8% faster. Babel moved by
less than 0.1%. Both intervals include a slowdown.

### Checking the JSON result

The two initial JSON launches were 3.8% and 16.7% slower on paired
elapsed time. In B the original build sometimes ran at 2.85–2.99 GHz
while the new one ran at 2.30 GHz. Cycles fell 1.6% in A but rose 3.4%
in B. Both time intervals include a speedup.

![Unadjusted elapsed changes and CPU frequencies in 36 JSON pairs](format-json-clocks.svg)

Two fresh EGCL-only repeats alternated the order on CPU 4 for
12 pairs each. C saved 0.34% and D saved 1.20%. Across those 24
pairs the estimate was 0.75%, with a 95% bootstrap interval from
0.30% slower to 1.37% faster. The new build used 1.8% and 0.1% more
cycles in separate passes. The large slowdown did not repeat.

Across all 36 pairs, median time saved was 0.34%. In 18 pairs where
the higher mean CPU frequency was at most 1.03 times the lower,
median time saved was 0.98%. The remaining 18 pairs showed an 11.14%
slowdown. This split examines clock variation after observing it.
The intervals measure round-to-round variation and do not account for
differences between fresh processes. **The JSON result is inconclusive.**
See [all paired times and frequencies](format-json-rounds.csv)
and [counter passes](format-json-counters.csv).

### What the formatter avoided

In the [previous profile](paired-stores-flames.svg), writing a number
inside an association list took 143 ms on EGCL and 44 ms on SBCL.
EGCL's installed T2 `WRITE-JSON-NUMBER` contained 14 call sites in
1,210 bytes. SBCL's 333 bytes included one call at +0xc7 and tail
jumps at +0x125 and +0x141. These are static counts, including
uncommon paths. Following the calls into EGCL's `%PLAN-TEXT` showed
work that the simple directives could skip.

Plain `~F` already has all the precision it needs after obtaining
the shortest digits. The new path goes directly to the fixed layout
routine. Integers under `~D` and explicit radices go straight to
digit conversion. Short strings that fit the current buffer use the
existing checked bulk copy.

Two further launches on CPU 2 compared three EGCL builds. The
formatting changes alone saved 12.5% and 11.7% on sensor export.
Bulk copying saved a further 0.6% and 1.7% relative to that build.
See the [three-build timings](format-steps-times.csv),
[counters](format-steps-counters.csv) and [estimates](format-steps-summary.csv).

### Warm call paths

![Matched CL-JSON call stacks after numeric formatting](plain-format-flames.svg)

The [path totals](plain-format-paths.csv) use two requests on CPU 2
after 14 warmups. We identified RUN in 2,652 of 2,655 EGCL samples
and 1,226 of 1,228 SBCL samples. EGCL used a frame-pointer build.
The baseline column uses the previous profile. The captures had
different clock speeds. Use them to locate work and the release
build timings to judge speed.

Excluding collection, writing numbers now took 123 ms versus 53 ms
on SBCL. Reading numbers took 199 ms versus 41 ms. Encoding alists
still accounts for 895 ms versus 315 ms, including 270 ms versus
83 ms for keys. Collection alone varied from 240 ms in the previous
EGCL profile to 307 ms in this one.

### Measurement details

The [timings](plain-format-times.csv), [counter passes](plain-format-counters.csv)
and [summary](plain-format-summary.csv) compare `8886e4f61` with
`126323b8a` on shared x86-64 Linux. The baseline labeled *Paired stores*
has the same implementation as `c451267de`. For each chart we rotated
and reversed the request order on CPU 4 unless specified. A and B
started fresh processes. We used 12 JSON, 116 CL-PPCRE and 18 other
warmups, then three requests through the driver. The timed runs held
44 JSON functions, 53 CL-PPCRE functions, eight Babel converters,
one sensor export or three filter functions in T2. SBCL used identical
input and validation. Hardware counters ran separately.

The charts show median paired savings and median time ratios within
rounds. Summaries also include separate medians. Each 95% interval
resamples paired changes 10,000 times within the launch, with seed 5066.

### Character store trial

![Paired savings from carrying a character check through a store](guarded-store-speed.svg)

**We kept the original compiler.** In the [word filter](filter-words.lisp)
both launches retired 1.31% fewer instructions. One was 7.4% slower,
the other 3.6% faster. CL-JSON used 0.5% and 1.6% fewer cycles, but
its paired elapsed estimates were 8.1% and 6.4% slower. Both intervals
include a speedup. Only one round matched all three CPU frequencies
within 3% of 2.3 GHz. Babel changed by 0.1%.

CL-PPCRE slowed 3.0% and made 5.4 million more calls. A separate
counter repeat on CPU 2 after 116 warmups showed 73.67 million calls
in each build on the last pass. Both installed the same T2 names
and sizes in the timing run. The cause of the extra calls is unresolved.

In the installed T2 string writer, an earlier test at +0x51
established that the value was a character. The trial kept the
cursor in registers across the write. The successful store
proved the exact index was a fixnum, so the increment no longer
needed its own test. The code shrank from 832 to 807 bytes.

```asm
EGCL before                     EGCL trial
10e  mov    %edx,%ecx            dc  test   $1,%r11b
110  and    $15,%ecx             e0  jne    miss
113  cmp    $9,%ecx              e6  cmp    1(%rax),%r11
116  jne    miss                 ea  jae    miss
11c  shr    $4,%edx              f0  lea    9(%rax,%r11,2),%rax
11f  mov    %edx,9(%rax,%r11,2)  f5  mov    %rsi,%r11
124  mov    -16(%rbp),%rbx       f8  shr    $4,%r11d
128  mov    -32(%rbp),%rdi       fc  mov    %r11d,(%rax)
12c  test   $1,%dil              ff  mov    %rsi,-8(%rbp)
130  jne    slow                103  add    $2,%rdi
136  add    $2,%rdi             107  jo     overflow
```

SBCL's `CHARACTER-OUT` checks available space at +0x2c, computes
the new cursor at +0x31, writes it at +0x35 and stores the character
at +0x53. EGCL still has to handle a generic arithmetic result on
overflow and validate the linked cursor setter.

[Timings](guarded-store-times.csv) · [Counters](guarded-store-counters.csv)
· [Summary](guarded-store-summary.csv)

### Rechecking the stream before updating its cursor

![Effect of checking the output layout once](layout-reuse-speed.svg)

In a separate trial, the linked setter reused the structure layout
established by a read on every path reaching the write. At +0x15a,
the installed writer now checks the slot bound. The repeated tag
and layout tests are gone. It still checks the setter binding and
keeps both garbage collector barriers. The old slot can hold a
reference, and overflow calls the generic arithmetic helper at +0x307
in the original code. That path rejoins at +0x140 with a result
that could be a bignum.

This reduced code size from 832 to 805 bytes. The word filter
retired 2.05% fewer instructions in both CPU 2 launches but ran
2.0% faster in A and 2.2% slower in B. We stopped the experiment
after this screen.

[Timings](layout-reuse-times.csv) · [Counters](layout-reuse-counters.csv)
· [Summary](layout-reuse-summary.csv)

## Control dispatch and symbol reads

**Neither experiment closed the CL-JSON gap.** Both used the
[small allocation changes](#small-strings-and-structures) on main
(`c451267de`, labeled *Paired stores*) as the starting point.
The changes below stayed experimental. The latest accepted result
remains **2.716 seconds versus 1.424 for SBCL** at comparable clocks.

### Calling the selected handler directly

![Paired speed changes from direct control handlers](direct-entries-speed.svg)

The [matched stacks](paired-stores-flames.svg) led from writing
an alist member to establishing and restoring restarts. In the
[restart workload](restart-rows.lisp), EGCL's installed
`BOUNDED-FIELD` calls through `[r15+0xa0]` at both +0x6c7 and +0x6e1.
The shared dispatcher saves six registers and reserves roughly
1,000 bytes of stack before selecting a handler. SBCL restores the
restart list and binding stack pointer directly with stores to
`[r13+488]` and `[r13+16]`.

The trial selected handlers at compile time. Those calls now use
`[r15+0x258]` and `[r15+0x218]`. The unwind at +0x106d still goes
through the shared dispatcher. Restart validation saved **10.0%
and 7.9%** across two fresh launches, with 6.6% fewer instructions.
CL-JSON used 1.8% and 0.3% more cycles. Its timing intervals include
both gains and losses. Neither Babel nor CL-PPCRE showed a clear win.

To isolate the dispatch choice, we switched the entry pointers
between requests in one process, keeping the installed Lisp code
fixed. We reversed the starting order in the second launch. Restart
validation saved 9.4% and 9.8%. CL-JSON saved an estimated 1.0% and
3.8%, with intervals spanning zero and cycle savings of 1.2% and
0.04%. The evidence for adding 19 runtime entries and changing the
ABI is weak outside restart-heavy code.

The [fresh-process timings](direct-entries-times.csv),
[counters](direct-entries-counters.csv) and
[summary](direct-entries-summary.csv) include SBCL. The
[same-process timings](in-process-times.csv),
[counters](in-process-counters.csv) and [summary](in-process-summary.csv)
compare only the two EGCL paths on CPU 2.

### Keeping a second symbol in each cache slot

![Paired speed changes with a second cached symbol](second-slot-speed.svg)

Alternating reads of two symbols can evict each other. The trial
checked a second identity on a miss and invalidated cached values on
writes, binding restoration and collection. In the first JSON launch,
sampled calls to `%RESIDENT-VALUE` fell from an estimated 4.24 million
to 2.34 million. Calls to `symbol_cell` fell from 13.52 million to
11.32 million. Those counts come from sampled branches in launch A.

**CL-PPCRE slowed 2.3%** in its one launch. CL-JSON used 2.1% and
1.1% more cycles. Babel and restart validation barely changed.
The extra lookup did too little for the applications to justify
keeping it. See the [timings](second-slot-times.csv),
[counters](second-slot-counters.csv) and [summary](second-slot-summary.csv).

Both charts use warmed runs on CPU 4 of the same shared x86-64 Linux
host. A and B are separate launches. We rotated and reversed the order
of EGCL, the trial and SBCL. We checked stable T2 coverage after 12
JSON, 18 restart or Babel, and 116 CL-PPCRE warmups. Each chart shows
the median time saved within rounds and the median ratio to SBCL.
The 95% intervals resample paired changes within each launch 10,000
times. The summaries also give separate medians. Counter passes ran
separately from timing.

## Small strings and structures

![Paired time savings with 95% bootstrap intervals and warmed comparisons with SBCL](paired-stores-speed.svg)

**Log redaction ran 4.7% and 5.5% faster. CL-PPCRE ran 2.1%
faster in one launch.** The [redaction workload](redact-output.lisp)
writes 100,000 log lines using ordinary string output streams. Both
launches retired over 7% fewer instructions and roughly 8% fewer calls.
CL-PPCRE saved 0.45% of instructions and 2.7% of cycles. Its interval
measures variation within one process per implementation.

**CL-JSON took 1.91× SBCL's time in both launches** using the median
of the ratios within rounds. Six rounds had mean CPU frequencies for
the candidate and SBCL within 3% of 2.3 GHz. Their separate medians
were 2.716 and 1.424 seconds, also 1.91×. Parity still requires
saving about 1.29 seconds, or 48% of EGCL time. Only four rounds
matched across all three builds. The paired estimates favor the
change by 7.5% and 5.6%, but both intervals include a slowdown.
Instructions fell 1.7% and 7.1%. Cycles fell 0.6% and 4.6%.

Babel is a useful warning about comparing separate medians. In round 6
of launch A the baseline took 81 ms near 4.8 GHz. The candidate took
159 ms near 2.27 GHz. That put the two medians on opposite sides of
the frequency change. The median of the paired changes was a 0.34%
slowdown, with a 95% interval from 1.38% slower to 1.72% faster.
The two counter passes put cycles within 0.14% and instructions within
0.02%. Reversing the launch order gave a 0.19% slowdown
with an interval spanning zero. Cycles rose 0.97% in that repeat.

The [individual times and CPU frequencies](paired-stores-times.csv),
[separate hardware counts](paired-stores-counters.csv) and
[summary](paired-stores-summary.csv) compare `c451267de` with
`e8536489b` on a shared x86-64 Linux host. Each launch used fresh
processes. After 12 CL-JSON, 116 CL-PPCRE or 18 Babel or redaction
warmups we ran three more requests through the driver. The timed
requests rotated and reversed order on CPU 4. T2 counts stayed at
44 JSON functions, 53 CL-PPCRE functions, eight Babel converters
and three redaction functions. SBCL used the same input and checks.

The chart shows median paired savings and the median of the candidate
to SBCL ratios within rounds. The summary also includes separate
medians and their ratio. Positive savings mean less work or time.
The 95% intervals resample paired changes 10,000 times with seed 5066.

### From the key writer to the allocator

Writing a JSON key starts a string output stream. T2 `%OPEN-BUFFERED`
calls the vector allocator at +0xa9 and the structure allocator at
+0x17e. SBCL's `%MAKE-CHARACTER-STRING-OSTREAM` reserves space inline.
For the first reservation it loads the cursor at +0xe, adds 208
bytes, compares against the limit, then stores the new cursor at +0x1f.
It repeats the pattern for 144 bytes at +0x3f.

EGCL still makes the two calls. A zero-filled string or a structure
whose exact layout is already known can now use existing nursery
space directly. The general allocator handles a first allocation,
an exhausted nursery, a cache miss or a structure containing raw words.
The fast path still checks the collection budget. The structure copy
loop uses four pairs of 16-byte loads and stores per iteration on this
machine. Previously each field needed its own block index, bounds
check and choice of word.

In separate branch samples for CL-JSON A, estimated instructions in
allocation routines fell from 1.72 billion to 1.04 billion. Estimated
calls to the dynamic variable reader rose from 2.68 million to 5.04
million. [Cache collisions vary between processes](#symbol-reads-across-fresh-processes).
The whole request saved far less work than the allocator alone.

### Where time still goes

![CL-JSON call stacks for the allocation change and SBCL](paired-stores-flames.svg)

The [path breakdown](paired-stores-paths.csv) uses two requests after
14 warmups. The new profiles used CPU 2 and a frame-pointer build of
EGCL. The earlier baseline profile came from the local exit study.
CPU speed can differ across captures. Use the separate release timings
above for speed comparisons.

Encoding association lists took 898 ms of user CPU time in EGCL
against 307 ms in SBCL. Writing member values and surrounding work
accounted for 483 vs 153 ms. Writing keys took 241 vs 91 ms.
Across the request, EGCL spent 179 ms in the control dispatcher
itself, including 54 ms directly under the list encoder and 35 ms
under the string decoder.

## Local exits across special bindings

**Warmed CL-JSON took 1.94× SBCL’s time in two fresh confirmation
launches.** The medians were 2.745 s for EGCL and 1.4155 s for SBCL
in 13 rounds near 2.3 GHz. Twelve of the 13 were under 2×. That puts
EGCL about 86 ms inside the threshold on this sample. Parity still
requires saving 1.33 s, about 48% of the current time.

![Elapsed ratios for all 32 paired CL-JSON requests](local-confirm-speed.svg)

[All 32 pairs and clock samples](local-confirm-times.csv) compare the
[local exit change](https://github.com/atgreen/evergreen/pull/1574)
with SBCL. Each launch warmed both processes for 12 requests and ran
three settling requests. The timed requests alternated order on CPU 4
on shared x86-64 Linux. B reversed the starting order. EGCL retained
44 CL-JSON and 27 library T2 functions.

The chart highlights rounds where both processes averaged within 3%
of 2.3 GHz, the [same rule as before](#live-t1-stack-maps-and-shorter-tag-checks).
The ratio of medians was 1.93× in A and 1.96× in B. Allowing any pair
of frequencies within 3% of one another gave 1.93× in 16 rounds.
Across all 32 pairs, the median of individual ratios was 1.91×.
Frequency samples are approximate. These runs cover two launches on
one machine. [Separate counters](local-confirm-counters.csv) recorded
21.8–22.4 billion user instructions for EGCL and 8.8 billion for SBCL.

### How much did the compiler change help?

![Warmed local exits, saved frame maps and SBCL](local-bindings-speed.svg)

**Restart validation saved 12.3% and 13.1% in paired time.** Both
launches retired 14.3% fewer instructions. We used the
[restart validator](restart-rows.lisp) with 55,000 rows per request.
SBCL still ran about 3.9× as fast.

**The CL-JSON effect is uncertain.** The prior compiler also came in
under 2× in these launches. Paired elapsed time fell 5.0% in A and
3.5% in B. The 95% intervals include zero. Cycles fell 1.3% and
0.05%, while instructions rose about 0.2% in both. The improvement
in the confirmation runs relative to older reports cannot be
attributed to the local exit change alone.

CL-PPCRE used 2.3% fewer cycles with 0.2% more instructions. Its 1.7%
paired time saving has a wide interval. Babel saved 0.36% in paired
time with effectively unchanged instructions and 0.06% more cycles.

The [times](local-bindings-times.csv), [counter passes](local-bindings-counters.csv)
and [paired intervals](local-bindings-summary.csv) compare against
ff0c7b981. We rotated three processes after 12 JSON, 116 CL-PPCRE or
18 Babel and restart warmups and three settling requests. T2 coverage
stayed stable during timing. Each launch had six JSON or nine other
rounds, followed by two counter passes in opposite orders. The 95%
intervals resample complete rounds 10,000 times with seed 5066.
The charts show independent medians, which can differ from the paired
percentages.

### Why local returns took the unwinder

Follow the [earlier object writer profile](verified-frames-flames.svg)
through `ENCODE-JSON-LIST-GUESSING-ENCODER`. It installs a restart to
switch from array to object encoding. The successful path of a
`RESTART-CASE` can leave a local block across a special binding and
a catch. EGCL installed a target, selected it at return and entered
the general unwinder even when the destination was known.

Here are excerpts from the installed x86-64 `BOUNDED-FIELD` function
in the independent validator. The offsets on the right are relative
to the start of SBCL’s listing. The snippets omit argument setup.

```asm
EGCL T2 with local exits                  SBCL
+6b7  mov edx,0ch       ; unbind          +19e  mov rax,[r13+16]
+6c7  call [r15+0a0h]                     +1a5  sub rax,16
+6d1  mov edx,4         ; pop catch       +1a9  mov rbx,[rax]
+6e1  call [r15+0a0h]                     +1ac  mov [r13+488],rbx
+6e8  jmp +e7e                            +1b9  mov [r13+16],rax
                                          +1bd  jmp L3
```

The old validator installed the target at +ed and had three runtime
return sites. The new body shrank from 4,448 to 4,248 bytes. SBCL
uses 530 bytes and restores the thread binding inline. EGCL keeps its
runtime helpers for the individual restores and emits them innermost
first. Crossings of arbitrary cleanup code, conditional PROGV bindings
and targets that can escape still use the unwinder.

### The remaining object writer gap

![Matched warm JSON profiles after local exit lowering](local-bindings-flames.svg)

In the [profile breakdown](local-bindings-paths.csv), encoding
association lists took 872 ms of user CPU against 274 ms for SBCL.
Member values and surrounding work account for 301 ms of the gap,
writing key strings for another 190 ms. Decoding keys separately
cost 281 vs 84 ms. The runtime control dispatcher still accounted
for 171 ms in its own instructions.

The separate profiles used 14 warmups, a counter pass and two sampled
requests per process. EGCL had frame pointers and 44 stable CL-JSON T2
functions. RUN appeared in 2,525 of 2,527 EGCL stacks and 1,085 of
1,088 SBCL stacks. The baseline column reuses the previous profile.
The table separates collection and groups equivalent work despite
different stacks. Parent times include children. Process clocks may
differ, so use the release timings above to judge elapsed performance.

## Live T1 stack maps and shorter tag checks

**Warmed CL-JSON took 2.882 s against SBCL’s 1.418 s at similar CPU
speeds.** That is **2.03×**. EGCL needs to save another 47 ms to reach
2× on this sample and 1.46 s to reach parity. The combined prototype
had reached 1.96×. The [merged compiler](https://github.com/atgreen/evergreen/pull/1572)
did not repeat that result.

![Warmed timings for the merged compiler, the prior compiler and SBCL](verified-frames-speed.svg)

The chart includes all nine rounds per launch. The raw ratios were
1.84× and 2.34×. This shared machine changed CPU speed between
requests on the same core. To compare similar speeds we selected
rounds where EGCL and SBCL each averaged within 3% of 2.3 GHz.
Four of 18 rounds qualified, with only one matching all three builds.
The headline uses the ratio of the two medians in those four rounds.
The small sample leaves considerable uncertainty.

* **CL-JSON** used 0.8% and 1.6% fewer cycles. Paired time fell 2.8%
  in A and rose 0.1% in B. Instructions fell 1.6% in A and rose 1.0%
  in B. Both elapsed time intervals include zero.
* **CL-PPCRE** used 7.2% fewer cycles and 4.1% fewer instructions.
  The paired time saving of 7.3% has a wide interval ranging from
  36.4% slower to 7.9% faster.
* **Babel UTF-8/16** saved 0.4% in paired time and 0.7% in cycles.
  SBCL remains 2.47× as fast. The field reader retired 2.2% fewer
  instructions in both launches with no clear timing change.

### Where time remains

![Matched CL-JSON call paths in the merged EGCL and SBCL](verified-frames-flames.svg)

The [path breakdown](verified-frames-paths.csv) uses main-thread user
CPU time per request. Each process warmed for 14 requests, ran one
counter pass, then ran twice under sampling. EGCL had 44 application
T2 bodies installed throughout sampling. We found RUN in 2,346 of
2,349 EGCL samples and 1,037 of 1,040 SBCL samples. The chart shows
inclusive stacks. The table separates collection and assigns each
sample to one terminal group. The baseline column reuses the prior
profile. Clock speed can vary between profiles. Use these times to
rank costs and the separate release timings above to assess speed.

Writing association lists took 824 ms against 242 ms. The largest
part of that gap was writing member values and the surrounding work
(438 vs 123 ms), followed by turning keys into strings (247 vs 73 ms).
Within member values, writing numbers took 138 vs 28 ms. EGCL spent
56 ms extracting decimal digits under the fixed-point formatter.
The largest single EGCL function across the request was the runtime
control dispatcher at 188 ms excluding its callees.

In launch A, estimated T1 stack writes fell from 1,052 to 760 million.
The longer tag checks fell from 318 to 29 million. Calls to
`%RESIDENT-VALUE` rose from 4.6 to 9.0 million, including a rise from
0.5 to 4.4 million in `DECODE-JSON-STRING`. SBCL loads a thread slot by
offset there. EGCL masks the symbol address, compares the cached
identity and calls a helper on a miss. In the separate profile, the
helper took 42 ms across the request and had no samples under that
string reader. This is another example of
[process variation](#symbol-reads-across-fresh-processes).

### The combined prototype

![Warmed timings before finalizing the stack map implementation](combined-frames-speed.svg)

The [prototype](combined-frames-summary.csv) also forwards temporary
copies in small T1 helpers. It reduced CL-JSON cycles by 3.3% and 7.2%
and instructions by 3.4% and 4.9%. Paired elapsed time fell 3.4% and
7.4% with both intervals spanning zero. Five pairs near 2.3 GHz gave
2.773 s against 1.413 s. The final version passes the stack map planner
explicitly and uses shared control-flow analysis. We rebuilt it and
repeated the measurements in fresh processes.

### What the compiler removed

The [prior JSON profiles](float-arithmetic-flames.svg) show that string
decoding and the object writer both contribute to the gap. On the key
writer path, `WRITE-JSON-CHARS` searches a list using `%RASSOC-EQ`.
SBCL subtracts a tag with LEA and tests the low bits. EGCL uses that
sequence for some T2 guards. The shared emitter still copied the
value, masked it and compared it. Here is the character test at
entry to the installed T2 function. The value in RAX is preserved.

```asm
Prior EGCL                   Shorter tag check
movl %eax,%r11d              leal -9(%rax),%r11d
andl $0xf,%r11d              testb $0xf,%r11b
cmpl $9,%r11d
jne  other                   jne   other
```

The [tag trial](tag-tests-speed.svg) kept the original sequence where
the loader checks the bytes of an indirect call guard. Across launch
A, branch samples put the old three-instruction sequence at 325 million
executions before and 32 million after. That predicts about 293 million
fewer instructions. Separate hardware counters recorded 297 and
288 million fewer instructions. In B, calls rose by 9.2 million and
the trial retired 216 million **more** instructions per request.
Paired elapsed time rose 0.8% and 5.0%, with both intervals spanning
zero. On CL-PPCRE it fell 2.4% with wide uncertainty. Babel saved 0.3%.

The [stack map trial](saved-t1-roots-speed.svg) asked which frame
slots must be visible to the garbage collector. EGCL clears 27 slots
at entry to the T2 character reader. SBCL reserves a larger frame
and skips the stores. EGCL's 351 operations include handlers
for escapes and restarts. These require care on transfers of control.
We left that function unchanged and tested the same cost across
fixed-arity T1 library helpers with simpler control flow.

For eligible helpers the compiler uses the live inputs at a poll and
the values surviving a call. The call result does not yet exist when
the callee can collect. The entry to `%CHAR-UPCASE` lost six vector
stores and a scalar clear. `%NONSPACE-P` lost seven vector stores and
a scalar clear. In JSON A, estimated T1 stack writes fell from
1.14 billion to 848 million, including a drop from 332 to 155 million
vector writes. Estimated calls to the variable reader
`%RESIDENT-VALUE` also fell from 8.1 to 4.5 million. That count
[varies independently between processes](#symbol-reads-across-fresh-processes).

JSON cycles fell 1.6% and 2.4%. Paired elapsed time rose 4.6% in A
and fell 5.9% in B. CL-PPCRE and Babel saved 0.7% and 0.2% in paired
time with both intervals spanning zero. The eight T2 converter bodies
in Babel matched in size. Their instruction counts were effectively
unchanged at the application level.

### About the measurements

Each experiment starts three fresh processes on shared x86-64 Linux.
The baseline is the arithmetic change at 504611460. The final
compiler is ff0c7b981. The workloads use
the same inputs and result checks. Timings rotate the builds on CPU 4
after three settling requests. Hardware counters come from two more
passes in opposite order. Branch estimates use two additional requests
per EGCL build in JSON A. Paired changes use the median percentage
saved per round and 10,000 paired bootstrap resamples with seed 5066.
Elapsed ratios use independent medians and can move in the opposite
direction. These intervals measure variation within a launch.

| Experiment | Time and clock samples | Counters | Paired changes and intervals |
| --- | --- | --- | --- |
| Shorter tags | [Times](tag-tests-times.csv) | [Counters](tag-tests-counters.csv) | [Summary](tag-tests-summary.csv) |
| Sparse T1 frames | [Times](saved-t1-roots-times.csv) | [Counters](saved-t1-roots-counters.csv) | [Summary](saved-t1-roots-summary.csv) |
| Combined prototype | [Times](combined-frames-times.csv) | [Counters](combined-frames-counters.csv) | [Summary](combined-frames-summary.csv) |
| Merged compiler | [Times](verified-frames-times.csv) | [Counters](verified-frames-counters.csv) | [Summary](verified-frames-summary.csv) |

## Ratio conversion and finite arithmetic

![Warmed arithmetic and application timings](float-arithmetic-speed.svg)

**Applying ratio factors took 4.3 ms instead of 29 ms. CL-JSON still
varied between 1.51× and 2.30× SBCL.** One JSON launch showed a 9.1%
slowdown. Two follow-up comparisons in a single process per launch
could not reproduce it. We have no reliable JSON speedup here.

### Following a JSON number into FLOAT

In the [earlier profiles](stream-ranges-flames.svg), parsing numbers
cost about 201 ms more than in SBCL. Converting a ratio to a float
could build and shift arbitrary-precision integers. For small operands,
SBCL converts each component and divides. The executed single-precision
paths now line up as follows.

```asm
EGCL ratio_pair               SBCL SINGLE-FLOAT-RATIO
6a2 cvtsi2ssq %rdx,%xmm0      b3a9 cvtsi2ssq %r10,%xmm0
6a7 cvtsi2ssq %rsi,%xmm1      b3b4 cvtsi2ssq %r11,%xmm2
6ac divss     %xmm1,%xmm0     b3b9 divss     %xmm2,%xmm0
```

Each integer must fit exactly within the selected bound (magnitude
at most 2²⁴ for singles or 2⁵³ for doubles). Only the division rounds.
Larger components keep the general conversion. Mixed comparisons
retain their exact semantics.

The [ratio calibration workload](calibrate-ratios.lisp) checks six
sensor readings in both operand orders, 16,384 times per request.
Both the loop and the checking function reached T2.

* [Checked division](ratio-checked-speed.svg) saved 79% of instructions
  but only 26–27% of time. Of 1,522 calibration samples, 730 landed
  near restores of the floating-point control register. Each reading
  went through checked arithmetic for division and multiplication.
* [Direct division](ratio-direct-speed.svg) alone saved 70–71% of time.
  On Linux x86-64, entry to managed code already sets the rounding mode
  and masks hardware exceptions.
* [The merged change](https://github.com/atgreen/evergreen/pull/1570)
  also uses that mode for finite scalar results. Nonfinite results
  go back through the checked operation with the original inputs.
  This saved 85% of time in each launch and closed 90% of the gap.
  SBCL still took only 1.5 ms. With [floating-point factors](calibrate-floats.lisp)
  alone, elapsed time fell 40–41% and cycles fell 46% with unchanged
  call counts.

### Checking the JSON slowdown

We compared 690c90ad2 with 504611460 on a shared Linux x86-64 machine.
Each launch rotated three warmed processes on CPU 4 after three settling
requests. Times exclude profiling. Two separate counter passes checked
the work done. Paired changes use the median percentage saved within
rounds, which can differ from a ratio of independent medians.

* **CL-JSON A** took 1.580 s against 1.048 s in SBCL. Paired elapsed
  time rose 0.4% and cycles rose 0.35%. Branch sampling estimated that
  calls to `%RESIDENT-VALUE` rose from 2.6 to 8.2 million. The
  [symbol lookup path](#symbol-reads-across-fresh-processes) varies
  between launches.
* **CL-JSON B** took 3.041 s against 1.324 s. Paired elapsed time rose
  9.1% (95% bootstrap interval 3.3–18.1%). Instructions rose 5.0%,
  calls rose 7.4% and cycles rose 0.86%. The baseline ran at a higher
  clock in three of six rounds.
* **CL-PPCRE** took 3.84× SBCL's time. Paired time rose 0.9% and cycles
  rose 0.6%. **Babel UTF-8/16** took 2.64× SBCL's time with a 0.2%
  decrease in paired time and a 0.2% increase in cycles.

To hold the code addresses and warmed state fixed, a private diagnostic
build selected the old or new arithmetic outside each timed request.
Each launch on CPU 3 used 14 warmups, four settling requests, eight
alternating pairs and four separate counter pairs. The second launch
reversed the starting order. All 44 JSON T2 functions stayed installed.
Other profiling ran on CPU 4. The paired savings were 2.3% (−9.3 to
7.7%) and 7.4% (−9.3 to 15.3%). Both intervals include zero. This
check leaves clock and collection variability in play. The switch
is absent from the release build. See the [observations](arithmetic-switch-times.csv)
and [paired intervals](arithmetic-switch-summary.csv).

### Where the time went

![Warmed CL-JSON paths after direct arithmetic](float-arithmetic-flames.svg)

The [grouped paths](float-arithmetic-paths.csv) estimate user CPU
time per request from separate two-request captures after warmup.
The new captures had 2,849 EGCL samples and 1,223 SBCL samples.
The earlier EGCL profile supplies the baseline. Collection is separate.
Parsing numbers fell from 226 to 203 ms, including a drop from about
47 to 25 ms in the float conversion path. SBCL took 34 ms for the
whole parse. Other paths grew between captures. Treat these differences
as estimates.

Encoding association lists still cost **680 ms more** than in SBCL,
including 214 ms in key strings. Decoding keys cost another **240 ms**
more, including 163 ms in key conversion. These costs include the work
of their callees.

| Experiment | Times | Hardware counters | Paired results |
| --- | --- | --- | --- |
| Checked division | [Times](ratio-checked-times.csv) | [Counters](ratio-checked-counters.csv) | [Summary](ratio-checked-summary.csv) |
| Direct division | [Times](ratio-direct-times.csv) | [Counters](ratio-direct-counters.csv) | [Summary](ratio-direct-summary.csv) |
| Finite arithmetic | [Times](float-arithmetic-times.csv) | [Counters](float-arithmetic-counters.csv) | [Summary](float-arithmetic-summary.csv) |

## Direct string stream calls

![Warmed speed comparisons for string stream calls](stream-ranges-speed.svg)

**Log redaction ran 4–5% faster. CL-JSON took 1.97× and 2.03× SBCL's
time.** The two JSON launches disagree on the cost of the change.
We still lack a repeatable result within 2×.

### What the writer does

The [redaction test](redact-output.lisp) checks 100,000 rewritten
log lines. It writes a fixed prefix and a slice of the original line.
Both calls have an explicit stream. The second passes a starting
position. A [first trial](direct-streams-speed.svg) simplified only
the default constructor and writes with no keywords. The second write
still went through a wrapper. Calls stayed flat and paired redaction
times changed by less than 0.5% in both launches.

The compiler now passes the string, stream and bounds directly when
it can preserve evaluation order. The public function still handles
computed, repeated and reordered keywords. Here are executed entries
from the JSON workload. SBCL's internal worker also gets the range
directly. The frame sizes show how much storage each entry reserves.
They do not measure the work saved.

```asm
EGCL T1 %WRITE-STRING      EGCL T1 %WRITE-STRING-TO   SBCL %WRITE-STRING
04 sub $0x110,%rsp         04 sub $0xe0,%rsp          ec0 pop 8(%rbp)
0b cmp $1,%rcx             0b cmp $4,%rcx             ec3 lea -0x20(%rbp),%rsp
0f jb  arity_error         0f jne arity_error         ec7 mov %rsi,%r10
15 cmp $0x3fffffff,%rcx    15 mov %rdi,-8(%rbp)       eca mov -0x10(%rbp),%r8
1c ja  arity_error         19 mov %rsi,-0x10(%rbp)    ece mov %rdi,-8(%rbp)
```

* **Redaction** retired about 700,000 fewer calls per request.
  Instructions fell 7.0% and 6.5%, cycles fell 6.1% and 5.8%.
  Paired savings were 5.1% (95% interval 4.6–5.8%) and 4.0%
  (2.2–5.4%). The medians closed 22% and 11% of the gap.
* **CL-JSON A** closed 11% of the gap by raw medians, yet paired
  time rose 0.3% (24% slower to 19% faster). Cycles rose 1.3%
  and instructions rose 3.0%. Branch samples suggest that calls to
  `%MAKE-STRING-OUTPUT-STREAM` fell from about 1.9 million to zero
  observed. Calls into the symbol lookup routine `%RESIDENT-VALUE`
  rose from an estimated 4.3 to 10.4 million. The variation in
  [symbol lookups](#symbol-reads-across-fresh-processes)
  can hide smaller changes in the writer.
* **CL-JSON B** closed 7% of the gap. Paired time fell 3.7%
  (2.0–18.1%), cycles fell 1.7% and instructions fell 0.7%.
  Only three rounds had all three processes within 3% of 2.3 GHz.
  In those rounds the median was 2.982 s against 1.423 s, or 2.10×.
* **CL-PPCRE** was 0.3% slower in paired rounds and used 0.1% more
  cycles. That widened the gap by 0.5%. **Babel** closed 23% by
  raw medians, but paired time fell only 0.3% and cycles rose 0.3%.
  All eight T2 converters matched in size. The baseline also promoted
  `%SLOT-OFFSET`. Neither control provides evidence of a speedup.

### Where JSON time remains

![CL-JSON profiles after direct stream calls](stream-ranges-flames.svg)

[Grouped paths](stream-ranges-paths.csv) align equivalent operations
and separate collection. The [previous profile](block-copies-flames.svg)
provides the baseline column. Each profile is a separate capture on
a shared machine, so differences between profiles are approximate.

The constructor wrapper disappeared. The buffered constructor itself
still used 52 ms. Assigning each sample to the deepest matching
constructor, string or character writer, grower or result extractor
gave 316 ms before and 284 ms after, excluding GC. The writer alone
went from 46 to 48 ms. The profiles give little reason to expect more
changes to keyword handling to close the gap on their own.

Encoding association lists took **648 ms more** than SBCL. Of this,
190 ms went to converting keys to strings and 335 ms to other work
inside the member writer. Writing numbers accounted for 111 ms of
that 335 ms. On the decode side, parsing numbers cost an extra 201 ms.
These two number paths together account for about 312 ms of excess
main-thread CPU. Only a fraction may be recoverable.

The two new profiles cover two requests each after 14 warmups and one
counter pass on CPU 4. EGCL held 74 T2 bodies throughout, including
44 in CL-JSON. Of 2,585 EGCL and 1,079 SBCL samples, 9 and 20 had
unknown leaves. Three on each side lacked the application root.
Median depths were 56 and 32. No lost events were reported.

### Measurements for direct stream calls

The [raw times and clocks](stream-ranges-times.csv),
[separate counter passes](stream-ranges-counters.csv) and
[paired summary](stream-ranges-summary.csv) compare `c4da42161`
with the direct range changes in [#1568](https://github.com/atgreen/evergreen/pull/1568).
We rotated processes on CPU 4 on shared x86-64 Linux. Each launch used
12 JSON, 116 CL-PPCRE or 18 Babel or redaction warmups and three
settling rounds. Tiers stayed stable through measurement. Intervals
use 10,000 resamples of paired rounds within each launch. The first
trial's [times](direct-streams-times.csv), [counters](direct-streams-counters.csv)
and [summary](direct-streams-summary.csv) include its single JSON launch.

## Forwarding temporary copies in T1

![Warmed application times before and after forwarding](block-copies-speed.svg)

**The [field reader](read-fields.lisp) ran 3–5% faster. CL-JSON
still took 2.14× SBCL at comparable clock speeds.** The compiler
can now use a value directly when a temporary exists only to hold a
copy of it. This affected T1 library functions called from warmed T2
code. Both EGCL builds promoted the same 44 JSON application functions,
53 CL-PPCRE functions and eight Babel converters.

### Checking the clock effect

CL-JSON took **1.85× and 1.73×** SBCL in A and B. In both launches
the trial got a faster core during its turns. The median of the mean
clock speeds per request rose from 2.34 to 2.63 GHz in A and from
2.61 to 3.22 GHz in B. The raw medians closed 21% and 42% of the
gap, while cycles fell only 0.3% and 3.6%.

For C we doubled the rounds and chose a frequency range before
launching. All 12 rounds per build appear in the chart. The second
row below includes requests with a mean clock within 3% of 2.3 GHz,
requiring at least four per build. This is a diagnostic subset of C.
The system clock policy stayed unchanged.

| CL-JSON C | Direct branches | Forward copies | SBCL | Trial / SBCL | Gap closed |
| --- | ---: | ---: | ---: | ---: | ---: |
| All requests | 2.911 s | 2.861 s | 1.418 s | 2.02× | 3.4% |
| Similar clocks | 3.076 s (6) | 3.046 s (5) | 1.425 s (7) | 2.14× | 1.9% |

The median paired saving in C was 1.0% with a 95% interval from
1.2% slower to 5.6% faster. All three JSON intervals include zero.
C used 0.4% fewer cycles while instructions rose 0.5% and calls
rose 1.5%. At similar clock speeds the trial still needs to save
**196 ms** to reach twice SBCL's time.

* **Reading fields** saved 5.4% and 4.2% in paired rounds. Calls
  stayed constant. Each request ran 28.4 million fewer instructions
  (3.75%) and used 4.8% and 4.5% fewer cycles. Both paired intervals
  exclude zero. The change closed 6.8% and 6.1% of the gap.
  A further check on the final build saved 3.4% in paired time,
  3.75% in instructions and 4.5% in cycles, closing 4.6% of the gap.
* **[Validating rows](restart-rows.lisp)** used 1.0% fewer instructions
  and 1.1–1.5% fewer cycles. Paired time fell 2.0% and 1.7%.
* **CL-PPCRE** moved from 827 to 785 ms with 4.8% fewer cycles.
  **Babel** moved from 160.2 to 160.7 ms with less than 0.1%
  change in cycles. The paired intervals for these two workloads
  and both row validation launches include zero.

### Where the copies went

A Lisp expression can save the current value of a variable before
evaluating later arguments. For example, in `(list x (incf x))` the
first argument must keep the old value. For a temporary assigned once,
the compiler checks that every read stays in the same region between
labels and that the source remains unchanged up to those reads.

Here is an executed path in `%DIGIT-CHAR-P`. The old code stores the
digit in a second slot and reloads it for the NIL test. On this path
the new code uses the first load. SBCL's decimal parser does the
ASCII digit check directly in registers. The right column shows the
corresponding operation in that specialized loop. EGCL still checks
a general radix in a separate helper.

```asm
EGCL T1 before               EGCL T1 after                SBCL PARSE-INTEGER10
2c7 mov -0x30(%rbp),%rax     2b7 mov -0x30(%rbp),%rax     2774 lea -0x30(%r9),%rdi
2cb mov %rax,-0x70(%rbp)                                  2778 cmp $9,%rdi
2cf mov -0x70(%rbp),%rax                                  277c ja  non_digit
2d3 cmp 0x20(%r15),%rax      2bb cmp 0x20(%r15),%rax
2d7 je  no_digit             2bf je  no_digit
```

In JSON A, branch histories suggest about **176 to 148 million**
immediate T1 reloads per request. We counted a register store to a
frame slot followed immediately by a load from that slot in the same
sampled path, scaling by retired taken branches. These are estimates.
Calls from the dynamic variable reader into the symbol handler rose
from an estimated 4.0 to 6.5 million in this launch. Across launches
total calls moved in both directions.

### Checking the application profiles

[Before](block-baseline-flames.svg) and [after](block-copies-flames.svg)
flamegraphs compare each EGCL build with the same SBCL run.
[Grouped paths](block-copies-paths.csv) align equivalent operations
and separate GC. Child rows are included in their parents.

The main thread used 2.64 s before, 2.84 s after and 1.00 s in
SBCL in these separate profile captures. The increase is a reason
to check regressions. The unprofiled rounds do not establish a
consistent change in either direction. Encoding association lists
accounted for 618 ms of excess CPU time before and 672 ms after.
Of that, converting keys to JSON strings accounted for 215 and
271 ms. Decoding keys added another 220 and 227 ms over SBCL.
These paths offer more room than the remaining digit checks.

We recorded two requests per process after 14 warmups and one
counter pass. We discarded an earlier capture in which the T2 count
rose from 73 to 74. The retained EGCL runs held 74 installed T2
bodies throughout. Before, after and SBCL had 2,591, 2,767 and
1,090 samples with median depths 56, 56 and 32. There were 4, 6 and
25 unknown leaves, three samples per build missing the application
root and no reported lost events.

[Individual times and clocks](block-copies-times.csv),
[separate hardware counters](block-copies-counters.csv) and
[summary with paired intervals](block-copies-summary.csv) use
the direct-branch baseline at `f9f523b5f` and a trial build with the
same forwarding rule as the change here. The helper moved next to
frame packing for testing after these measurements. The harness
rotated build order on CPU 4 on shared x86-64 Linux. Intervals use
10,000 resamples of paired rounds within each launch.

## Splitting runtime handlers

![Separate handlers for control and symbol operations](split-dispatch-speed.svg)

**Validating rows took 7–8% less time. CL-JSON showed no consistent
improvement.** This experiment used the stream-call baseline at
`25aa692c3`, before the [numeric loop change](#direct-branches-for-numeric-loops).
The trial stays out of the default build.

In the [warmed JSON profiles](#comparing-warmed-json-stacks), about
266 ms of EGCL CPU time passed through the control handler. The list
encoder and string decoder accounted for about 70 and 60 ms of that.
[SBCL can install a dynamic binding directly](#following-the-control-calls).
EGCL enters a routine that also handles throws, restarts and cleanup.
Even a simple operation saves six registers and reserves 1,000 bytes
before selecting its handler.

The trial split control and symbol operations into separate routines.
The x86-64 control entry now selects a handler before setting up its
frame. These excerpts end at the range check.

```asm
Stream calls                 Split dispatch
push %rbp                    push %rax
push %r15                    dec  %edx
push %r14                    cmp  $0x12,%edx
push %r13                    ja   0x47e65a
push %r12
push %rbx
sub  $0x3e8,%rsp
mov  %r8,0x18(%rsp)
mov  %edx,%r12d
mov  %rsi,0xb8(%rsp)
mov  $0x28,%ebp
lea  -0x15527d(%rip),%r13
lea  -0x1(%r12),%r14d
cmp  $0x12,%r14d
ja   0x4dc47f
```

* **[Row validation](restart-rows.lisp)** ran `(validate-rows 55000)`
  in the application package with its checksum enabled. Two fresh
  launches saved 7.6% and 7.0% in paired rounds, closing 10.4% and
  9.5% of the gap to SBCL. Calls rose 2.9% while cycles fell 6.6%
  and 7.7%.
* **CL-JSON A** went from 2.829 to 3.017 s against 1.421 s for
  SBCL. That widened the gap by 13.3%. **B** went from 2.918 to
  2.886 s against 1.313 s, closing 2.0%. The median paired change
  favored the trial by 2.3% in A and the baseline by 2.3% in B.
  Both intervals include zero. Cycles fell 3.1% in A and rose 0.4% in B.
* **CL-PPCRE** went from 834 to 813 ms and used 2.5% fewer cycles.
  **Babel** went from 159.9 to 159.3 ms and used 0.8% more cycles.

The sampled branch paths in A suggest 1.62 to 1.49 billion instructions
for control and 1.19 to 0.61 billion for symbol operations, counting
the selector **and** its handlers. Variable lookup also ran less often
in this launch, so the shorter entry sequence cannot take credit for
the entire difference. Control code grew from 7,094 to 11,562 bytes.
The next question is how often generated code can avoid the call.

The [individual times](split-dispatch-times.csv) rotate all three
builds on the same shared core after promotion. The [summary](split-dispatch-summary.csv)
includes paired bootstrap intervals and the fraction of the median
gap closed. [Two separate counter passes](split-dispatch-counters.csv)
record the warmup and promotion counts for each build.

## Direct branches for numeric loops

![Warmed loop and comparison changes on normal tier settings](numeric-branches-speed.svg)

**The [field reader](read-fields.lisp) took about 35% less time with
the normal promotion policy.** It made 45% fewer machine calls, ran
28.7% fewer instructions and used 34–35% fewer cycles. The two launches
closed 39% and 40% of the gap to SBCL. All three medians roughly doubled
between launches on the shared host. Compare builds within each
launch.

Two changes work together. The numeric library uses `<` directly,
removing the three-way comparison described [below](#branching-directly-on-a-comparison).
The compiler uses its usual conditional branch for the test of a
primitive `LOOP WHILE`. Previously this loop requested a Lisp value
even though it only needed to know which way to branch.

**CL-JSON took 1.97× and 2.20× SBCL.** In A, medians moved from
2.97 to 2.80 s against 1.42 s for SBCL. In B, they went from
3.02 to 3.01 s against 1.37 s. That closed 10.7% and 0.7% of
the gap. The paired estimates favor the change by 3.0% in A
and favor the baseline by 1.4% in B. Both intervals include zero.
Cycles rose 0.3% in A and fell 0.9% in B. There is no reliable
JSON gain here. The 2× milestone remains open.

**CL-PPCRE** moved from 814.2 to 816.5 ms. It made 2.5% fewer
calls and used 0.4% fewer cycles. The extra calls in the diagnostic
experiment below did not recur here. **Babel** went from 159.5 to
159.7 ms. Its SBCL median was 44.0 ms, with individual requests from
31 to 64 ms. Both paired timing intervals include zero.

### Following the loop through both tiers

The installed digit loop now goes from the compare to an exit or a
string access. SBCL keeps the untagged index in a register. EGCL still
reloads the string and index from the frame and checks the string and
bounds. The [matched stacks](#comparing-warmed-json-stacks) put only
about 2% of the round trip under the integer parser.

```asm
EGCL T1 normal policy           EGCL T2 diagnostic          SBCL decimal parser
ef9  cmp  %rdx,%rsi             b6a  cmp  %rdx,%rsi         3fe  cmp  %r9,%r14
efc  jge  0x115d                b6d  jge  0xdaa             401  jb   0x370
f02  mov  -8(%rbp),%rax         b73  mov  -8(%rbp),%r9      370  cmpb $0xe5,-0xf(%r15)
f06  mov  %eax,%r11d            b77  mov  -0xa0(%rbp),%rbx  375  jne  0x4f9
```

In the [previous T2 sequence](#what-runs-for-each-digit), another
comparison with NIL followed the loop comparison. The new code still
checks the argument types where necessary and can fall back to general
real arithmetic. Offsets are hexadecimal. The SBCL excerpt follows
the taken edge.

### Isolating the loop change

![Isolating the primitive loop branch in the numeric promotion trial](loop-predicate-speed.svg)

This pair starts with [numeric promotion](#letting-t2-compile-the-parser)
enabled in both builds. Only the loop transformation changes. That
shortened the parser by 86 bytes in T1 and 73 bytes in T2. The field
reader used another 5% fewer cycles and finished 4.6% and 5.9% faster
by paired round. The machine call count stayed unchanged.

JSON medians fell from 2.736 to 2.729 s and from 3.018 to 2.833 s,
closing 0.5% and 10.7% of the gap. The ratios were 1.93× and 2.20×.
Both paired timing intervals include zero. Cycles fell by 2.1% and
1.0%. All 44 JSON functions stayed in T2. One additional library
function, `%CONVERT-CASE`, reached T2 in each modified build.
The JSON difference includes this extra promotion.

CL-PPCRE rose from 810 to 826 ms. Cycles rose 2.2%, instructions
1.8% and calls 3.7%. All 53 tracked application functions reached
T2 in both runs. Babel changed by less than 0.1 ms.

Both comparisons use the [same timing protocol](#timing-conditions-and-raw-results).
Reversing process launch order in B is a check on variation across
launches. The intervals only measure variation within each launch.

| Comparison | Individual times | Hardware counters | Paired estimates and gaps |
| --- | --- | --- | --- |
| Normal promotion, both changes against [25aa692c](https://github.com/atgreen/evergreen/commit/25aa692c3bc716ca974d71eeb30b740e363fdc56) | [Times](numeric-branches-times.csv) | [Counters](numeric-branches-counters.csv) | [Summary](numeric-branches-summary.csv) |
| Extra T2 eligibility, loop change only | [Times](loop-predicate-times.csv) | [Counters](loop-predicate-counters.csv) | [Summary](loop-predicate-summary.csv) |

## Numeric comparisons and T2 eligibility

**Two private trials left CL-JSON above twice SBCL's time.**
Both use the [same warmed workloads](#timing-conditions-and-raw-results).
The [matched stacks](#comparing-warmed-json-stacks) attributed 265 ms
to parsing numbers in EGCL and 31 ms in SBCL. Only 57 ms of EGCL's
roughly 3 s request ran under `PARSE-INTEGER`. Even matching SBCL's
3 ms there would recover less than 2% of the whole request.

### Branching directly on a comparison

![Warmed numeric comparison experiment](numeric-comparison-speed.svg)

The numeric library asked a helper for the three-way ordering of
two real numbers and tested whether that result was −1. Branch
sampling estimates about five million entries to the helper in one
JSON request. Using ordinary binary `<` lets the compiler branch on
the comparison and retain the general real-number fallback.

The independent [fixed-column reader](read-fields.lisp) parses a
year, a station number and a signed offset. Each request checks
32,768 sums across four rows. Its time fell **32%** in both launches,
closing 37–38% of the gap with SBCL. It executed 45% fewer machine
calls and 27% fewer instructions. It still took five times as long
as SBCL.

**JSON got slower.** Medians rose from 2.76 to 3.02 s and from 2.69
to 3.01 s, widening the gap by 20% and 25%. The paired estimates were
about 10% slower in both launches. Both intervals include zero.
The original build ran at higher sampled frequencies in both launches.
Cycles fell by less than 1% in separate counter runs. CL-PPCRE moved
from 826 to 815 ms and Babel changed by less than 0.1 ms.

### Letting T2 compile the parser

![Warmed numeric helper promotion experiment](numeric-promotion-speed.svg)

The second experiment starts from the **direct comparison trial**.
It retains bounded numeric routines that read characters or their codes
and compare real numbers. Both `%PARSE-INTEGER` and `%DIGIT-CHAR-P`
reached T2 under the usual heat threshold. All 44 JSON functions
remained in T2. The field reader executed another 6.7% fewer instructions
but made the same number of calls. It sped up in A and slowed down in B.

JSON medians improved from 3.04 to 2.85 s and from 3.04 to 2.95 s,
closing 11% and 6% of the remaining gap in these launches. Neither
paired interval excludes zero. Cycles fell 2.5% in A and rose 1.3%
in B. The result was **2.08× and 2.18× SBCL**. CL-PPCRE slowed
from 816 to 821 ms, with a 0.7% paired slowdown. Babel medians of
106 and 90 ms conceal large clock changes between requests. The
median paired saving was just 0.18% and its interval includes zero.

### What runs for each digit

The two columns show instructions sampled in the installed digit
loops. Hexadecimal offsets are relative to the function entry.
The excerpts omit intervening instructions.

```asm
EGCL T2 %PARSE-INTEGER               SBCL PARSE-INTEGER10
b7e  cmp   %rdx,%rsi                 3fe  cmp   %r9,%r14
b81  jge   0x1760                    401  jb    0x370
ba2  cmp   0x20(%r15),%rdx           37b  mov   1(%r15,%r14,4),%r10d
ba6  je    0x1750                    4e4  lea   -0x30(%r9),%rdi
c81  call  *5(%rax)                  4e8  cmp   $9,%rdi
cad  cmp   0x20(%r15),%rsi           4ec  ja    0x44d
d2b  imul  %rdx,%rax                 3e0  mulq  -0x407(%rip)
d2f  jo    0x11c0                    3ea  lea   (%rdi,%rax),%r11
```

EGCL compares the loop index with its limit and then tests the
boolean against NIL. It calls the digit helper, which checks its
argument count and validates the radix again. SBCL's short decimal
path subtracts the code for zero, checks the unsigned result against
nine and accumulates the value in a register. Its general paths
handle other inputs.

A and B start fresh processes in opposite orders. Each row rotates
the request order on CPU 4. The field reader uses 18 warmups and
two promoted application functions. The other applications keep
their usual warmup counts. Intervals resample paired rounds 10,000
times within one launch. Counter passes run separately from elapsed
measurements. The clock sampler can miss short requests.

| Trial | Individual times | Hardware counters | Paired estimates and gaps |
| --- | --- | --- | --- |
| Direct comparisons against [main at 8b44dd51](https://github.com/atgreen/evergreen/commit/8b44dd510c87911dac070a33b152a2acf5107b41) | [Times](numeric-comparison-times.csv) | [Counters](numeric-comparison-counters.csv) | [Summary](numeric-comparison-summary.csv) |
| T2 eligibility against direct comparisons | [Times](numeric-promotion-times.csv) | [Counters](numeric-promotion-counters.csv) | [Summary](numeric-promotion-summary.csv) |

## Character I/O with explicit streams

![Warmed character I/O and application times](character-io-speed.svg)

**Filtering text took about 11% less time in both launches.**
The [filter](filter-words.lisp) skips whitespace, reads the next
character, writes it into a second stream and checks the result.
It ran 32,768 times per request. Medians fell from 16.91 to 15.02 ms
and 16.88 to 15.01 ms. SBCL took 7.46 and 7.50 ms. This closed
20% of the gap. The call count stayed the same. Instructions fell
9.0% and cycles fell 11.6% and 10.8%.

**CL-JSON took 1.95× SBCL in A and 2.30× in B.** The faster ratio
occurred in the launch where the change made the median worse.
In A the time rose from 2.64 to 2.79 s, widening the gap by 13.2%.
In B it fell from 3.18 to 3.07 s, closing 6.1% of the gap. Both
paired intervals include zero. Cycles fell 1.0% and 1.7% in separate
passes. The 2× milestone remains open.

**CL-PPCRE** regressed from 814.7 to 819.3 ms. Its paired slowdown
was 0.46%, with a wide interval from 0.35% to 49.2% on this shared
machine. Cycles rose 0.15%. **Babel** moved by 0.1 ms. Both retained
the same promoted application functions or matching converter bodies.

### What changed in the reader

The [compiler change](https://github.com/atgreen/evergreen/pull/1562)
fills in known defaults at direct calls of `READ-CHAR`, `PEEK-CHAR`
and `WRITE-CHAR` with explicit streams. In the ordinary one-argument
read, the old code checks all four optional parameters. The new
reader has three required parameters and reaches its first stream
check after seven instructions. The public entry still handles
indirect calls and explicit recursive arguments.

```asm
EGCL T2 original                    EGCL T2 fixed entry
00b  cmp     $4,%rcx                00b  cmp     $3,%rcx
00f  ja      wrong_count            00f  jne     wrong_count
015  mov     %rcx,(%rsp)            015  mov     %rsi,-0x10(%rbp)
019  xor     %eax,%eax              019  mov     %rdx,-0x18(%rbp)
01b  cmp     $0,%rcx                01d  lea     -5(%rdi),%r11d
01f  cmovbe  %rax,%rdi              021  test    $0xf,%r11b
023  cmp     $1,%rcx                025  jne     slow
027  cmovbe  %rax,%rsi
     ... more default handling ...
0b7  lea     -5(%rdi),%r11d
```

SBCL's inner string input function has already received the stream.
It reads the position, source and end, then advances the position
and loads the character. Its outer stream dispatch is separate.

```asm
SBCL CHARACTER-IN
014  mov  0x7d(%r10),%r9
018  mov  0x8d(%r10),%r11
01f  mov  0x85(%r10),%r14
026  cmp  %r14,%r9
029  jge  refill
02b  lea  2(%r9),%r14
02f  mov  %r14,0x7d(%r10)
033  mov  1(%r11,%r9,2),%edi
```

Offsets are hexadecimal. Separate branch samples in A estimate
2.26 billion instructions across the three EGCL helpers before
and 1.81 billion after. Across all generated Lisp, `CMOVBE`
fell from about 54 million to 1.4 million. The entire request
saved only 160 million instructions. Calls from the variable
reader into the symbol helper rose from an estimated 5.4 to
7.5 million. The same main binary reached 7.2 million in an
earlier launch, so process variation complicates attribution.

### Comparing warmed JSON stacks

![Matched CPU flamegraphs with fixed-arity stream calls](stream-call-flames.svg)

These profiles use one horizontal scale for main-thread user CPU
time. The [breakdown](stream-call-paths.csv) separates garbage
collection from callers. Encoding and decoding each account for
about 0.81 s of excess CPU time. Encoding association lists accounts
for 0.62 s of the encoding gap. Number parsing alone took 265 ms
against 31 ms for SBCL. Nested rows overlap their parents.

After 14 warmups, one counter pass and two profiled requests,
2,787 of 2,788 EGCL samples and 1,066 of 1,068 SBCL samples included
the request root. Median stack depths were 56 and 32. There were
12 and 22 unresolved leaves respectively. EGCL used native frame
pointers for this diagnostic. All 44 JSON functions and the full
installed T2 set stayed stable. The graph includes collection under
its callers. The scale measures CPU time in these particular
processes, which ran at variable clock rates.

### Timing conditions and raw results

[Times](character-io-times.csv), [hardware counts](character-io-counters.csv)
and [summary](character-io-summary.csv) compare main at `6c8b8dc4`,
the stream change at `53d4a96d` (merged as `8b44dd51`) and SBCL
2.6.11. Timings used default automatic promotion on CPU 4, with
12 warmups for JSON, 116 for CL-PPCRE and 18 for Babel and the
filter. We used fresh processes, reversed their launch order in B,
ran three settling rounds and rotated timing order. Installed code
stayed stable through two separate counter passes per build. The
95% intervals use 10,000 resamples of paired rounds. To run the
filter, define `(defpackage :bench-app (:use :cl))`, load the file
and call `(bench-app::run)` once per request.

An earlier trial used equivalent code with a different way to build
the call form. It measured 2.06× and 2.00× SBCL in JSON. Its
[raw times](stream-trial-times.csv), [counts](stream-trial-counters.csv)
and [summary](stream-trial-summary.csv) are separate.

A [clock check](cpu14-stream-times.csv) on low-power CPU 14 gave a
ratio of 1.33×. The median sampled clocks were 2.44 GHz for main,
2.42 GHz for the trial and 1.49 GHz for SBCL. This core gave the
implementations very different clock rates. Its [counts](cpu14-stream-counters.csv)
and [summary](cpu14-stream-summary.csv) stay separate from CPU 4.

## Separating string copying from runtime changes

![String extraction compared with main and SBCL](string-slice-speed.svg)

**The string experiment saved 13.5% on a separate label formatter.
Both CL-JSON medians got worse.** Neither this change nor the runtime
experiment below reproduced the [combined result](#combining-compiler-and-runtime-changes)
of less than twice SBCL's elapsed time in two launches. Both remain private.

The [label workload](city-labels.lisp) takes two substrings from each
of 65,536 records and formats a label in a reusable string stream.
It checks the text and mutates each result. The median dropped from
11.41 to 9.85 ms, closing 27% of the gap to SBCL at 5.72 ms. The
paired saving was 13.5% (95% interval 12.9% to 15.4%). Cycles fell
14.2% and calls fell from 3.67 to 3.01 million.

On the [key and string paths](#shorter-control-dispatch-and-string-copying),
EGCL calls Lisp helpers to check the range, determine the vector kind
and allocate the destination before copying. SBCL dispatches on the
representation and calls a copy helper. The trial allocates a short
flat string and initializes it directly from the source in one
runtime operation. It uses the general path for unsupported inputs
and allocation misses. Adding this operation changes the interface
between compiled code and the runtime.

* **CL-JSON A** took 2.99 s against 2.89 s for main and 1.32 s for
  SBCL. Even with 6.7 million fewer calls and 700 million fewer
  instructions per request, cycles fell only 0.34%.
* **CL-JSON B** took 2.88 s against 2.49 s and 1.32 s. Main ran at a
  higher sampled clock in five of six pairs. Cycles in separate
  passes fell 5.3%. The elapsed gap widened by 6.5% in A and 33.4%
  in B. Both paired timing intervals include zero.
* **CL-PPCRE** went from 749 to 802 ms. The median paired change
  favored the trial by 2.8%, with an interval spanning both directions.
  Cycles fell 2.4%. **Babel** changed by less than 0.3 ms.

See the [times](string-slice-times.csv), [hardware counts](string-slice-counters.csv)
and [summary](string-slice-summary.csv). To run the label workload,
define `(defpackage :bench-app (:use :cl))`, load the file and call
`(bench-app::run)` once per request.

## Runtime dispatch and character conversion

![Runtime and T2 experiment compared with main and SBCL](runtime-t2-speed.svg)

This separate trial combines guarded ASCII case conversion and
symbol name reads in T2 with shorter control and symbol dispatch.
The original x86-64 symbol handler saves six registers and reserves
168 bytes before choosing an operation. The trial tests the operation
first and jumps to a small reader that saves three registers.
Branch samples estimate 1.03 billion instructions in the old symbol
handler versus 88 million in the new dispatcher **plus** 538 million
in the selected handlers. Counting only the dispatcher would greatly
overstate the saving.

**CL-JSON took 2.31× and 2.03× SBCL.** Cycles fell 4.1% and 3.0%,
and instructions fell 5.8% and 4.6%. The gap between the medians
widened by 5.3% in A and narrowed by 16.5% in B. Paired estimates
favored the trial by 4.1% and 4.8%, with both intervals spanning zero.
CL-PPCRE and Babel medians each moved by less than half a millisecond.
See the [times](runtime-t2-times.csv), [hardware counts](runtime-t2-counters.csv)
and [summary](runtime-t2-summary.csv).

Both experiments used `6c8b8dc4` as main and SBCL 2.6.11 on shared
x86-64 Linux. Each launch started fresh processes, reversing the
startup order in B. We warmed with 12 JSON, 116 CL-PPCRE, 18 Babel
or 18 label requests and ran three settling rounds. Both EGCL builds
reached the same application T2 coverage. Installed code stayed
stable through rotating timed rounds on CPU 4 and two separate
counter requests per build. Intervals resample paired rounds
10,000 times. The ratio uses the two elapsed medians. The paired
estimate uses the median of the individual percentage changes.
Clock variation can make those measures disagree.

## Direct list searches

![Warmed application and list lookup timings](direct-search-speed.svg)

**The list workload took 13 ms instead of 66 ms, about 5× faster.**
SBCL took 11 ms. Calls fell from 18.1 million to 1.05 million per
request, and instructions fell 79.8%. The two launches closed 96.2%
and 95.6% of the elapsed gap. This is a separate
[lookup workload](list-lookups.lisp), with 4,096 passes over 32 keys.
It checks the actual tail and matching pairs.

**CL-JSON was still 2.03× and 2.11× SBCL.** Its medians fell from
3.028 to 2.925 s in A and 3.093 to 2.764 s in B. Paired elapsed
estimates were 1.1% slower and 0.7% faster. Both intervals include
zero. Instructions fell 2.3% and 1.9% but cycles rose 0.1% and 0.2%.
Reaching 2× in each launch would have required another 43 and 144 ms.

A call to `RASSOC` in `WRITE-JSON-CHARS` has only the two required
arguments. The [earlier branch samples](work-pairs.csv) showed SBCL
calling its equality scan directly. EGCL went through a function
designator adapter and the keyword handler about three million times
each. The [compiler change](https://github.com/atgreen/evergreen/pull/1559)
lets the two-argument forms of `MEMBER`, `ASSOC` and `RASSOC` call
fixed-arity scans. Numbers with multiple representations still get
`EQL` comparisons. Keyword calls keep the general handler.

Standard CL-PPCRE fell from 847 to 818 ms, with 4.1% fewer cycles
and 6.4% fewer calls. The paired timing interval includes zero.
Babel changed by less than 0.3 ms and retired essentially the same
number of instructions. A previous CL-PPCRE launch ended during
counter collection. Its [27 timings](direct-search-interrupted.csv)
are separate because we could not confirm stable installed code.

The installed T2 body of `VERIFY-ZONES` was 1,373 bytes in both
EGCL builds. Its callees changed. For example, the original general
`ASSOC` body was 2,523 bytes in T1. The direct scan reached T2 and
occupied 766 bytes. Code size includes cold paths. In this workload
SBCL calls its general `%RASSOC` scan. For each nonempty pair, it
checks the tag and reads the value. EGCL checks that the entry is a
cons and repeats the tag test before reading its CDR.

```asm
EGCL T2 %RASSOC-EQ                      SBCL %RASSOC
160  and  $0xf,%r11d                    AEC  lea  -7(%rbx),%ecx
164  cmp  $1,%r11d                      AEF  test $0xf,%cl
168  jne  skip                          AF2  jne  slow
16e  mov  %r8,%rbx                      AF4  mov  1(%rbx),%rsi
171  lea  -1(%rdi),%r11d                AF8  cmp  %rsi,%r8
175  test $0xf,%r11b
179  jne  slow
17f  mov  7(%rdi),%rdx
```

The offsets are hexadecimal. The right column uses the low digits
of the addresses printed by SBCL. This excerpt shows a redundant
check. It does not measure the time recoverable by removing it.

[Times](direct-search-times.csv), [hardware counts](direct-search-counters.csv)
and [summary](direct-search-summary.csv) compare `d8a156e9`, `f0daee6b` (merged as `6c8b8dc4`)
and SBCL 2.6.11 on shared x86-64 Linux. We warmed with
12 JSON, 116 CL-PPCRE, 18 Babel or 18 list requests. Every launch used
fresh processes. B reverses the launch order. Both EGCL builds had
matching application code coverage in T2, with the new library scans
also reaching T2. Code stayed installed through three settling requests,
the timed rounds on CPU 4 and two separate counter passes. Intervals
use 10,000 resamples of paired rounds within each launch. Timings
include clock variation.

To run the lookup check, define the `BENCH-APP` package with
`(defpackage :bench-app (:use :cl))`, load `bench/apps/list-lookups.lisp`
and call `(bench-app::run)` once per request. The setup is untimed.

## Combining compiler and runtime changes

![Times for combinations of compiler and runtime experiments](combined-search-speed.svg)

**The full experimental build took 1.96× and 1.97× as long as SBCL
in runs C and D.** These are private results.
In C the main branch was already close to 2×, at 2.83 s against 1.40 s.
In D it took 3.14 s against 1.42 s. The complete trial took 2.75 and
2.80 s. That closed 5.7% and 19.9% of the respective gaps.

* **Combined** brings together earlier experiments in
  [control dispatch and string copying](#shorter-control-dispatch-and-string-copying)
  and [character conversion and symbol names](#cl-json-lookup-and-character-trials).
  It keeps the original symbol layout. Over four CL-JSON launches it
  retired 5.9–7.8% fewer instructions. Cycles fell 2.6–7.4% on average
  per launch. All four paired elapsed intervals include zero.
* **Combined + searches** additionally sends two-argument list searches
  straight to a fixed-arity scan. It saved 10.7% and 7.5% of instructions
  against main, and 9.2% and 8.2% of cycles. Paired elapsed savings
  were 6.5% (95% interval −5.0% to +22.5%) and 7.6% (+6.0% to +10.6%).
  Comparing only the search addition, cycle savings varied from 4.4%
  to 0.9%. The isolated implementation uses the existing reverse
  lookup kernel in place of this experiment's separate scan.
* **Independent checks** gave mixed results. Combined moved CL-PPCRE's
  median from 715 to 773 ms. Individual clocks varied from about 2.3
  to 4.8 GHz. The median paired saving was 0.65%, with a wide interval
  covering either direction. Cycles rose 0.95%. Babel stayed near
  160 ms with 0.72% more cycles. A [separate list lookup](list-lookups.lisp)
  improved from 32 to 7 ms in both launches when searches were added.
  SBCL took 5.4 ms. The workload checks the identity of the first
  matching pair and list tail across 131,072 lookups of each kind.

[Times](combined-search-times.csv), [hardware counts](combined-search-counters.csv)
and [summary](combined-search-summary.csv) use the code in `79900d61` as
main. Each launch used fresh processes on shared x86-64 Linux, SBCL
2.6.11 and automatic T2. The JSON launches warmed for 12 requests,
CL-PPCRE for 116, Babel and list searches for 18. Three settling
requests preceded timed rounds in rotating order on CPU 4. The second
launch of each pair reverses process order. Each EGCL process installed
the same application functions or matching converter bodies. Library
promotion differed. Installed sets stayed stable through two separate
counter requests. Intervals use 10,000 resamples of paired rounds.

## Warmed applications after the saved-call fix

![EGCL before and after the saved-call fix compared with SBCL](spread-check-speed.svg)

**CL-JSON took 3.060 s versus 1.431 s for SBCL.** Reaching twice
SBCL's median would take another 198 ms off this run, or 6.5%.
[The fix](https://github.com/atgreen/evergreen/pull/1557) lets the
compiler handle a computed producer of multiple values without jumping
to a missing label. All three timing intervals include zero.

Clock speed matters here. Across the 12 CL-JSON rounds the unchanged
baseline ranged from 1.57 to 3.24 s. Its fastest request averaged
4.75 GHz and its slowest about 2.3 GHz. The two separate counter passes
showed a persistent difference in work. EGCL retired about 24.7 billion
instructions and made 298–299 million calls per request. SBCL retired
8.8 billion instructions and made about 146 million calls.

[Individual timings](spread-check-times.csv) include mean CPU 4 clock
samples taken every 50 ms when available. Times are unadjusted.
[Hardware counts](spread-check-counters.csv) and the
[summary](spread-check-summary.csv) compare `626b76f2`, the fix in
`1e953ebd` (merged as `79900d61`) and SBCL 2.6.11 on shared x86-64
Linux. Each workload used fresh processes, with 12 warmups for JSON,
116 for CL-PPCRE and 18 for Babel, followed by three settling requests.
Both EGCL builds had the same 44 JSON functions, 53 regex functions
or eight Babel converters in T2. Installed code stayed stable through
timing and both counter passes. The 95% intervals use 10,000 resamples
of paired rounds within each workload's single launch.

## CL-JSON lookup and character trials

![CL-JSON lookup and character experiments compared with matched SBCL](lookup-trials-speed.svg)

**None of these trials established a repeatable speedup.** The
[production comparison](#reusing-the-package-symbol-snapshot) was
2.10× SBCL. In the seven comparisons here, unchanged EGCL ranged
from 1.95× to 2.17× SBCL on the shared host. A single launch below
2× is insufficient to establish that milestone.

* **Case and names** inlined ASCII case conversion and loaded symbol
  names from validated heap symbols. SBCL can read the name directly.
  EGCL needs a fallback for pinned symbols, NIL and other inputs.
  Cycles fell 1.0–2.8%, but the elapsed changes disagreed across
  launches. Both estimates include considerable uncertainty.
* **Folded address** used five additional address bits to choose
  among the same 32 dynamic variable cache entries. A shift and XOR
  replaced some collisions with others. In B, the symbol path added
  an estimated 540 million instructions and total cycles rose 4–5%.
* **More slots** increased capacity to 512 in an isolated build.
  Branch samples suggested 2.7 million fewer calls into the symbol
  helper. Overall instructions fell just 0.7% and cycles rose 0.5–1.2%.
  The production layout remains unchanged.
* **Function lookup** used the current function binding for ordinary
  symbols while preserving compiler session overrides. Cycles rose
  on three of four passes and the paired elapsed estimates were
  11.0% and 4.3% slower. Both intervals include zero.

### Why the fastest function lookup was rejected

In `STREAM-ARRAY-MEMBER-ENCODER`, SBCL loads a reference, reads the
current function at offset 9, then tests for an unbound function.
EGCL asks the compiler to look up `#'encode-json`. The matched profile
attributed about 81 ms across the round trip to `TARGET-FDEFINITION`,
including 56 ms under this caller.

A first attempt bypassed the compiler and reached 1.97× and 2.12×
SBCL. It returned the runtime definition while expanding a macro
inside a different compilation session. **Those results are excluded
from the chart because the implementation was incorrect.** The fourth
trial above passed that test and preserved captured functions across
redefinition and collection.

[Individual timings](lookup-trials-times.csv), [counters](lookup-trials-counters.csv)
and [summary](lookup-trials-summary.csv) use the standard CL-JSON
round trip. The first two trials compare with `4dc0d681`.
The other trials compare with the package change in `5ca8b16b`.
All used SBCL 2.6.11 and x86-64 Linux. Each comparison warmed for
12 requests, settled for three and rotated through all three builds
on CPU 4 for six rounds. Both EGCL processes had the same 44 JSON T2
functions and stable installed code through two separate counter
passes. Intervals resample paired rounds within a launch 10,000
times. They do not account for variation between processes.

## Reusing the package symbol snapshot

![Warmed package search and three application controls](package-search-speed.svg)

**Searching a package with CL-PPCRE ran 3.4× faster** after
removing a second duplicate check and sort. Across two launches,
medians fell from 883 and 888 ms to 259 and 257 ms. SBCL took 9.9
and 12.4 ms. This closed 71–72% of the elapsed gap. The remaining
20.8–26.2× gap includes one sort and a lookup for each symbol's
status. SBCL's `PACKAGE-ITER-STEP` advances an index through the
package table.

The [search workload](package-search-run.lisp) uses CL-PPCRE's
`REGEX-APROPOS-LIST` on a separate package containing 2,048 symbols.
Each request checks 512 matches on each of 48 searches. Use the
regular CL-PPCRE setup with this file in place of its run file.

In a warmed EGCL profile, about 411 of 925 ms followed the calls
from `TARGET-PACKAGE-SYMBOLS` through `DELETE-DUPLICATES` to
`%MEMBER`. The resident library had already filtered, deduplicated
and sorted the symbols. Rechecking every pair of distinct symbols
could take **100.6 million comparisons** in one request. The new
code reuses the library result. The keyword registry and host
compiler keep their own enumeration paths. Four counter passes
showed 76.3–76.4% fewer instructions and 70.5–71.3% fewer cycles.

**The regular benchmarks showed no clear time savings.** CL-JSON
took 2.987 s versus 1.422 s for SBCL, 142 ms above twice SBCL.
Its median fell 21 ms but the median of the paired changes was
6.0% slower. The interval spans both directions. Cycles rose 2.37%
in one pass and fell 1.09% in the other. The ordinary CL-PPCRE and
Babel workloads each changed by less than 0.4% in paired time.

[Times](package-search-times.csv), [counters](package-search-counters.csv)
and [summary](package-search-summary.csv) compare `4dc0d681`, the
change in `5ca8b16b` and SBCL 2.6.11 on shared x86-64 Linux. The two
search launches reversed process order. All three implementations
rotated on CPU 4 after warmup and three settling requests. Each EGCL
pair had matching application T2 functions and stable installed code
through timing and counter collection. The 95% intervals resample
paired rounds 10,000 times within each launch. They do not measure
variation across fresh processes.

## Using proven byte ranges in T2

![Warmed UTF-8 and UTF-16, CL-JSON and CL-PPCRE times](octet-range-speed.svg)

**Babel took about 1.5 ms less per request** in two fresh launches.
Its median went from 161.2 to 159.7 ms and from 161.4 to 159.9 ms.
SBCL took 64.9 and 63.1 ms, leaving EGCL at 2.46× and 2.54×.
This closed 1.59% and 1.53% of the original gap. Paired time savings
were 0.71% and 0.99%. Clock variation makes the size of the gain
uncertain, especially in A. Across four counter runs, instructions
fell 2.05–2.06%, branches fell 2.35% and cycles fell 0.52–4.01%.

### The UTF-16LE encoder

The selector knew the result of masking an integer with 255 was an
integer from 0 to 255. The byte store still checked it. Here is the
executed code from launch B. EGCL represents the mask as 510 because
it shifts integers left by one bit. The compiler now omits the six
lines between the jump and the array load on the left.

```asm
EGCL before                          EGCL with the proof
335  andq    $0x1fe,%r8              335  andq    $0x1fe,%r8
33c  jmp     0x391                   33c  jmp     0x391
391  movq    %r8,%rax
394  testb   $1,%al
396  jne     0xcf9
39c  movabsq $0x1fe,%r11
3a6  cmpq    %rax,%r11
3a9  jb      0xcf9
3af  movq    %r10,%rax               391  movq    %r10,%rax
3b2  movq    %r9,%r11                394  movq    %r9,%r11
3b5  testb   $1,%r11b                397  testb   $1,%r11b
3b9  jne     0xcf9                   39b  jne     0xcbd
3bf  cmpq    1(%rax),%r11            3a1  cmpq    1(%rax),%r11
```

In the same operation SBCL zero-extends the low byte with
`movzbl %dil,%ecx`, checks the index against the array length and
stores with `movb %cl,1(%r8,%rax)`. EGCL still checks the index tag
and bounds. The value check remains when the range is unknown or
could include 256. A separate trial that also changed the index check
promoted only six of eight converters after 34 warmups. We retained
that failed trial separately and dropped the index change.

### Independent checks

**CL-JSON** took 3.006 and 3.017 s, or 2.22× and 2.12× SBCL. That
leaves 292 and 172 ms to reach 2×. The change closed −0.05% and
10.97% of the measured gaps, but both paired intervals include zero.
The sampled CL-JSON paths showed no hits on the specialized byte
store. The variation in calls and instruction counts across processes
limits what we can infer from the faster launch.

**CL-PPCRE** retired within 0.001% of the baseline instruction count.
One counter pass used 0.43% more cycles. Paired elapsed estimates were
0.51% and 0.12% faster and both intervals include zero.

[Single-request timings](octet-range-times.csv), [counter runs](octet-range-counters.csv)
and [summary](octet-range-summary.csv) compare `01e58f5a` with
[`585199c4`](https://github.com/atgreen/evergreen/pull/1553) and SBCL.
We used the [three-way rotation](#why-the-timings-vary) with reversed
launch order in B on the same shared machine. The counts of 44, 53 and
eight automatically promoted application functions were stable for
CL-JSON, CL-PPCRE and Babel respectively. The two Babel encoders shrank
by 60 and 30 bytes. The other six converters retained their sizes.

## Direct type branches compared with SBCL

![Matched CL-JSON, CL-PPCRE and Babel elapsed times](branch-match-speed.svg)

**CL-JSON took 3.013 s versus SBCL's 1.425 s in the longest run.** At
2.11×, EGCL would need to save another 163 ms per request to reach 2×.
The two shorter comparisons came in at 2.24× and 1.87×. We have yet to
reproduce the sub-2× result consistently. The change closed 4.1%, 24.4%
and 8.1% of the baseline gap in A, B and C. All three paired time
intervals include zero.

This compares the final compiler from [#1551](https://github.com/atgreen/evergreen/pull/1551)
(`c3bf9d1c`, merged as `01e58f5a`) with the default at `cf95a3fa`.
We rebuilt both with the same runtime. Across six separate CL-JSON
counter passes, the final build retired 2.24–5.04% fewer instructions
and used 3.20–6.68% fewer cycles. It still retired about 25 billion
instructions per request versus SBCL's 8.8 billion in C.

Branch samples show the targeted T1 store, reload and NIL comparison
falling from 109 to 44 million sequences in A and 104 to 47 million
in B. The estimated number of symbol cell calls also fell, by 5.5
million in A and 0.5 million in B. That path varies across processes,
so the full difference cannot be attributed to direct branches.

**CL-PPCRE** used 3.27–4.90% fewer cycles and 1.75–2.16% fewer
instructions. Paired time savings were 3.86% and 4.99%, with a wide
interval in both runs. Near calls rose 0.26% in A. **Babel** used
essentially the same number of instructions. Cycles ranged from
0.53% more to 1.01% fewer. While EGCL stayed near 161 ms, SBCL
moved from 47.7 to 61.8 ms across processes.

### Why the timings vary

In C, a separate process on CPU 2 sampled CPU 4's reported clock every
50 ms. Mean readings per optimized CL-JSON request ranged from 2.29
to 2.72 GHz. Higher readings coincided with shorter requests (Pearson
correlation −0.97 across 12 requests). These readings are approximate.
The chart includes every timed request at its original elapsed time.

[Raw timings](branch-match-times.csv), [summary and gap closed](branch-match-summary.csv)
and [hardware counters](branch-match-counters.csv) use fresh processes
on shared x86-64 Linux. The three engines rotated on CPU 4 after equal
warmups (12 CL-JSON, 116 CL-PPCRE, 18 Babel) and three settling requests.
The two EGCL builds reached matching automatic T2 coverage with 44 JSON
functions, 53 CL-PPCRE functions and eight Babel converters. Application
and library tier sets remained stable in each process through the separate
counter runs. Paired savings are the median of 100 × (1 − direct / baseline)
within rounds. Intervals use 10,000 paired bootstrap resamples with
seed 5066. Ratios and fractions of the original gap closed use separate
medians. These calculations can differ in sign.

### Where the time remains

![Matched CL-JSON flamegraphs with path differences](branch-match-flames.svg)

[CPU time by path](branch-match-paths.csv) groups related operations even
when the two implementations have different call stacks. Each parent
includes its children. After 14 warmups, we sampled two requests per
engine at 997 Hz, with frame pointers in EGCL and 44 stable JSON T2
functions. The graphs show main-thread user CPU time. Clock rates and
profiling builds differ from the elapsed comparison.

Encoding association lists took 1,022 ms in EGCL and 234 ms in SBCL.
Making key strings accounted for 365 versus 72 ms of that. Reading
the symbol name through `%STRING` and the runtime took about 50 ms
inside that path. SBCL loaded the name directly. Even eliminating those
50 ms would leave most of the key conversion gap. Parsing numbers on
decode took another 295 versus 30 ms.

## Direct type branches in T1 helpers

![Warmed CL-JSON, CL-PPCRE and Babel times for direct type branches](type-branches-speed.svg)

Warmed T2 application code still calls T1 helpers. In `%CHAR-UPCASE`,
EGCL used a comparison to select a Lisp boolean, stored it on the stack,
reloaded it, compared it to NIL and branched. SBCL branches directly on
the condition in its character case routine. The two runtimes use different
Unicode algorithms. This change targets the redundant boolean in EGCL.

On x86-64, the new T1 code branches straight from the comparison when
both temporary values have a single use. Counting uses over the entire
function missed cases where different values share a stack slot. Counting
each lifetime separately cut the estimated CL-JSON store, reload and NIL
test sequences from 113 to 45 million in launch A and 107 to 49 million in B.
These estimates use sampled branch traces and include other boolean tests.

Against the default at `cf95a3fa`, the slot reuse trial retired 2.56–2.68%
fewer CL-JSON instructions across four counter runs. Both launches suggest
about 5% less elapsed time, but both 95% intervals include a slowdown.
CL-PPCRE took 3.29% and 3.54% less time despite a small increase in calls.
Babel elapsed time changed by less than 0.25% and one run used 2.64% more
cycles. These shared-host measurements cover the trial before factoring
out the shared comparison emitter. Three compiled probes matched byte for
byte after that refactor.

[Individual times](type-branches-times.csv) and [separate counter runs](type-branches-counters.csv)
cover two launches per comparison. Each used automatic T2 promotion,
three settling requests and alternating timed requests pinned to CPU 4.
CL-JSON used 12 warmups and six pairs, CL-PPCRE 116 warmups and nine pairs,
and Babel 18 warmups and nine pairs.

## Shorter control dispatch and string copying

![Paired time savings and separate hardware counts for three experiments](combined-speed.svg)

**Three changes together cut CL-JSON instructions by 5.8–8.1%
and cycles by 3.5–6.6%.** Paired elapsed time improved by 1.3%
in A and 9.7% in B. Both intervals include zero. These are private
experiments. The [last matched SBCL runs](#where-the-cl-json-time-goes)
still put EGCL at **2.30× and 2.27×**, requiring about 12–13% less
elapsed time to reach 2×.

* **Dispatch** selects a control operation before setting up its
  stack frame. The original x86-64 dispatcher pushes six registers
  and reserves 1,000 bytes before choosing an operation. The trial
  reaches the operation in seven instructions ending with
  `jmpq *(%r9,%rax,8)`. The selected handler still has to do its
  work. [SBCL handles common bindings inline](#following-the-control-calls).
* **Slice** creates a string directly from the requested characters.
  For a common string path, SBCL's `VECTOR-SUBSEQ` jumps through
  a table at offset `+0x8d` and calls a helper at `+0xd3a`. EGCL's
  `%SUBSEQ` calls three Lisp helpers for the span, vector kind and
  allocation, then calls the copy helper. The trial reaches one
  allocation and copy operation at `+0xf2`. It also avoids filling
  a fresh string just before copying stream output over it.
  Unsupported inputs and allocation misses use the original path.
* **Combined** adds the [restored thread slots](#thread-slots-for-dynamic-variables)
  to Dispatch and Slice. Branch samples put entries to the string
  fill helper at 6.9–7.1 million in the default build and 3.2–3.5
  million in the trial. Explicit stack accesses in the dispatcher
  and its handlers fell from about 301–305 million to 196–228 million.

The default build entered the variable reader an estimated 3.2
million times in A and 8.1 million times in B. Combined reduced those
counts to 0.19 and 0.13 million. That difference in the starting
point helps explain the larger savings in B. Adding the separate
percentages would double count some of this variation.

**Independent applications.** CL-PPCRE used 4.1–7.2% fewer cycles
with Combined and the elapsed estimates favored it by 4.2% and 7.3%.
Both intervals include zero. Babel time changed by less than 0.5% with
Combined. Cycles ranged from 0.25% lower to 0.46% higher.

**The string change by itself regressed in one CL-PPCRE launch.**
In A, Slice took 7.4% longer and used about 16% more instructions.
In B, it took 3.45% less time and used about 1.6% fewer instructions.
In A the extra work was concentrated in dynamic variable reads.
Branch samples put the symbol path at 228 million instructions in
the default build and 1.60 billion in Slice. That increase alone
exceeds the 1.20 billion extra instructions counted across the
request. This evidence locates the regression. It does not establish
that copying a string caused the additional lookups.

[Times](combined-times.csv) and [counters](combined-counters.csv) compare
each trial to the default runtime from `aa5ca0377` on a shared x86-64
host. Each launch started fresh processes in opposite orders. We
warmed each process for 12 CL-JSON, 116 CL-PPCRE or 18 Babel requests,
then ran three settling requests. Each pair had the same promoted
application functions or matching Babel converter bodies. Library
promotion counts could differ. Installed sets stayed stable.
We alternated order on CPU 4. The intervals resample complete pairs
10,000 times with seed 5066. Counters cover the application thread
during two additional requests per build in opposite orders. The
instruction excerpts and frequency estimates come from separate
branch samples.

## Thread slots for dynamic variables

![Elapsed time, instruction and cycle savings for three thread slot experiments](thread-slots-speed.svg)

**The final trial avoided roughly 98% of calls to the variable
reader in CL-JSON. The elapsed results were inconclusive.** The
[latest matched comparison](#where-the-cl-json-time-goes) remains
2.30× and 2.27× SBCL. The trial would need to save 0.38–0.42 s
per request at those speeds to reach 2×.

The affected reader, `%RESIDENT-VALUE`, is one part of dynamic
variable access. The estimated number of entries fell from 7.02
million to 0.16 million in A and from 5.87 million to 0.10 million
in B. **Total** instructions fell 2.73–2.81% and calls fell
4.51–4.66%. Cycles rose 0.68–1.64% in A and fell 1.67–4.12%
in B. The paired time estimates ranged from 4.51% slower to
0.43% faster. Both intervals include zero.

**CL-PPCRE improved in both Restored launches.** Paired elapsed time
fell 1.99% and 1.89%. Cycles fell 1.71–2.55% and calls fell about
2.71%. The interval for B is wide because individual requests varied
from about 0.45 to 0.88 s. The earlier Proven build had increased
CL-PPCRE instructions by 1.23–2.20%. In Babel, Restored moved
elapsed time by less than 0.4% and instruction counts by less than
0.01% in both launches.

All three builds remain experimental. Changing the symbol layout,
saved images and treatment of live bindings during collection would
require a broader compatibility review. The default still uses the
existing cache.

### Reading a dynamic variable

Follow the [CL-JSON profile](nursery-flames.svg) through object
decoding into `ACCUMULATOR-ADD-KEY`. The function reads two variables
that control how to translate a key. The [matched profile](#where-the-cl-json-time-goes)
showed misses in the default 32-entry cache on both reads. A
different process hit the cache on both reads at the same sites.
The default code computes an index from the address, checks the symbol
identity, then loads the cached value. On a miss, `%RESIDENT-VALUE`
can repeat the same probe before entering the runtime.

The alternative assigns a slot to a symbol on its first dynamic
binding. Each thread can use that slot without searching for the
symbol. An unused slot selects the current global value. Here is the
first read in the **Restored** trial and in SBCL. Offsets are hexadecimal.
These excerpts come from instructions observed in branch histories.

```asm
EGCL T2 trial                            SBCL
03b  movl   0x29(%rdi),%r11d             023  movl   -0xb(%rdx),%esi
03f  movq   0x288(%rax,%r11),%rax        026  movq   (%rsi,%r13),%rsi
047  cmpq   $0xf,%rax                    02a  cmpq   $-1,%rsi
04b  cmoveq 0x19(%rdi),%rax              02e  cmoveq 1(%rdx),%rsi
050  cmpq   $0xd,%rax                    033  cmpb   $9,%sil
054  jne    0x72                         037  je     0x170
```

Both load a byte offset, load the thread value, conditionally select
the global and check for an unbound variable. The branches point in
opposite directions. EGCL jumps over its fallback on success. SBCL
branches away on failure. EGCL also runs four instructions before this
excerpt to load the current execution chain and check whether the
image has adopted a keyword. SBCL already has its thread in R13.

**Checked** adds seven instructions to validate the symbol on each
access and discards the cached slot on scope exit. **Proven** uses
the symbol pool at load time and follows the variable back to its
symbol load in T2. Where that proves a movable symbol, it skips all
seven checks. **Restored** also saves the displaced value on binding
and restores it on exit. Its slots are roots during collection.
An unassigned symbol can still read the global, and exhausting the
table falls back to the existing runtime.

### How to read these trials

Each row compares a private build against the default at `469e81b3`
in fresh processes on the same shared x86-64 machine. A starts the
default first and B reverses the order. Checked was a CL-JSON screen.
Proven had one control run per independent workload. Restored repeated
all three in both orders. These are separate comparisons with their
own baselines. For example, estimated default reader entries varied
from 4.59 to 10.29 million between the two Proven runs.

[Individual timings](thread-slots-times.csv) start after warmup,
with alternating request order on CPU 4. Each request checks its
result. T2 coverage stayed stable across timed and profiled requests.
The same 44 CL-JSON functions, 53 CL-PPCRE functions and eight Babel
converter bodies reached T2 in their respective comparisons. Babel
matches by converter group and code size because local numbers vary.
Library promotions can differ, including the reader itself. The
intervals resample time pairs within each launch 10,000 times.

[Hardware counters](thread-slots-counters.csv) cover the application
thread in two additional requests per build, in opposite orders.
Reader entry estimates use sampled branch histories from two more
requests scaled by retired taken branches. The estimates measure
how often the reader runs. Babel had no sampled direct reads on the
converter path. The restored build passed seven runtime control tests,
five differential library cases and stress tests for nested bindings,
unwinds, forced collection and exhausting the 256-slot table.

## Two shorter instruction sequences

**Both compiler trials removed work. Neither established a reliable
CL-JSON speedup.** Both remain experimental. The latest
[matched comparison](#where-the-cl-json-time-goes) still puts CL-JSON
at **2.30× and 2.27× SBCL**. Reaching 2× in those runs would require
saving another 0.38–0.42 seconds per request. The elapsed times below
come from different processes and cannot update those ratios.

### Passing defaults to the character reader

![Paired time and instruction savings with NIL supplied at entry](optional-nil-speed.svg)

In the [CL-JSON profiles](nursery-flames.svg), follow string decoding
through `READ-JSON-STRING-CHAR`. The caller matters. EGCL passes just
the stream to the public reader. SBCL checks the stream in the caller
and passes the stream, error flag and EOF value to its inner reader.
Here are excerpts from the executed x86-64 paths. Offsets are hexadecimal
and relative to each function.

```asm
EGCL T2 caller                          SBCL caller
080  movl $1,%ecx                       662  movq -0x58(%rbp),%rdi
                                        666  leaq -0x78(%r12),%rsi
                                        66b  movq %r12,%rdx
                                        66e  movl $6,%ecx    # tagged count 3
08f  callq *5(%rax)                     67a  callq *-3(%rax)

EGCL T2 %READ-CHAR                      SBCL CHARACTER-IN
019  xorl %eax,%eax                     014  movq 0x7d(%r10),%r9
02b  cmpq $2,%rcx                       018  movq 0x8d(%r10),%r11
02f  cmovbeq %rax,%rdx                  01f  movq 0x85(%r10),%r14
042  movq %rdx,-0x18(%rbp)              026  cmpq %r14,%r9
080  movl $4,%edx                       029  jge +0x41
085  cmpq %r9,%rdx                      02b  leaq 2(%r9),%r14
088  jge +0x93                          02f  movq %r14,0x7d(%r10)
093  movq 0x20(%r15),%rax               033  movl 1(%r11,%r9,2),%edi
097  movq %rax,-0x18(%rbp)
```

EGCL first supplied zero for a missing EOF value. It tested the tagged
count again and overwrote that slot with NIL. The trial loaded NIL at
+19 and used the existing conditional moves to supply it directly.
For calls with one argument this cut **38 instructions to 25** before
the first stream test. A non-NIL default or a supplied-p flag still
needed the count. Rest and keyword handling stayed unchanged.

We repeated the [earlier experiment](#optional-arguments-at-84751b79)
after [register argument passing](#passing-optional-arguments-in-registers).
CL-JSON ran 1.1–1.7% fewer instructions. Paired elapsed time rose 5.82%
in A and fell 1.68% in B. CL-PPCRE A used 2.37% more cycles and ran
2.62% slower. Its sampled symbol lookup path grew from about 181 to
327 million instructions, making it hard to isolate the entry change.
CL-PPCRE B used 0.86% fewer cycles. Babel's instruction count changed
by less than 0.01%. See the [times](optional-nil-times.csv) and
[counters](optional-nil-counters.csv).

### Keeping captured variables in the caller

![Paired time and instruction savings for local function integration](local-capture-speed.svg)

The [number reader comparison](#why-the-caller-matters) showed two
runtime calls to update captured variables. SBCL passes the parent
frame to a local function. The second trial integrated a nonescaping
zero-argument local function into its caller. Both launch orders
eliminated those two calls. These are the resulting updates.

```asm
EGCL T2 READ-JSON-NUMBER-TOKEN          SBCL local NEXT-CHAR
841  movq %rdx,-0x20(%rbp)              5df  movq %r9,-0x20(%r11)
86b  movq %rax,%rdi                     61c  movq %rdi,-0x28(%r11)
```

EGCL still called the runtime to link the new cons at +7d3. SBCL
marked a card and wrote the link directly. The EGCL parent reserved
400 bytes instead of 448 and the separate 240-byte frame disappeared.
The application promoted 43 functions instead of 44 because the local
function no longer ran separately.

CL-JSON used 3.95% and 1.57% fewer cycles. Both elapsed intervals
include a slowdown. CL-PPCRE used about 1% fewer cycles and Babel
executed essentially the same number of instructions. The prototype
needed to translate function references between the local function
and its parent. Its narrow coverage and uncertain elapsed benefit did
not justify adding that complexity. See the [times](local-capture-times.csv)
and [counters](local-capture-counters.csv).

Both trials used `aa5ca0377` as the baseline on shared x86-64 Linux.
They ran independently. Each used two fresh process pairs, reversing
startup order in B. We alternated validated requests on CPU 4 after
automatic T2 warmup and checked that installed tiers stayed stable.
The charts show median paired elapsed savings and 95% intervals from
10,000 paired bootstrap draws per launch with seed 5066. Counter
changes average two separate main-thread comparisons in opposite
order. The effective clock changed even on the same CPU.

## Updating young cons cells

**CL-PPCRE saved 2.5–3.0% in paired elapsed time.** In four separate
counter passes it executed 3.97% fewer instructions and 6.17% fewer
calls. CL-JSON showed no repeatable speedup. Babel’s instruction count
changed by less than 0.01%.

![Paired elapsed changes and uncertainty for two launches](nursery-speed.svg)

The two builds ran the same checked inputs with automatic T2. Each
launch interleaved six warmed requests per build for CL-JSON and nine
for each other workload. B reversed process startup order. CL-JSON,
CL-PPCRE and Babel had 44, 53 and 8 promoted application bodies
respectively. Installed tiers stayed stable during measurement.
[Times](nursery-times.csv) give the individual rounds. The chart
shows the median percentage saved across pairs and a 95% interval
from 10,000 paired bootstrap draws per launch, seed 5066.

The baseline was the runtime used for the [matched SBCL comparison](#where-the-cl-json-time-goes).
The most recent matched CL-JSON ratios there are 2.30× and 2.27×.
The time columns here cannot be compared with an SBCL time from
a different run. Even on CPU 4 the effective clock varied sharply
between requests. CL-PPCRE A in particular has a very wide interval.

| Workload | Change in cycles A / B | Change in instructions A / B | Change in calls A / B |
| --- | ---: | ---: | ---: |
| CL-JSON | −0.67% / +0.75% | −2.28% / −1.18% | −4.05% / −2.18% |
| CL-PPCRE | −2.79% / −2.45% | −3.97% / −3.97% | −6.17% / −6.17% |
| Babel | +0.07% / +0.04% | <0.01% / <0.01% | <0.01% / <0.01% |

Each number averages two [counter comparisons](nursery-counters.csv)
in opposite order on the main thread, separate from plain timings.
Negative means less work. In CL-JSON B, paired elapsed time regressed
by 0.75%. Differences in symbol lookup frequency also affected the
instruction totals. In Babel the paired estimates were 0.32% and
0.98% slower. The measured cycle differences were below 0.1% and
the sampled paths did not use these stores.

### Why the caller matters

CL-PPCRE closures update captured variables roughly five million
times per request. EGCL holds a shared mutable variable in a cons.
The old store checked two spaces for older objects before looking
in the nursery. [ConsSpace::store](../../runtime/src/heap.rs) now
checks the allocated part of the nursery first. A young destination
needs only the write. An old destination still records the previous
value during marking and marks the card when required. Sampled
branch histories put the combined store helpers at 641–644 million
instructions before and 312–339 million after. Hardware counted
roughly 310 million fewer instructions across the request.

CL-JSON exposes a larger compiler question. The local function
`NEXT-CHAR` in `READ-JSON-NUMBER-TOKEN` appends a cons, advances
the tail and reads a character. Here are executed x86-64 excerpts
from the baseline. Hex offsets for EGCL start at its T2 local entry.
SBCL offsets start at the enclosing function.

```asm
EGCL T2 local function                   SBCL caller and local function
                                         0e4  movq %rbp,%r9
                                         0f4  movq %r9,%r11
                                         101  call +587
015  movq 0xd(%rax),%rax                 592  movq -0x20(%r11),%r14
08b  movq -1(%rdx),%rbx                  596  movq -0x28(%r11),%r15
08f  movq 7(%rdx),%rdx
     ... walk and check environment ...
1be  call *0x138(%r15)    # RPLACD       5d5  movb $0,0x69(%r12,%r8)
                                         5db  movq %r9,1(%r14)
24b  call *0x108(%r15)    # tail         5df  movq %r9,-0x20(%r11)
28e  call *5(%rax)        # input        650  call *-3(%rax)
2ba  call *0x108(%r15)    # character    61c  movq %rdi,-0x28(%r11)
```

SBCL makes a local call and passes the parent frame pointer. It marks
a card and writes the list link directly. The other two writes update
slots in the caller. EGCL walks a closure environment and makes three
runtime calls for those writes. Checking the nursery first reduces
the work inside those calls. Removing the two captured-variable
calls requires proving that their storage can stay in the caller
through every use, including across GC and nonlocal exits.

[Matched and differential CL-JSON flamegraphs](nursery-flames.svg)
show the remaining work. Both profiles used 14 warmups and two
validated requests. We recorded 2,558 user samples for EGCL with
frame pointers and 803 for SBCL, with 5 and 12 unknown leaves.
Two samples per engine lacked a RUN frame. Width is main-thread
user time per request in each profiling window. Engine-specific
wrappers leave many paths unmatched. The profiles locate work
and are sensitive to clock speed. Use the unprofiled paired times
above for the effect of this change.

## Where the CL-JSON time goes

![Warmed application medians in two fresh processes](work-speed.svg)

**CL-JSON took 2.30× and 2.27× as long as SBCL.** The two launches
agree on why. EGCL retired **2.89× as many instructions** and spent
**2.70–2.72× as many cycles** on the application thread. It sustained
3.41–3.42 instructions per cycle against 3.19–3.21 in SBCL. The
first question is why so much more code runs.

| Launch | EGCL elapsed | SBCL elapsed | EGCL main user | SBCL main user | EGCL instructions | SBCL instructions |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| A | 3.268 s | 1.422 s | 3.250 s | 1.105 s | 25.56 B | 8.84 B |
| B | 3.223 s | 1.422 s | 3.210 s | 1.120 s | 25.52 B | 8.84 B |

Each row compares medians from six interleaved, validated requests in
fresh processes. B reversed the startup order. [Individual times](work-times.csv)
include user CPU on the main thread. Elapsed time also includes waiting
and work on other threads can overlap it. On this shared machine the
two measures gave different ratios. [Separate counters](work-totals.csv)
exclude workers and cover one validated request per engine per launch.

![Estimated excess instructions per CL-JSON request by location and operation](work-gap.svg)

### Two large sources of extra work

**Runtime and external code plus generated stack moves account for
about 71% of the estimated main-thread CPU difference.** The table
partitions the [sampled locations](work-split.csv) once. Each entry
is EGCL minus SBCL. The CPU columns estimate where samples landed.
They cannot tell us how many seconds a change will save.

| Location | Extra instructions A | Extra instructions B | Extra user CPU A | Extra user CPU B |
| --- | ---: | ---: | ---: | ---: |
| Runtime and external libraries | 8.49 B | 8.70 B | 982 ms | 861 ms |
| Generated stack loads and stores | 3.26 B | 3.08 B | 548 ms | 622 ms |
| Generated comparisons and conditional branches | 2.93 B | 2.89 B | 253 ms | 271 ms |
| Generated calls, returns and frame operations | 0.32 B | 0.25 B | 118 ms | 106 ms |
| Other generated code | 1.71 B | 1.49 B | 254 ms | 229 ms |
| Unmapped, unmatched and sampling residual | 0.02 B | 0.28 B | −10 ms | 0 ms |
| **Total** | **16.72 B** | **16.69 B** | **2,145 ms** | **2,090 ms** |

A library routine written in Lisp counts as generated code. A Rust or
C helper counts entirely in the first row, including its own stack
moves. Equivalent operations can be on opposite sides of this boundary.
The [instruction breakdown by tier and helper family](work-detail.csv)
lets us inspect both. Moving a check into the caller can change rows
without saving work.

### Where the extra calls go

Hardware counted **308 million calls** per round trip against **146.5
million** in SBCL. The [sampled call destinations](work-edges.csv)
explain why comparing only Lisp functions misses so much work.

* About 70–73 million EGCL calls went from generated Lisp into native
  helpers. Around 94–97 million calls stayed inside runtime and external
  code, versus 17–18 million in SBCL. About 13 million SBCL targets from
  Lisp remain unidentified. We cannot treat those as zero-cost calls.
* The [hot pairs](work-pairs.csv) connect the wide
  [alist encoding branch](join-profile.csv) to dynamic control operations.
  The list encoder sets up handlers and a restart to retry the input
  as an object. Other users include the string decoder. In EGCL the
  control dispatcher saves six registers and reserves a frame before
  choosing an operation. Even an ordinary symbol read can enter a
  separate general dispatcher and call a separate lookup routine.
  [SBCL's binding path](#following-the-control-calls) updates an indexed
  thread slot inline.
* The control dispatcher and symbol operations together executed
  3.27–3.48 billion instructions in EGCL. Their [own sampled user
  time](work-families.csv) was 363–370 ms. Eliminating **half** of that
  cost would save about 0.18 s of CPU at unchanged throughput elsewhere.
  This is a planning scenario. The binding semantics and error paths
  still have to work. Allocation, collection, argument packets and
  other helpers account for the rest of the runtime row.

### What forces a value back onto the stack

In the installed x86-64 code for ordinary character output, EGCL
stores the cursor twice. It reloads it for the checked string write,
then reloads it again and checks the low bit again for the increment.
SBCL's string output function keeps the cursor in a register.
These are executed excerpts, with unrelated instructions omitted.
Offsets are hexadecimal.

```asm
EGCL T2 %WRITE-CHAR                    SBCL CHARACTER-OUT
 eb  mov  %rdi,-0x30(%rbp)              d  mov  0xa5(%r9),%rdx
 f2  mov  %rdi,-0x28(%rbp)             28  mov  -7(%rdi),%rax
10e  mov  -0x30(%rbp),%r11             2c  cmp  %rdx,%rax
129  test $1,%r11b                     2f  je   grow
133  cmp  1(%rax),%r11                 31  lea  2(%rdx),%rax
155  mov  %edx,9(%rax,%r11,2)          35  mov  %rax,0xa5(%r9)
15e  mov  -0x28(%rbp),%rdi             47  cmpb $0x51,%r10b
162  test $1,%dil                      4b  jne  slow
16c  add  $2,%rdi                      53  mov  %esi,1(%rdi,%rdx,2)
```

SBCL also executes its outer WRITE-CHAR function. The excerpt illustrates
one difference inside the operation. It does not compare whole-call costs.
[Instruction selection](../../compiler/select.lisp) admits only a
restricted set of character stores to the register path.
[The ordinary store template](../../compiler/template.lisp) reloads
inputs from their stack slots. The checked store's success already
establishes an integer index. Preserving that fact and keeping the
value live through the write are separate compiler problems.

Across the whole request a [local register trace](work-flow.csv)
estimated 264–273 million reloads where the destination appeared to
retain the value. Even perfect removal would save only about 1% of
instructions. Another 713–781 million stores wrote zeros. The garbage
collector can inspect stack slots. Skipping initialization requires
proving which slots are live at each collection point. These counts
are subsets of the stack row and must not be added to it.

### Cross-checks on independent applications

Babel spent nearly all its execution in eight promoted converters.
It retired 2.28 B instructions versus 0.71 B. Generated code accounted
for an estimated 235–248 M stack moves versus 8–10 M, and 793–845 M
comparisons and conditional branches versus 250–255 M. This workload
exposes the cost even when very little time crosses into the runtime.

CL-PPCRE retired 7.82 B instructions versus 2.16 B. Native code
accounted for 2.54–2.55 B of the difference. Generated stack moves
accounted for another 1.33–1.34 B. In both CL-JSON and CL-PPCRE, T1
alone accounted for about three fifths of EGCL's generated stack moves.
Library frames therefore matter even when application bodies reach T2.

The best shared target is to keep checked values in registers across
ordinary operations, including their success paths, and materialize
the recovery state only where a slow path needs it. For T1, first
measure how much frame initialization can go away by reusing slots
whose values are dead. The independent
test is whether stack traffic falls in CL-PPCRE and Babel as well as
CL-JSON. For the runtime, measure the work eliminated by bypassing
the general dispatcher on common symbol operations. Avoid counting
a helper's disappearance as a win if its work simply moves elsewhere.

### How the measurements were checked

The default executable was built at `ce76e6e80` with automatic
promotion. The following report-only merge did not change the code.
SBCL 2.6.11 used the same workload, dependencies, declarations and
validation. We warmed both on logical CPUs 4 and 5 for 12 JSON, 128
Babel and 116 CL-PPCRE requests. Each then ran three settling requests
on CPU 4 in the measurement loop. Both launches kept their installed
T2 sets unchanged from the start of timing through the last profile.
There were 44 tracked JSON functions, eight Babel converters and
53 CL-PPCRE bodies in T2. Calls to T1 still count. The earlier
[T1-only comparison](#t2-coverage-and-executed-calls) measures its effect.

* Timing alternated the engine that ran first in each round. There
  were six rounds per launch for CL-JSON and CL-PPCRE, twelve for
  Babel. [Paired ratios and intervals](work-variation.csv) use the
  median of within-round ratios and 10,000 whole-round bootstrap
  resamples with seed 5066. These differ from the ratio of medians.
  Both JSON intervals stayed above 2×. They describe variation
  within each launch on this shared host.
* A separate perf run sampled all taken user branches on the main
  thread. For each pair of adjacent edges after skipping the newest
  edge, we decoded from the older target through the newer branch
  using Capstone 5 and text read from the running benchmark. We
  discarded missing spans and invalid endpoints. Each observed
  instruction carries the hardware taken-branch count per request
  divided by the number of sampled spans, including discarded ones.
  The table leaves the difference from measured totals visible.
  CL-JSON reconstructed 97.1–100.3% of instructions, 98.5–100.1% of
  branches and 97.7–99.3% of calls. The JSON edge table distributes
  measured calls according to observed call pairs. L means generated
  Lisp, R means runtime or external and ? means unresolved.
* Reconstruction is less precise on short runs, especially Babel.
  The SBCL instruction estimates there were 5.6–9.7% low. Use
  counters for totals. We dropped an earlier short Babel probe and
  one where the tier set changed. All retained profiles covered
  two requests for JSON, 48 for Babel and ten for CL-PPCRE per
  sampling pass. No sampling was active during elapsed timings.
* An independent user CPU profile at 997 Hz provided the
  [20 hottest locations](work-hot.csv) by self samples in each
  engine, including runtime functions. In JSON they cover 35–36%
  of EGCL and 49–50% of SBCL. We mapped sampled instruction addresses
  to the same installed text. Profile milliseconds use that pass's
  measured user CPU. Normalized milliseconds in the table above
  apply the sample fractions to the unprofiled median user CPU.
  Using the profile interval directly gives 0.86–0.89 s excess in
  native code and 0.49–0.60 s at generated stack moves. Interrupts
  can land after a costly instruction. Treat these locations as
  evidence for investigation, especially around loads and branches.
* Stack moves count MOV-family accesses based directly on RBP or RSP.
  Push, pop, call, return and frame adjustments count separately.
  Comparisons include CMP and TEST. Register tracking follows copies
  between frame slots and registers only within a sampled span and
  forgets values across unsupported operations. The resulting
  patterns overlap. They are candidates for compiler analysis.

### Matching the application functions promoted to T2

![Default and broader library promotion with the same tracked application functions](matched-speed.svg)

This follow-up to the [earlier promotion test](#what-more-t2-changed)
used its original `ba5cde6ae` builds. We matched the names of promoted
application functions before timing. The engines warmed for 12 JSON,
18 Babel or 96 CL-PPCRE requests, with extra REPL turns between
requests to drain pending promotions. Then they settled for three
requests and ran sequentially. We reversed startup order for B and
rotated measurement order on the same shared host. A separate build
on other CPUs may have overlapped the second Babel launch.

| Workload | Matched application bodies | Default → broader library bodies | Instruction change A / B | Cycle change A / B |
| --- | ---: | ---: | ---: | ---: |
| CL-JSON | 44 | 24 → 205 / 207 | −5.7% / −3.9% | +9.4% / +10.5% |
| Babel | 8 | 28 → 139 | −0.06% / −0.06% | +0.46% / +0.61% |
| CL-PPCRE | 42 | 15 → 193 | −3.8% / −3.8% | −5.0% / −1.6% |

[Elapsed rounds](matched-requests.csv), [paired changes and intervals](matched-summary.csv)
and [counter measurements](matched-counters.csv) show no reliable
elapsed improvement. CL-JSON had 83–86% more branch misses.
Promoting more library functions by itself lost cycles even with
the same JSON coverage. We kept the default policy.

## Returning one value at local exits

![Warm timings for two fresh launches of EGCL, the direct result trial and SBCL](join-speed.svg)

**Keep the existing compiler.** The experimental change removed 92%
of Babel’s machine calls, yet elapsed time changed by only 0.2% in
each launch. CL-JSON slowed down. A machine call count says little
about the total cost of the work behind those calls.

| Workload | Launch | Default | Direct result trial | SBCL | Default / SBCL | Paired time saved, 95% interval |
| --- | :---: | ---: | ---: | ---: | ---: | ---: |
| CL-JSON | A | 2.615 s | 3.098 s | 1.285 s | 2.04× | −14.2% [−46.3%, +2.3%] |
| CL-JSON | B | 2.927 s | 3.307 s | 1.208 s | 2.42× | −7.4% [−16.4%, −2.8%] |
| Babel UTF-8/16 | A | 161.4 ms | 161.1 ms | 59.4 ms | 2.72× | +0.2% [−0.1%, +0.4%] |
| Babel UTF-8/16 | B | 161.2 ms | 161.0 ms | 62.0 ms | 2.60× | +0.2% [−0.1%, +0.3%] |
| CL-PPCRE | A | 896.2 ms | 872.0 ms | 210.6 ms | 4.26× | +2.7% [−4.6%, +2.9%] |
| CL-PPCRE | B | 883.7 ms | 883.1 ms | 209.6 ms | 4.22× | +0.1% [−13.3%, +12.3%] |

[Raw times](join-requests.csv), [paired differences and gap closed](join-summary.csv)
and [separate counter runs](join-counters.csv) cover the same checked
requests. Positive savings mean faster execution. Each interval uses
10,000 bootstrap resamples of complete rounds with seed 5066. Keep
the two launches separate. CL-JSON’s cycle increases of 0.8% and 2.2%
were smaller than the elapsed slowdowns on the shared machine.

### How much could the search save?

We followed the widest encoding path through association lists,
object members and writing key strings. In a [matched CPU profile](join-profile.csv),
EGCL spent 856 ms in stacks containing `ENCODE-JSON-ALIST` per
request against 239 ms in SBCL. The corresponding totals for
`WRITE-JSON-CHARS` were 163 and 33 ms. Only 58 and 20 ms passed
through the reverse association searches. These inclusive costs overlap.
Matching SBCL’s search time alone would save about 38 ms out of
1,960 ms of EGCL user CPU, roughly 2%.

SBCL called a 90-byte equality scan directly. EGCL reached a 596-byte
T2 scan through the generic T1 keyword handler. The installed inner
loop below shows a nonempty entry. Both implementations check the
entry’s tag. EGCL repeats that check before loading the right side
of the pair. SBCL uses the result of the first check.

```asm
EGCL T2                              SBCL
 85  mov  %eax,%r11d                  2b  lea  -0x7(%rdx),%eax
 88  and  $0xf,%r11d                  2e  test $0xf,%al
 8c  cmp  $0x1,%r11d                 30  jne  0x54
 90  jne  0xb8                        32  mov  0x1(%rdx),%rbx
 96  mov  %r8,%rbx                    36  cmp  %rbx,%r8
 99  lea  -0x1(%rdi),%r11d            39  jne  0x40
 9d  test $0xf,%r11b
 a1  jne  0x1ec
 a7  mov  0x7(%rdi),%rdx
```

We tried expanding two-argument `MEMBER`, `ASSOC` and `RASSOC`
in the caller when the key permits identity comparison. Other keys
kept the ordinary call. This exposed a more general issue. An early
return from a local block could pass the primary result directly,
but falling through to the same destination still saved and restored
a multiple-value packet. The first expansion actually increased
CL-JSON calls. Using a local result instead cut median instructions
by 2.2% on CL-JSON and 1.4% on CL-PPCRE in the TC counter screen.
It had little effect on Babel. This screen measured work only.

The chart tests a separate change to the compiler, with ordinary list
searches unchanged. When only the primary result was needed, the trial
let the normal path skip packet handling just like an early return.
It preserved the original destination for paths that still needed
the packet. The [earlier branch traces](tier-pairs.csv) showed a
Babel converter calling the packet helpers in its loop. The trial
cut median calls from 1.74 million to 133 thousand per request
but retired only 0.96% fewer
instructions. The two launch medians for cycles changed by less
than 0.3% each. Seven of the eight installed T2 converter sizes
matched. The remaining size grew from 28,028 to 34,729 bytes. Local
function ordinals changed between builds, so we compared size sets
and did not use the ordinal alone to identify a particular converter.

### Conditions for the local exit tests

The starting tree was EGCL `ce76e6e80` on x86-64 Linux with SBCL
2.6.11. FA and FB in the data denote launches A and B. B reversed
startup order. After 11 CL-JSON, 18 Babel or 96 CL-PPCRE warmups
and three settling requests, we rotated all six request orders in
a persistent loop on CPU 4. Warmups allowed concurrent work and
extra REPL turns for compiler workers. Timed requests ran one at
a time with automatic promotion and stable installed T2 labels.
Both builds reached 44 JSON functions, eight Babel converters and
53 CL-PPCRE bodies. TC was an earlier three-build counter comparison.

The CPU profile used a separate EGCL build with frame pointers.
After 14 warmups and a counter request, we sampled two requests per
implementation at 997 Hz. The driver appeared in 1,920 of 1,922 EGCL
samples and 825 of 828 SBCL samples. The profile scales sample
fractions by the main thread’s user CPU time. Only the partition
rows add to the request total. They assign identified collection
work first, then split encoding and decoding by caller. Unresolved
leaves accounted for about 7 ms on EGCL and 23 ms on SBCL.

## T2 coverage and executed calls

![Warmed CL-JSON, Babel and CL-PPCRE request times by tier](tier-speed.svg)

**Keep the current promotion policy for now.** In two fresh launches
the default CL-JSON request took 2.21× as long as SBCL. The experimental
policy moved most remaining library work into T2 but used 12% more
cycles. The broader build also diverted compilation from application
code. The comparison tests a policy under a fixed warmup budget.
It leaves open how fast the same set of application functions could
run with more library coverage.

| Workload | Launch | T1 only | Default | Broader T2 | SBCL | Default / SBCL |
| --- | :---: | ---: | ---: | ---: | ---: | ---: |
| CL-JSON | A | 3.308 s | 2.491 s | 2.411 s | 1.128 s | 2.21× |
| CL-JSON | B | 4.077 s | 3.130 s | 3.574 s | 1.415 s | 2.21× |
| Babel | A | 195.8 ms | 81.1 ms | 81.4 ms | 34.7 ms | 2.34× |
| Babel | B | 173.3 ms | 80.0 ms | 79.8 ms | 32.6 ms | 2.46× |
| CL-PPCRE | A | 784.6 ms | 747.7 ms | 645.4 ms | 135.9 ms | 5.50× |
| CL-PPCRE | B | 1074.7 ms | 887.1 ms | 839.2 ms | 211.3 ms | 4.20× |

[All timed rounds](tier-requests.csv) and [paired changes and
intervals](tier-summary.csv) report elapsed time without profiling.
Medians by implementation need not give the same direction as median
paired changes. The latter measure the reduction from default within
each round. Their 95% intervals use 10,000 bootstrap resamples of the
paired rounds with seed 5066. Gap closed uses the medians by build
and SBCL as in the [earlier comparison](#branching-directly-on-structure-tests).
The shared host varied substantially. Treat the launches separately.

### What more T2 changed

| Workload | Launch | T2 app bodies | T2 library bodies | Instructions | Cycles | Machine calls |
| --- | :---: | ---: | ---: | ---: | ---: | ---: |
| CL-JSON | A | 44 → 39 | 24 → 141 | −5.13% | +11.84% | −0.83% |
| CL-JSON | B | 44 → 39 | 24 → 139 | −4.34% | +12.45% | +0.15% |
| Babel | A | 8 → 8 | 26 → 25 | −0.06% | +0.20% | +7.62% |
| Babel | B | 8 → 8 | 27 → 25 | −0.06% | −0.22% | +7.64% |
| CL-PPCRE | A | 42 → 16 | 13 → 157 | −4.18% | −1.42% | −0.86% |
| CL-PPCRE | B | 42 → 17 | 13 → 159 | −3.69% | −5.53% | −0.14% |

Counts show default → broader coverage. Application counts use
the JSON and CL-PPCRE package names or the eight Babel converters.
Library counts use the EGCL- package prefix. Other installed code,
including the benchmark driver, appears in the total. Percentages compare one
separately counted request per launch and policy. Negative values
mean less work. [Counters](tier-counters.csv) include retired branches,
misses, instructions per cycle and near returns. [Self samples](tier-samples.csv)
separate CPU time and retired instructions. The [hottest labels](tier-hot.csv)
show how much of the sampled CPU time the top 20 explain. For default
CL-JSON they cover 40.0% and 37.8% across the two launches. A shared object or
unresolved region can cover multiple functions.

* **CL-JSON** went from roughly 30% of self CPU in T1 to 6–9%.
  The five JSON bodies left behind in launch A were local functions
  of the list encoder, number parser and array member encoder.
  Instructions per cycle fell from 3.40–3.41 to 2.89. Branch misses
  rose from 6.3 million to 11.8–12.0 million. Compiler worker CPU
  during warmup rose from 0.71–0.90 s to 2.19–2.61 s.
* **Babel** already spent 96.8% of sampled instructions in its eight
  T2 converters. The broader policy saved 0.06% of instructions.
  The two launch medians changed by less than 0.5 ms each.
* **CL-PPCRE** showed a possible gain. The paired reductions were
  3.2% and 5.4%, with the first interval spanning zero. The default
  policy installed 42 named application bodies against 16 and 17
  in the diagnostic. The original maps left about 16% of default
  instruction samples unresolved. A separate check after adding
  [method-local labels](../../docs/user/runtime-tools.md) attributed 5,944
  of 38,285 samples to these nested functions. The three most sampled
  were T2 closures for greedy repetition, non-greedy repetition and
  string matching. The original samples remain marked unknown.

### Which calls executed

[Hardware counts](tier-counters.csv) include user-mode near calls
from generated code and native libraries. A tail jump does not retire
a call. [Call directions](tier-calls.csv) and [frequent pairs](tier-pairs.csv)
estimate the split from separately sampled last branch records.
These estimates scale the fraction of recorded edges by the measured
total. Branch histories overlap and sampling can throttle in bursts.
Use the Babel edge rankings qualitatively, especially for SBCL.

Default CL-JSON executed 307–311 million calls per request against
145 million in SBCL. Of the EGCL calls, approximately 98–101 million
went from native code to native code, 70–72 million from generated
code into native helpers and 37 million between T1 and T2. In launch A
the two crossing directions account for 26.6 million calls from T2 to
T1 and 10.0 million from T1 to T2. Reducing crossings alone leaves
most calls in place.

The wide [alist encoding path](binding-flames.csv) includes writing
JSON strings. In the sampled code, SBCL calls `%RASSOC-EQ` directly
from `WRITE-JSON-CHARS`. EGCL goes through a function-designator wrapper,
then `%RASSOC`, then the equality scan. The wrapper and the general
keyword handler each run about three million times per request.
The check for a key or a non-default test matters in the general case.
The caller here supplies only the two required arguments.

### Is crossing a tier costly?

[Controlled scan counts](tier-crossing.csv) use the same diagnostic
image and force only the indicated saved bodies to T2. The driver stays
at T1. Each request checks 1.2 million searches for a character in an
empty list or at the end of an eight-entry list. Four balanced rounds
in each of two fresh launches on CPU 2 gave these rounded instructions
per search, including the loop and wrapper.

| List size | T1 → T1 | T1 → T2 | T2 → T1 | T2 → T2 |
| --- | ---: | ---: | ---: | ---: |
| 0 | 275 | 257 | 291 | 273 |
| 8 | 736 | 478 | 752 | 494 |

Every combination executed three machine calls per search. A T2
scan saved 258 instructions on eight entries with either caller.
A T2 caller added 16 instructions with either scan. The interaction
rounds to zero. This experiment found no additional instruction cost
for crossing the tier boundary on this path.

The installed T1 caller branches at offset `0x105` directly to the end
of keyword parsing at `0x28d` for two arguments. T2 materializes two
NIL results at `0x11f`, reloads parser state and tests the count again
at `0x257`. Both reserve a 176-byte frame. At three million calls,
removing the 16-instruction regression alone would save about 0.2%
of default CL-JSON instructions. Avoiding the wrapper and generic
argument handling together offers more scope.

### Does a higher inlining budget help?

We raised the named-call growth budget and size limit to 256 Core
operations in a separate diagnostic build. The usual allowance is
a quarter of the caller, at least 16 and capped at 64. The identity
guards, fixed arity, supported operations and recovery limits stayed
in force. A control called a leaf containing fourteen additions four
million times. The larger budget cut measured calls from 4.14 million
to 0.14 million including driver overhead. The promoted caller grew
from 319 to 3,531 bytes. Redefining the leaf changed the answer and
the new side effect ran once per iteration.

In the [application screen](tier-inline.csv), **none of the 135
matched T2 bodies changed** after normalizing relocation operands in
the [disassembly comparison](tier-bodies.csv). This covers 66 CL-JSON,
34 Babel and 35 CL-PPCRE labels including libraries. For speed of
diagnosis we allowed extra top-level inputs between warmups to drain
compilation, then used the persistent loop and two counter requests
on CPU 2. Both processes installed the same named bodies in each
comparison. The shorter CL-PPCRE screen reached 15 named application
bodies. These counters test whether the change affected generated work.
They do not establish an elapsed-time improvement.

The eligibility rules matter here. The live helper selector follows
one dominant path to another helper in the same arena. It cannot
import an arbitrary saved library function. The named inliner also
excludes keyword argument lists and leaves with further calls.
Increasing the budget cannot remove the wrapper and keyword handling
in the association-list example.

### Measurement conditions

EGCL `ba5cde6ae`, before the dynamic binding change, and SBCL 2.6.11
on shared x86-64 Linux. The T1 control disabled automatic promotion.
The experimental sparse image retained Core for named functions
across nine library packages and lowered the saved-function threshold
to 16,384. It kept the automatic helper worker active even when the
image entry had a profile. The normal build was unchanged.

After 12 JSON, 18 Babel or 96 CL-PPCRE warmups, all four processes
entered identical persistent request loops with three settling calls.
This kept REPL turns from continuing to schedule compilation between
requests. Each call ran the original workload and validation. The
main threads ran sequentially on CPU 4 in balanced orders. Launch B
reversed startup order. Installed labels stayed stable and no worker
CPU was observed in the retained timing rounds. Warmup worker times
sum sampled worker CPU deltas during calls, excluding setup and
between-request work. Timings, hardware counters, CPU samples,
instruction samples and branch traces came from separate requests.

## Direct slots for dynamic bindings

![Warmed CL-JSON and restart validation times](binding-requests.svg)

**Restart validation ran faster in 46 of 48 paired rounds.** The median
paired reductions were 2.32% and 3.20% in separate launches. CL-JSON
was 1.42% and 1.87% faster by paired medians, but both intervals
include zero. An earlier run under counters went the other way.
**The CL-JSON timing effect remains uncertain.**

| Warmed request | ec36c6fd | Candidate | SBCL 2.6.11 | Candidate / SBCL | Time gap closed |
| --- | ---: | ---: | ---: | ---: | ---: |
| CL-JSON A | 3.323 s | 3.289 s | 1.414 s | 2.33× | +1.7% |
| CL-JSON B | 3.431 s | 3.312 s | 1.427 s | 2.32× | +6.0% |
| Restart rows A | 136.29 ms | 133.30 ms | 25.96 ms | 5.13× | +2.7% |
| Restart rows B | 137.04 ms | 132.71 ms | 25.99 ms | 5.11× | +3.9% |

[Request times](binding-requests.csv) are unprofiled. CPU 4 on shared
x86-64 Linux, 12 warmups per fresh process and all six execution orders
per group. A started SBCL first. B started the baseline first. Medians
by build and the fraction of the EGCL to SBCL gap closed use the same
formula as the [structure comparison](#branching-directly-on-structure-tests).
Chart intervals use 10,000 resamples of paired rounds within each launch,
with seed 5066. Shared machine load and variation between processes
remain sources of uncertainty.

The baseline is the tree merged in #1540. The default compiler promoted
the same 44 CL-JSON and 24 library functions before timing.
[Restart validation](restart-rows.lisp) processes 550,000 rows, installs
restarts and checks the total after handling out-of-range values.
Four application and four library functions stayed at T2. This workload
isolates the effect on restarts. Its remaining gap is over 5×.

### Following the control calls

In the [previous CL-JSON profile](structure-flames.csv), encoding alists
accounted for 34.3% of user CPU time. The list encoder tries one encoding
and can invoke a restart to choose another. We traced 56 of 3,255 CPU
samples through binding a symbol and another 56 through unwinding.
These costs span several callers. The two operations together put an
upper bound of about 3.4% on their direct contribution in that capture.

The installed code for `ENCODE-JSON-LIST-GUESSING-ENCODER` illustrates
the difference. SBCL saves the old value on its binding stack and
updates the indexed cell in the thread. EGCL passes the owner, symbol
and value to the runtime and checks for a pending transfer. Offsets
are hexadecimal. The two implementations use different calling
conventions.

```asm
 EGCL T2                                SBCL 2.6.11
 33c  mov  %rbp,%rsi                    d3  mov  $0x1e8,%r14d
 33f  mov  $0x11,%edx                   d9  mov  (%r14,%r13,1),%rax
 344  mov  -0x78(%rbp),%rcx             dd  mov  0x10(%r13),%r15
 34b  mov  -0x60(%rbp),%r8              e1  add  $0x10,%r15
 352  mov  %r15,%rdi                    e5  mov  %r15,0x10(%r13)
 355  call *0xa0(%r15)                  e9  mov  %rax,-0x10(%r15)
 35c  cmpq $0,0x10(%r15)                ed  mov  %r14d,-0x8(%r15)
 361  jne  0x114b                       f1  mov  %rcx,(%r14,%r13,1)
```

EGCL still makes that call. Previously, the runtime calculated the
height of a sparse tree and followed or created a path for every
indexed binding. Now it checks one of eight slots using the low three
index bits. An empty slot or a matching full index avoids the tree.
Colliding indexes still use the tree. The collector visits both the
active value and any shadowed value needed on return or unwind.

[Separate counters and samples](binding-samples.csv) come from an
additional counter request followed by an EGCL request sampled every
499,979 main-thread user instructions. Both restart launches retired
6.01% fewer instructions. Samples in the binding table, indexed read
and binding helpers dropped from 372 to 160 and from 360 to 157.
Inlining can move samples between helpers, so we also report the
enclosing control dispatcher separately. CL-JSON retired
4.52% and 4.88% fewer instructions. Samples in symbol cell lookup,
resident value lookup and value reads together also fell from 4,958 to
2,948 and from 5,128 to 2,828. Those paths varied across launches, so
we cannot attribute the whole difference to binding.

### Application checks

The earlier [counter screen](binding-counters.csv) timed six rounds
under hardware counters on the same CPU. Negative changes mean fewer
cycles or instructions. The CL-JSON time regression in this screen
occurred despite lower cycle counts in all six rounds.

| Workload | Before | Trial | SBCL | Cycles | Instructions |
| --- | ---: | ---: | ---: | ---: | ---: |
| CL-JSON | 2.958 s | 3.060 s | 1.429 s | −0.75% | −0.44% |
| Restart validation | 150.21 ms | 145.35 ms | 32.35 ms | −3.32% | −6.01% |
| UTF-8/16, Babel | 171.76 ms | 174.17 ms | 73.35 ms | +0.13% | +0.001% |
| CL-PPCRE | 509.83 ms | 504.19 ms | 122.79 ms | +0.41% | −0.23% |

All eight Babel converters and 42 CL-PPCRE functions were stable at
T2 after 18 and 96 warmups respectively. Neither control showed a
convincing speedup.

![CL-JSON CPU profiles for indexed bindings](binding-flames.svg)

[Profile breakdown](binding-flames.csv) compares the preceding EGCL
and SBCL traces with a new capture under the same settings. Frame
pointers, 20 warmups, one counter request and two calls sampled at
997 Hz. Bar widths use a common CPU time scale. The captures were
made at different times and serve to locate work.
Encoding alists still accounts for 34.8% of the candidate's CPU
time, about 1.14 s against 0.24 s in SBCL. The share in the control
dispatcher rose from 6.08% to 6.55%. Faster bindings leave most of
this path intact.

## Branching directly on structure tests

![Warmed times for CL-JSON and YASON](structure-requests.svg)

The x86-64 change removes work in the three stream routines. **CL-JSON
elapsed time remains inconclusive.** Across two independent launches,
the share of the three routines fell from 9.09% to 8.17% of sampled
instructions. Other parts of the application moved in the opposite
direction. In B, the three stream routines lost 398 samples while
`%RESIDENT-VALUE`, `Chain::read_value` and `symbol_cell` gained 447.
Those symbols cover multiple operations. The samples cannot attribute
the whole difference to cache misses.

| Warmed request | ea7e1dde | Candidate | SBCL 2.6.11 | Candidate / SBCL | Time gap closed |
| --- | ---: | ---: | ---: | ---: | ---: |
| CL-JSON A | 3.347 s | 3.399 s | 1.434 s | 2.37× | −2.7% |
| CL-JSON B | 2.996 s | 2.936 s | 1.379 s | 2.13× | +3.7% |
| YASON A | 173.61 ms | 173.47 ms | 25.35 ms | 6.84× | +0.1% |
| YASON B | 176.26 ms | 177.31 ms | 25.20 ms | 7.04× | −0.7% |
| YASON C | 174.20 ms | 173.51 ms | 25.04 ms | 6.93× | +0.5% |
| YASON D | 174.57 ms | 175.76 ms | 25.32 ms | 6.94× | −0.8% |

[Raw request times](structure-requests.csv) include every measured round.
Each row above shows separate medians. Gap closed is the reduction in
the EGCL median divided by the original difference from SBCL. The
chart pairs requests within a round, takes the median percentage
reduction and gives a 95% percentile interval from 10,000 resamples
of whole rounds (seed 5066). This can differ in sign from comparing
separate medians. A and C started the baseline first. B and D started
SBCL first. Each group rotated all six orders on CPU 4 on a shared Linux
host. CL-JSON retained 44 automatic T2 entries and 24 library entries
after 12 warmups in both processes. YASON retained 12 T2 application
functions in each launch, exercised the same T2 `%WRITE-CHAR` and checked
the encoded result on every request.

### What the generated code does

In the earlier [CL-JSON profile](optional-flames.csv), encoding alists
took 963 ms of user CPU per request against 242 ms for SBCL. Reading
JSON strings took 257 ms against 110 ms. Both paths repeatedly check
stream layouts. SBCL's `WRITE-CHAR` branches on the stream layout at
offsets 44–48 (hex), then reads the next field at 4e. EGCL used to
construct a Lisp truth value and test it again. Here is the successful
path through the installed T2 `%WRITE-CHAR` on x86-64, with addresses
relative to the function entry.

```asm
  ea7e1dde                          candidate
  48  mov  truth(%rip),%rdx         48  lea  -5(%rbx),%r11d
  4f  mov  %rbx,%rax                4c  test $15,%r11b
  52  mov  %eax,%r11d               50  jne  miss
  55  and  $15,%r11d                56  cmpl $95,-5(%rbx)
  59  cmp  $5,%r11d                 5d  jne  miss
  5d  jne  make_nil                 63  mov  19(%rbx),%rdx
  63  cmpl $95,-5(%rax)
  6a  je   79
  79  mov  %rdx,%rax
  7c  mov  %rax,%rdx
  7f  cmp  32(%r15),%rdx
  83  je   miss
  89  mov  %rbx,%rax
  8c  mov  19(%rax),%rdx
```

Only a single accepted layout, a known non-NIL success value, an
uninterrupted fallthrough and a dead Boolean result qualify. A
proven layout permits reading from the original register. The field
itself is read anew. T2 code sizes fell from 939 to 889 bytes for
`%WRITE-CHAR`, 3,237 to 3,137 for `%READ-CHAR` and 3,176 to 3,084
for `%PEEK-CHAR`. No calling convention changed.

[Separate counters and instruction samples](structure-samples.csv)
come from one additional request per process for user-mode counters,
then a further request per EGCL process sampled every 499,979 retired
instructions on the main thread. A used 0.81% fewer instructions and
1.25% fewer cycles. B used 0.10% more instructions and 1.42% more
cycles. Neither launch changed the installed T2 set.

### Independent checks and CPU profiles

The [four-application screen](structure-counters.csv) ran six warmed
rounds under hardware counters before the final compiler refactoring.
The three installed stream routines matched the final build after
normalizing RIP-relative addresses. These are separate measurements
from the unprofiled timings above. Negative changes mean less work
or time.

| Workload | Before | Trial | SBCL | Time change | Cycles | Instructions |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| CL-JSON | 2.132 s | 2.180 s | 0.818 s | +2.26% | −2.26% | −1.69% |
| UTF-8/16, Babel | 93.86 ms | 95.69 ms | 47.23 ms | +1.96% | −0.20% | −0.02% |
| CL-PPCRE | 528.94 ms | 468.01 ms | 123.28 ms | −11.52% | −0.18% | +0.001% |
| YASON | 102.08 ms | 100.93 ms | 28.42 ms | −1.12% | −1.81% | −0.38% |

Babel's eight converters and 42 CL-PPCRE functions stayed at T2.
Their instruction counts were nearly unchanged. Host speed varied
enough to make the apparent CL-PPCRE gain and Babel slowdown unreliable.
In YASON A, the candidate also promoted `%SLOT-OFFSET` after setup.
B through D used 24 warmups instead of 18. All 16 library T2 names
matched and stayed stable. The candidate was slower in both launches
that started SBCL first and faster in C. This leaves a possible small
regression. The intervals within each launch understate the uncertainty
across launches.

![CL-JSON CPU profiles on a common time scale](structure-flames.svg)

[CPU time by path](structure-flames.csv) uses two profiled calls
after 20 warmups and a counter request. The baseline and SBCL traces
come from the preceding comparison. The candidate used the same
frame-pointer build settings and 997 Hz sampling. The three captures
ran at different times. Use the paired measurements for timing claims.
The three stream routines accounted for 5.41% and 5.01% of CPU samples,
but together took about 147 ms before and 168 ms in the slower
candidate capture. The share in `%RESIDENT-VALUE` increased from
0.83% to 1.94%. Encoding alists remains the widest named path,
at 34.3% of the candidate's CPU time.

## Passing optional arguments in registers

![Warmed application times with optional arguments in registers](optional-requests.svg)

**CL-JSON showed no clear change in elapsed time.** In the longer run
EGCL took 3.043 s before and 2.939 s after, versus 1.442 s for SBCL.
Those medians put EGCL at **2.04× SBCL time** and close 6.5% of the
gap. But the new build won only eight of 18 rounds. Its median paired
change was a 0.90% slowdown, with a 95% interval from a 6.90% slowdown
to an 11.77% speedup. A difference between two medians can have the
opposite sign from the median of the paired differences.

The initial six rounds went from 2.862 s to 3.195 s against 1.351 s
for SBCL, widening the gap by 22.1%. For the repeat we started fresh
processes in reverse order. Both groups held at 44 CL-JSON T2 entries.
In the repeat, the median time each EGCL main thread spent waiting for
a CPU was under 2 ms. In a separate counter run, the baseline ranged
from 2.16 to 3.06 seconds while user cycles varied by less than 8%.
The rate at which the machine ran the code varied substantially.

**CL-PPCRE** took 891.4 ms before and 881.4 ms after, against 214.6 ms
for SBCL. The trial won 16 of 18 paired rounds and closed 1.5% of the
gap. This was one set of processes on a busy host. An earlier six-round
[counter run](ranged-entry-bddef688.svg) gave a 12.2% slower median
despite a drop in cycles. It held at 35 T2 entries through those six
rounds. With a longer warmup, the application reached 42 entries.
We [excluded rounds](optional-excluded.csv) where the T2 set changed.

**Babel** barely changed at 163.6 ms before and 163.4 ms after, versus
65.5 ms for SBCL. The median of the paired changes was a 0.22% slowdown
with an interval spanning zero. The difference between the two medians
closed only 0.14% of the gap. All eight converters stayed in T2.

### What changed in the generated code

In the [installed x86-64 code](optional-entry.txt), EGCL used to save
the incoming registers, clear the rest of the frame and reload values
in `READ-CHAR`. With precise root maps, T2 can now fill omitted inputs
with tagged zero and move each input directly to its assigned location.
A read of a special variable cannot trigger collection, so that operation
alone no longer forces a full frame clear. The argument count has already
passed its bounds check. T2 carries that fact through the initial SSA
value and eliminates two redundant fixnum tests.

`READ-CHAR` shrank from 3,379 to 3,237 bytes and from 141 to 125 frame
references. SBCL used 646 bytes and dispatches on the argument count.
`PEEK-CHAR` lost 23 frame references and `WRITE-CHAR` lost six.
The 31 static call sites in EGCL's `READ-CHAR` look expensive, but
neither profile captured a sample in a child of that function.

[Matched and differential flamegraphs](optional-flames.svg) and
[CPU time by path](optional-flames.csv) cover two requests after 20
warmups with frame pointers enabled. The three stream functions together
fell from 6.42% to 5.41% of main-thread CPU samples in their own code.
Encoding association lists still accounted for 35% of the trial profile.
Sampling noise and changes in other paths affect these shares.

Across [four launches per build](read-variation-bddef688.csv), median
retired instructions fell from 26.09 to 25.72 billion per CL-JSON request.
On the following request, instruction samples in the three stream functions
fell from a median of 4,928 to 4,599. Each trial count was below every
baseline count. Work in special-variable and symbol lookups varied enough
across launches to affect the total. The two builds ran in separate
groups, so the code change cannot take credit for the whole difference.

[Raw elapsed times](optional-requests.csv) come from validated warmed
requests with no profiler. Each round ran both EGCL builds and SBCL
2.6.11 on CPU 4, cycling through all six orders on x86-64 Linux.
Each chart interval resamples paired rounds 10,000 times within that
group of processes. It excludes between-launch variation. The separate
[hardware counters](ranged-entry-bddef688.csv) cover main-thread user
code. Their short timed runs include the cost of collecting counters.

## Reusing registers across branches

![Warmed Babel times in twelve process groups](babel-registers.svg)

EGCL took **5.83% less time** at the median of twelve paired Babel
comparisons against 69127532d. Nine groups improved. EGCL still
took **2.50×** as long as SBCL. The 95% bootstrap interval for
the reduction was **−1.74% to 6.19%**, so a slowdown remains
possible. On this busy host individual requests sometimes went
from roughly 80 to 170 ms within a group. A second way to compare
the [raw times](babel-registers.csv) is to pair requests in the
same round. EGCL improved in 103 of 120 rounds. The median of
those changes within each group was positive in all twelve.

[Matched profiles and differential flamegraph](babel-registers-flames.svg)
show the UTF-8 decoder at 134 of 690 EGCL samples before and 76
of 521 after. EGCL retired **7.08% fewer instructions** in a
separately profiled warmed request, down from 2.463 billion to
2.289 billion. SBCL retired 718 million.

When a value could not stay in one register for its entire lifetime,
the allocator previously chose registers independently for every
piece. T2 now prefers the register covering the largest share of
weighted uses and checks each piece for conflicts. In the UTF-8
decoder this removed seven register moves between reading the
first byte and masking it. EGCL still jumps twice after skipping
the recovery block. SBCL goes straight from the load through a
tagged copy to the comparison.

Both versions used the same register preference. The final version
avoids allocating a list for each occupancy check. The median paired
reduction was 5.83% for the prototype and 5.78% for the final build.
Both produced the same eight converter sizes and instruction counts
within 0.01%. Each used all six launch orders of two EGCL builds
and SBCL 2.6.11, 16 warmups per process and ten alternating rounds
on CPU 4. All eight converters stayed in T2. The interval resamples
the twelve paired changes in process medians 10,000 times.

![Warmed CL-JSON control](json-registers.svg)

**CL-JSON was essentially flat.** Median time increased 0.23%,
from 3.366 to 3.374 seconds, versus 1.435 seconds for SBCL (2.35×).
One process group ran all six request orders on CPU 4. The [raw
data](json-registers.csv) include the 20 warmups per process
excluded from the medians. All 44 JSON functions stayed in T2
through timing and had matching code sizes across both builds.

## Direct character codes and byte-vector entry checks

![Warmed Babel and gzip elapsed times](babel-direct-codes.svg)

Compared with de931eef9, the two changes together cut warmed Babel
time by **5.97%** at the median of six paired comparisons. Every
group improved. The 95% bootstrap interval was 5.50–17.78%. EGCL
still took **2.56×** as long as SBCL at the median of the six
within-group ratios. Compare bars within each row because the shared
host changed speed during testing.

Checking one byte-vector layout on loop entry alone improved four
of six groups by a median 3.72% (interval −6.25% to 7.09%).
The trial with both changes used fresh processes. It also removed
the character tag round trip from adjacent string reads and
`CHAR-CODE` when the character has no other use.

| Hot path | EGCL before | EGCL after | SBCL |
| --- | --- | --- | --- |
| Byte-vector access | Test heap tag and layout on each access | Check the original argument on entry, retain index and write-value checks | Check the index and access the byte |
| UTF-16LE octet count | Tag a character, check the tag and unpack it | Shift the loaded scalar once for the fixnum tag | Use the scalar directly |

[Matched profiles and differential flamegraph](babel-direct-codes-flames.svg)
show the UTF-8 decoder still leading EGCL at 154 of 851 samples.
Retired instructions per warmed request went from 2.760 billion
to 2.568 billion with the entry check and 2.463 billion with both
changes. SBCL retired 718 million. The final build added a check
for an unused destination in the compiler. It produced the same
eight converter sizes and retired 2.463 billion instructions again.

**Gzip was inconclusive.** It took 190.13 → 190.83 ms in one pair
and 193.26 → 188.57 ms in the reversed pair. Each process ran
108 warmups and 18 timed requests with 115 stable T2 entries
in Chipz and Salza2.

[Raw timings](babel-direct-codes.csv) cover both trials on CPU 4 of
a shared x86-64 Linux host. Each used all six launch orders of the
two EGCL builds and SBCL 2.6.11. After 16 warmups per process,
ten timed rounds alternated direction. All eight Babel converters
remained in T2. Intervals resample the six paired changes in process
medians 10,000 times. Counters and stacks came from separate runs
after 12 warmups.

## Shifts and byte writes

![Babel launch groups and gzip timings](babel-byte-writes.svg)

The combined change reduced **Babel time by 6.92%** at the median
of paired comparisons against 5e76c9610. Five of six groups improved.
The 95% bootstrap interval was 1.80–15.31%. The median of the six
within-group EGCL/SBCL time ratios was **2.61×**. The machine changed
speed during testing, so compare the three bars in each row.
The shift alone improved four of six groups by a median 1.64%
with an interval of −21.11% to 8.84%, too wide to isolate a gain.

[Matched profiles and differential flamegraph](babel-byte-writes-flames.svg)
show both encoding and decoding still taking substantial time.
In one warmed request the baseline retired 3.027 billion instructions,
the shift alone 2.909 billion, and the combined change 2.760 billion.
SBCL retired 712 million. The UTF-16LE encoder still spends instructions
checking the owner, index and byte value before each store.

| Step | EGCL before | EGCL after | SBCL |
| --- | --- | --- | --- |
| Shift a byte left eight bits | Save registers, untag, multiply, check overflow and reload | Shift the tagged register when the full range fits | Shift the register |
| Write an octet | Dispatch across array layouts | Guard a direct byte write and resume T1 on a miss | Check bounds and write the byte |

**Gzip was inconsistent.** The first pair slowed from 194.91 to
347.49 ms. The reversed pair took 191.35 and 191.91 ms. It retired
4.84% fewer instructions and used 4.07% fewer cycles over sixteen
requests. A third pair went from 396.21 to 376.67 ms. The initial
slowdown remains unexplained. All three comparisons had 108 warmups
per build and 115 stable T2 entries in Chipz and Salza2. The first
pair ran 20 alternating requests per build, the reversed pair 16
with counters, and the third pair 18. Two additional runs had
promotions during timing and are marked excluded in the data.

[Raw timings](babel-byte-writes.csv) include every request on CPU 4 of
a shared x86-64 Linux host. Each Babel trial used all six launch
orders of two EGCL builds and SBCL 2.6.11, with 16 warmups per process
and ten alternating rounds. All eight converters stayed in T2 during
timing. Intervals resample six paired changes 10,000 times after
taking each process median. Each trial has its own baseline.

## Direct LOGIOR

![Warmed Babel and gzip request times](babel-logior.svg)

Babel took **98.52 ms** with direct LOGIOR, down from **102.31 ms**
on 5ebea88e. SBCL took **35.01 ms**, leaving a **2.81×** gap.
All six paired groups improved. The median paired reduction was
**3.54%** with a 95% bootstrap interval of **2.64–3.91%**.
One independent gzip pair went from 403.00 to 396.85 ms. More
process pairs would be needed to establish a gzip improvement.

[Matched CPU flamegraphs](babel-logior-flames.svg) show the helper
dropping from 25 of 489 samples to zero of 512. In the installed
UTF-16LE decoder, EGCL used to call the Lisp helper at offset
`625`, store the result and reload six registers. It now tests
two tags at `6ab` and `6b5` and executes `or %rdi,%rdx` at `6bf`.
SBCL uses `or %rcx,%rdi` at `b1` after a register shift.
EGCL still spills registers to multiply the high byte by 256.
One warmed request retired 3.12 billion instructions before the
change and 3.03 billion after it. SBCL retired 718 million.

[Raw timings](babel-logior.csv) compare the 5ebea88e baseline, the
cf2d033f optimization and SBCL 2.6.11 on a shared Linux x86-64 host.
Each group ran ten alternating rounds on CPU 4 after sixteen warmups
per process. All six launch orders were used. All eight T2 converters
stayed installed throughout timing. Gzip ran twenty alternating rounds
after 108 warmups per build with 115 stable T2 entries in Chipz and
Salza2. Bars show medians of process medians. The interval resamples
the six paired changes 10,000 times. The measurements preceded a
metadata change excluding LOGIOR from the hosted preview compiler.
Compare builds within this run because machine load varies across runs.

## CL-JSON after direct character writes

The first build changed ordinary character writes as well as writes
fed by CODE-CHAR. CL-JSON was slower by **3.14%** in one process group
and **0.19%** in a fresh group with the launch order reversed.
Only the size of `%WRITE-CHAR` differed among 71 installed T2 functions.

![CL-JSON comparisons with 20 warmups](json-stores-1826831b.svg)

Restricting the change to CODE-CHAR producers restored all 71 names
and sizes. The narrowed build took **3.967 s** versus **3.971 s**
for fa919ef8. The difference is too small to claim a win.
The [timings](json-stores-1826831b.csv) exclude 20 warmups per process.
Both EGCL builds retained 44 JSON T2 entries through each comparison.
Measurements ran on CPU 4. The first two groups used all six orders
of three processes. The last alternated the two EGCL builds for six
rounds. Requests within a group shared processes. The last group did
not include SBCL, so it provides no new SBCL ratio.

The narrowed build retained the same installed UTF-8 decoder instructions
as 997e006f after accounting for relocated references. The [Babel
flamegraphs](babel-flames-997e006f.svg) compare separate user CPU profiles
of ten requests after 12 warmups. Widths show relative sample shares
within each profile. UTF-8 decoding accounted for 179 of 1,051 samples
before direct writes and 153 of 935 afterward.

## Direct character writes

In the [installed UTF-8 decoder](babel-scalar-store.txt), the ASCII path
now jumps from 6437 to 4321, past Unicode validation. The input is
already a byte and fits in a Unicode scalar. The other 21 jumps enter
at 430f and still check the value. The write checks the destination
type, mutability and index, then writes the scalar directly. Code that
uses the Lisp character or the result of the assignment keeps the
ordinary operations.

| One interior ASCII character | Instructions | Frame accesses | Branches |
| --- | ---: | ---: | ---: |
| [EGCL before loop arithmetic](babel-loop-ee143672.txt) | 118 | 29 | 33 |
| [EGCL before direct writes](babel-guards.txt) | 102 | 22 | 27 |
| EGCL with direct writes | 85 | 1 | 27 |
| SBCL | 20 | 2 | 4 |

![Alternating warmed Babel, UTF-8 decoder and gzip timings](babel-scalar-store.svg)

Compared with fa919ef8, 997e006f improved the whole Babel request
in five of six groups. The median paired reduction was **2.35%**
(95% bootstrap interval from a 2.73% slowdown to an 11.95% improvement).
The full request still took **3.09×** as long as SBCL. Isolated UTF-8
decoding improved in five of six groups. The paired reduction was
**1.93%** (95% bootstrap interval 0.18–4.07%). It still took **4.43×**
as long as SBCL. Gzip took
1.90% longer in one pair. These elapsed results are too variable
to establish a whole-application speedup or a gzip regression.

[Raw timings](babel-scalar-store.csv) are elapsed seconds on CPU 4 of a
shared x86-64 Linux host. Each Babel comparison used all six orders of
three fresh processes. Sixteen untimed round trips warmed each process.
The isolated decoder also had three practice requests on prepared input.
Each EGCL process retained the same eight T2 conversion functions through
measurement. Requests alternated in forward and reverse order for ten
rounds of the full benchmark or sixteen rounds of the isolated test.
Gzip alternated twenty requests after 100 warmups per build, with stable
Chipz and Salza2 T2 code. Bars show medians of process medians. Intervals
resample the six paired percentage changes 10,000 times.

## Guarded loop arithmetic

The x86-64 compiler checks declared fixnum arguments at loop helper
entry. When both operands are then known fixnums, an addition or
subtraction can exit on overflow and pass a fixnum to the next
iteration. This removed repeated tag checks on both decoder indexes.

![Warm Babel and gzip request times](babel-guards.svg)

Babel improved in **all six groups** compared with edb29d96.
The median paired reduction was **6.62%** (95% percentile bootstrap
interval 3.36–10.92%, resampling six groups 10,000 times). The ratio
of EGCL to SBCL medians after the change was **3.29×** alternating
and **3.67×** consecutive. SBCL took 58.48 ms in the consecutive run,
up from 34.78 ms in the earlier report. The shared host varies enough
that ratios across dates are unreliable. Gzip was 0.39% slower in one
pair, too little evidence to establish a regression or a win.

The [new ASCII loop](babel-guards.txt) took 102 instructions, down
from 118. Frame references fell from 29 to 22 and branches from 33
to 27. SBCL still took 20 instructions. In the EGCL decoder, 22 jumps
converge at offset 3e35. The ASCII route reaches the same Unicode
validation and character packing as the multibyte routes.

[Elapsed samples](babel-guards.csv) cover two warmed Babel protocols.
Both ran 12 checks, paused 250 ms, crossed a REPL boundary and verified
the same eight T2 converter entries throughout each measured process.
The alternating run rotated through all six launch orders, reversing
request order each round for ten requests per process on CPU 4.
The consecutive run used CPUs 2–3, four fresh pairs alternating launch
order, five full requests per process and three isolated requests per
phase. UTF-8 decoding took 66.16 ms versus 12.61 ms for SBCL. Gzip
alternated 20 requests per process on CPU 4 after 100 warmups each
and verified stable Chipz and Salza2 T2 entries. Bars show medians
of process medians in milliseconds on shared x86-64 Linux.

## One UTF-8 loop iteration

For one ASCII character inside the warmed UTF-8 decoder, EGCL
executed **118 instructions and SBCL executed 20**. The
[side-by-side loop assembly](babel-loop-ee143672.txt) follows
each implementation from one iteration to the next, including the
output write. EGCL made 29 frame accesses and took or passed 33
branches. SBCL made two frame accesses and encountered four branches.
Neither called a helper on this path.

EGCL saves the index, reloads it for the loop test, adds zero,
checks the byte buffer layout, then checks the destination string
and character before storing. SBCL keeps both indexes in registers
and uses the zero-extended ASCII byte directly for the write.
Other code points follow different paths.

[Whole-request hardware counters](babel-counters-ee143672.csv)
on CPU 4 include the full mixed-script text, UTF-8 and UTF-16LE,
both directions, setup of the text and result checks. EGCL at
ee143672 retired 3.54 billion instructions against SBCL’s 718
million in the first request. Loads were 730 million versus 91
million and stores 414 million versus 19 million. These counts
include all memory operands, so the frame counts above cannot be
extrapolated to the whole request. The second request measured
branches and calls. The third repeated the first event group.
Only the application thread in user mode was counted. Both Lisps
ran 12 checked warmups with the eight EGCL converters in T2
throughout measurement.

### A redundant test with little elapsed cost

A trial made the compiler recognize a constant mask on either
side of LOGAND. This removed the integer test at the ASCII
comparison, but some saves moved later in the loop. Across
[six alternating process pairs](babel-mask-ee143672.csv), the
medians were 226.54 ms and 226.44 ms. Three pairs improved.
The median paired reduction was 0.13% (95% bootstrap interval
−1.08% to 1.80%) using the alternating protocol below. We left
this change out.

## Keeping byte ranges through branches

**Babel took 11.4% less time across six paired launches.** All six
improved when alternating requests on one CPU. EGCL still executed
about five times as many instructions as SBCL per checked request.

![Warmed Babel and gzip elapsed times](babel-pairs-e9c46eee.svg)

[Raw request times](babel-pairs-e9c46eee.csv) compare the 6e5ed70f
bundle with the compiler changes in e9c46eee, before integrating
the concurrent changes to x64 call arguments. On shared Linux x86-64,
both builds ran 12 checked Babel warmups, paused for 250 ms and
crossed a REPL boundary. All eight T2 converters stayed unchanged
through timing. Each pair reversed launch order from the last pair.

* **Alternating requests** used CPU 4 for both application threads,
  alternating which ran first for ten rounds per pair. Medians were
  259.06 and 229.34 ms. The median paired reduction was 11.45%
  (95% bootstrap interval 10.43–15.70%).
* **Separate launches** on CPUs 2–3 measured five requests each.
  Four of six improved. Median paired reduction was 9.14% (−1.70%
  to 19.65%). Both intervals resample process pairs 10,000 times
  with seed 5066 after taking each process median.
* **Gzip** ran 100 checks per build before timing. All 115 T2
  entries in Chipz and Salza2 were stable. Twenty alternating
  requests on CPU 4 took 379.56 and 345.15 ms at the median.
  One process pair is too little evidence for a general speedup.
  We excluded earlier runs with promotions during measurement.

### What the compiler learned

T1 now records array layouts in local loops. A guarded byte load
gives T2 a range of 0–255. A proven successful type test returning
a literal symbol keeps that range across the join. When both inputs
are proven fixnums, ordinary numeric comparisons can use registers.

The [UTF-8 byte path](babel-byte-e9c46eee.txt) fell from 54 to 35
instructions versus eight in SBCL. The remaining code still masks
the byte, spills values and checks tags at the ASCII comparison.
Separate application-thread counter captures recorded 4.124 billion
instructions before, 3.571 billion after and 718 million in SBCL.
These counts describe work per request. The SBCL timing below
came from a different run.

## Babel after automatic T2 promotion

**EGCL took 229.53 ms and SBCL 34.78 ms for the checked round trip.**
That leaves a 6.60× gap after all eight hot conversion functions
reached T2. UTF-8 decoding showed the largest isolated gap, 76.78 ms.

![Warmed Babel speed and conversion phases](babel-warm-6e5ed70f.svg)

[Elapsed requests](babel-warm-6e5ed70f.csv) ran on a shared x86-64
Linux host using CPUs 2–3. Four pairs of fresh processes alternated
which Lisp ran first. Both Lisps skipped startup files and ran 12
untimed checks followed by a 250 ms pause and a REPL boundary.
Each EGCL map showed the same eight T2 conversion entries before and
after measurement within that process. This applies to the converters.
Outer Lisp wrappers still ran in T1.

Each full request builds the mixed-script text and checks ten
round trips per encoding. Separate phases reuse prepared inputs,
perform ten conversions and check encoded length or decoded text.
The four phases rotated, with an additional untimed pass before
recording them. Phase medians need not sum to the full median.
The machine was busy, and timings varied across launches.

### Why the UTF-8 byte load costs more

A separate profile sampled the application thread during ten
warmed requests on CPU 4. EGCL spent 774 of 1,285 samples under
`OCTETS-TO-STRING` and 468 under `STRING-TO-OCTETS`. The eight
T2 converters accounted for 1,160 samples by themselves.

In the [installed UTF-8 decoder assembly](babel-byte-6e5ed70f.txt),
the path from the byte access through the ASCII test takes 54
instructions in EGCL and eight in SBCL. EGCL dispatches on array
layout, checks the index, tags the byte and tests the result again
before masking it. SBCL checks bounds and zero-extends the byte
directly. Both test the ASCII threshold. These are path counts
with different starting registers and earlier guards. They do
not measure the speedup available from any one change.

The earlier [full suite](#full-suite-at-fe28f929) used a
different warmup policy. Use the warmed chart above for Babel.

## Symbol reads across fresh processes

**A larger cache reduced instructions without a reliable elapsed
win.** CL-JSON finished faster in three of six pairs. Median paired
time rose 1.3%. CL-PPCRE improved in five pairs and Babel in four.
All three intervals include zero. We kept the 32-slot runtime.

![Elapsed times for two symbol read cache sizes](reads-wall-6e5ed70f.svg)

The [elapsed comparison](reads-wall-6e5ed70f.csv) used CPU 4 with
local builds stopped. After request zero, one process per version
ran in all six orders. The 95% intervals resample pairs 10,000 times
with seed 302 per workload. The unchanged 6e5ed70f build took
3.465 seconds against SBCL's 1.450, or **2.39× SBCL**. That leaves
565 ms to reach twice SBCL and 2.015 seconds to reach parity.

### Where the extra work runs

In [DECODE-JSON-STRING](reads-6e5ed70f.txt), SBCL reads an offset
from the symbol, indexes the thread and selects the global value
if needed. EGCL checks whether a symbol could have become a keyword,
masks the address to select one of 32 slots and checks the stored
identity. A mismatch leads to a call. The private 128-slot build
kept these checks and gave symbols more slots to choose from.

[Four fresh pairs](reads-fresh-6e5ed70f.csv) alternated CPUs 2 and 4
on shared x86-64 Linux. The first request warmed each process. Each
build ran first once in requests 2 and 3. The median of the four
pair means fell 1.15% for instructions and 1.18% for cycles. Both
fell in all eight comparisons.

[Separate profiles](reads-profile-6e5ed70f.csv) used four launches
per build on CPU 4. The range of instruction counts on request 2,
divided by the minimum, fell from 0.62% to 0.04%. On request 3,
sampling every 200,003 retired user instructions, the pooled share
in T2 `%RESIDENT-VALUE` fell from 1.08% to 0.45%. These samples
measure instructions, not calls or exact cache misses. The four
launches per build give limited evidence about long-term variation.

## Reusing list tests in T2

**A smaller function did not produce a clear application win.**
On the successful edge of a list or cons test, the candidate reused
the tag check for the same value. That removed the second check at
0x99–0xa1 in the [installed lookup loop](across-58bcfb86.txt).
On 6e5ed70f the T2 body shrank from 596 to 554 bytes. The continuing
miss path took 25 instructions instead of 28, against 13 in SBCL.
T1 stayed at 742 bytes. We set the candidate aside.

| Workload | Paired instructions | Paired cycles |
|---|---:|---:|
| CL-JSON | +1.48% | +2.30% |
| CL-PPCRE | 0.00% | −0.33% |
| Babel | 0.00% | +0.59% |

[Main-thread counters](list-proof-6e5ed70f.csv) use one process
per build and workload on CPU 2. Requests 2–7 covered all six orders
after warmup. CL-JSON used more instructions in all six pairs, even
on requests 2–4 when the sets of promoted functions matched.

Repeated requests within one process can hide differences between
launches. In a [fresh control](list-control-6e5ed70f.csv), two copies
of the **same baseline binary** differed by 1.34% and 1.14% in
instructions on requests 2 and 3. The candidate fell between them
both times. Those two requests cannot establish a speed change.
The [matched elapsed baseline](#elapsed-test-of-loop-across) remains
2.44× SBCL.

## Elapsed test of LOOP ACROSS

**We kept the original loop.** Saving the length once and moving
the increment to the end [cut instructions](#assembly-comparison-for-cl-json-character-output),
but only two of six CL-JSON requests finished faster. The median
paired time rose 4.6%. CL-PPCRE improved in five pairs and Babel
in three. All three intervals include zero.

![Elapsed comparison of the shorter loop](across-wall-6e5ed70f.svg)

The unchanged 6e5ed70f build took **2.44× SBCL** on CL-JSON.
Its 3.379 seconds left 605 ms to reach twice SBCL and 1.992 seconds
to reach parity. The private loop build took 2.54× SBCL.

The [checked requests](across-wall-6e5ed70f.csv) ran on CPU 4
with local builds stopped. Each workload ran once to warm up,
then in all six orders. The host was shared. Intervals resample
the six paired changes 10,000 times with seed 302 per workload.
The bars show independent medians, which can move in a different
direction from the median of the paired changes.

## Collection repeat with local builds stopped

**CL-JSON improved in all six pairs.** The median paired reduction
was 11.8%, close to the [earlier 12.0%](#paired-collection-thresholds-at-5f477a24).
Median time fell from 3.897 to 3.437 seconds against SBCL's 1.403.
That leaves EGCL at **2.45× SBCL**, 631 ms above twice SBCL and
2.034 seconds short of parity. CL-PPCRE improved in four pairs,
but the interval includes a slowdown.

![Paired elapsed times on CPU 4](nursery-repeat-5f477a24.svg)

The [repeat](nursery-repeat-5f477a24.csv) used the same binaries,
one warmup and all six orders on CPU 4. Local builds stopped for
the run. Other users still shared the host. The intervals resample
paired changes 10,000 times with seed 302.

## Assembly comparison for CL-JSON character output

**The shortest loop lost on CL-JSON cycles.** Saving the length once
and moving the index increment to the end cut user cycles by 0.68%
in the median pair. Adding type declarations for the two generated
counters increased cycles by 0.93% relative to the original. The
[installed assembly side by side](across-58bcfb86.txt) shows how
these paths differ from SBCL.

![Paired changes in application cycles](across-58bcfb86.svg)

### Following one character

In `WRITE-JSON-CHARS`, SBCL loads the string length at offset 0x53,
before the loop. The increment at 0x80 and the three instructions
at 0x1ae–0x1b6 advance and test the index. EGCL expands `LOOP FOR
... ACROSS` with the length calculation inside the loop. On each
iteration it checks for a list, handles multiple vector layouts and
tests the numeric types of the index and limit.

| EGCL build | T1 bytes | T2 bytes | Instructions on the selected T2 path | CL-JSON instructions | CL-JSON cycles |
|---|---:|---:|---:|---:|---:|
| 58bcfb86 | 3,585 | 2,939 | 60 | reference | reference |
| Saved limit and increment at end | 3,583 | 2,872 | 20 | −1.14% | −0.68% |
| Also declare private counters as fixnums | 4,090 | 2,905 | 11 | −1.19% | +0.93% |

The path follows one continuing iteration over a simple string with
no pending poll. It includes the poll check and nearby copies. These
are counts along a chosen path through the installed code. SBCL
schedules the increment earlier, so its four instructions describe
only the increment and test. Both implementations still fetch and
escape the character separately.

With typed counters, T2 compares two registers directly. It also
saves both values to the frame and reloads them after calls. The
larger T1 body and the extra register moves are possible costs.
These runs do not isolate the reason for the cycle increase.

[Raw counters](across-58bcfb86.csv) use `before`, `step` and `after`
for the three rows in order. On a shared Linux x86-64 machine, one
low-priority process ran a checked request at a time. After one
warmup per build, requests 2–7 covered all six orders on CPU 2.
The simpler change used fewer cycles on every CL-JSON and CL-PPCRE
pair. CL-PPCRE paired cycles fell 1.55% with the saved limit and
3.18% with typed counters. Babel instruction counts were flat.
The chart shows application-thread user cycles. The [elapsed repeat](#collection-repeat-with-local-builds-stopped)
measures the collection change separately.

### How widely the extra operations recur

In a second [matched loop](across-58bcfb86.txt), an unsuccessful
`RASSOC-EQ` search step on a non-NIL pair took 28 instructions in
EGCL and 13 in SBCL. T2 checked the list tag again before reading
the CDR despite the preceding CONSP test. It also polled and wrote
two frame slots. SBCL kept the traversal in registers.

In the [instruction audit](#cl-json-instruction-audit-at-976beac7),
1,154 EGCL samples on loads immediately followed a store to the same
frame slot in the listing. Of those, 782 loaded into the same
register. SBCL had two adjacent reload samples and neither used the
same register. The EGCL sites spanned 123 names but accounted for
only 1.94% of all retired instruction samples. Branches can enter at
the load, and recovery can require the stored value. Adjacency alone
does not prove that a move can be removed.

## Paired collection thresholds at 5f477a24

**CL-JSON improved in all 12 warm pairs.** The median paired gain
was 12.0%. Median elapsed time went from 3.820 to 3.321 seconds
against 1.395 seconds for SBCL. That leaves EGCL at **2.38× SBCL**,
530 ms above twice SBCL and 1.925 seconds short of parity.

![Elapsed times and paired changes](nursery-wall-5f477a24.svg)

CL-PPCRE improved in nine of twelve pairs, with little change on
CPU 4 and a larger gain on CPU 0. The pooled 4.0% improvement has
a wide interval. Babel's paired time rose 0.9% and gzip's fell
0.6%. Both intervals include zero. Initial CL-JSON requests took
5.099 and 4.126 seconds before, 4.049 and 4.103 seconds after.
Two observations per build give little precision at startup.

The [elapsed runs](nursery-wall-5f477a24.csv) rotated all six
orders of main, candidate and SBCL after one initial checked
request per process. We used CPUs 0–1 and 4–5 for setup, then
pinned the application to the first CPU in each pair. Gzip ran
three rotations on CPU 4 only. The shared host also ran other
checks. Intervals resample pairs 10,000 times with seed 319.
The median of paired changes can differ from the ratio of medians.

[Independent main-thread counters](nursery-counters-5f477a24.csv)
on CPU 2 confirm less work. For checked requests 7–12 the paired
median reduction was 9.5% for both cycles and retired instructions
on CL-JSON. CL-PPCRE used 2.9% fewer cycles and 2.2% fewer instructions.
Both counters fell in every pair on both applications. This build
predates the separate T1 script compiler repair.

| CL-JSON per request | Before | After | SBCL 2.6.11 |
|---|---:|---:|---:|
| User cycles, billions | 9.06 | 8.20 | 2.66 |
| Retired instructions, billions | 30.23 | 27.28 | 8.84 |

### Why both thresholds matter

![Collection threshold comparisons](nursery-screen-976beac7.svg)

The [earlier matched profiles](#cl-json-instruction-audit-at-976beac7)
put 490 ms of the gap in collection. Either allocation space can
trigger a collection of both. Raising only one threshold still lets
the other interrupt the same burst of allocations. In the separate
limits trial, increasing both cut median GC time from 570 to 214 ms.
Neither change on its own had a clear benefit.

The [diagnostic runs](nursery-screen-976beac7.csv) used private builds
at 976beac7. The first and last comparisons rotated four settings
over eight warm requests on CPU 4 for JSON and CPU 2 for the other
applications. The middle comparison used all six orders with SBCL
on CPU 0. Request zero is recorded separately in each run. Factors
refer to the original cons and variable-sized object thresholds.
The compiler and resident REPL use the larger pair only when the
requested nursery reservations fit within a tenth of the heap limit.
Small and unknown limits keep the original settings.

## CL-JSON instruction audit at 976beac7

**EGCL retired 29.69 billion instructions per round trip. SBCL retired
8.84 billion.** Both averaged about 3.3 instructions per cycle. The
largest identified differences were explicit stack moves and runtime
support for dynamic bindings and control flow. Neither difference
directly measures the time a compiler change would save.

![CL-JSON retired instructions across all callers](audit-976beac7.svg)

| Build | Elapsed | User cycles | Instructions | T2 map entries |
|---|---:|---:|---:|---:|
| T1 only | 4.828 s | 10.95 B | 34.73 B | 0 |
| Default EGCL | 3.650 s | 8.75 B | 29.69 B | 71 |
| Broader promotion | 3.945 s | 9.23 B | 29.80 B | 103 |
| SBCL 2.6.11 | 1.434 s | 2.64 B | 8.84 B | — |

These [main-thread counters](audit-counters-976beac7.csv) and elapsed
medians cover checked requests 12–14 in a single process per build,
in order of default, SBCL, broader promotion and T1. Default EGCL took
2.55× SBCL's time, about 0.78 s above the 2× target. All builds skipped
startup files. The host was shared. We used CPUs 4–5 for setup and
pinned the application thread to CPU 4 for the counters.

The broader build retained sequence and stream functions of up to
256 Core operations. It cut estimated stack moves from 4.04 to 3.71
billion but did not cut total instructions. Across six [unprofiled
pairs](audit-wall-976beac7.csv) rotating all three orders and their
reverses after request zero, the paired change was −3.75% for JSON
(95% interval −9.55 to +1.84%) and −1.51% for CL-PPCRE (−6.25 to
+5.94%). Intervals resample paired changes 10,000 times with seed
302. These earlier requests and the later counter runs measure
different stages of promotion. We kept the default policy.

![Warm call stacks and phase gaps](flame-warm-976beac7.svg)

The [phase comparison](flame-warm-976beac7.csv) shows 1.080 s excess
in decoding, 1.014 s in encoding and 0.490 s in collection. The
[20 hottest functions](audit-hot-976beac7.csv) by self time cover 704
of 1,845 EGCL samples (38.2%). They account for 37.2% of the separate
retired instruction samples. The rest of the request matters.

| Installed caller | EGCL T2 bytes / calls | SBCL bytes / calls |
|---|---:|---:|
| ENCODE-OBJECT-MEMBER | 1,203 / 12 | 394 / 6 |
| ENCODE-JSON-ALIST | 2,223 / 38 | 910 / 11 |
| ENCODE-JSON-LIST-GUESSING-ENCODER | 4,513 / 71 | 1,344 / 9 |
| DECODE-JSON-STRING | 5,619 / 50 | 2,076 / 21 |

Static calls include cold exits. In EGCL the object member entry
reserves 96 bytes and writes argument counts to two stack slots.
The list encoder invokes the runtime for bindings and recovery.
SBCL updates the thread's binding stack in generated code. In the
EGCL profile, the control helper alone took 248 ms, including 75 ms
directly under the guessing encoder and 43 ms under the alist encoder.

### Interpreting the instruction gap

The [breakdown](audit-causes-976beac7.csv) assigns each sample once.
A separate request 15 sampled every 500,009 retired user instructions
with perf on the application thread. We scaled the 59,368 EGCL and
17,588 SBCL samples by measured counter medians. Native functions
are grouped by symbol. For generated code, objdump decoded installed
bytes starting at function entries. Sixteen SBCL samples fell between
decoded boundaries. CPU estimates use the independent request 12
profiles above (1,845 and 582 samples at a requested 997 Hz). The
asterisk marks the frame-pointer EGCL build with the vector changes
before #1511. Counters use the integrated build. CPU samples can
land after a stall, so individual instruction timings are approximate.

* **Stack traffic.** Explicit MOV and VMOV instructions referencing
  RBP or RSP account for 3.37 billion excess instructions. T1 supplied
  4,724 of EGCL's 8,069 stack samples. The rest came from T2. This
  includes argument homes, live GC roots and spills. Eliminating a
  quarter of the 689 ms sampled excess would be worth roughly 172 ms
  if time scaled proportionally. The broader trial shows why that
  assumption needs testing.
* **Control and bindings.** EGCL spent 433 ms in the named helpers.
  Saving 7–23% there would mean 30–100 ms. Check the frequent paths
  for work shared with uncommon operations. SBCL's inline costs are
  distributed among other rows. A zero in this row means no matching
  helper samples.
* **Checks, calls and arguments.** Comparisons include type tests and
  loop conditions. Calls and frames include pushes, pops and returns.
  Packet helpers include rest arguments, keywords and multiple values.
  Arithmetic helpers exclude inline arithmetic. The samples cannot
  reliably divide these costs further or establish recoverable time.
* **Allocation and GC.** A separate [creation-site probe](audit-sites-976beac7.csv)
  sampled every 2,039th variable-sized object placement in request 12.
  It excludes conses and paths bypassing the two placement routines.
  Opening buffered streams accounted for 1,673 of 5,340 JSON samples.
  The decoder's stream accumulator contributed 780 of those, and
  encoding keys and other values to strings contributed 410. CL-PPCRE
  showed a different pattern, with sequence allocation leading at
  193 of 656 samples. A stream passed to user code may escape. Only
  eliminate temporary objects where identity and lifetime permit it.
  The native GC row excludes shared helpers and library copies that
  the full stack profile includes under collection.

The 4.09 billion excess instructions in other native code are still
unattributed by cause. Neither the counts nor the sensitivity estimates
establish a 10% end-to-end win. Test changes separately and compare
unprofiled elapsed time against the predictions.


## Faster gzip round trips with direct array reads and bulk copies

After warmup, gzip round trips fell from **488 to 415 ms**. The paired
reduction was **15.0%** (95% interval 14.6–15.4%). SBCL took 85 ms,
leaving a 4.88× gap. The two CPU batches measured 14.6% and 15.7%
savings independently.

![Gzip profiles before and after the vector changes, with SBCL](vector-profile.svg)

The [profiles](vector-profile.csv) cover ten checked requests after
eleven warmups on CPUs 4–5. EGCL used frame pointers. Main-thread
user CPU fell from 480 to 434 ms per request. Two changes account for
most of the difference.

* **REPLACE and SUBSEQ** fell from 42.7 to 2.0 ms. SBCL copies whole
  words in its byte-vector routine. EGCL used to loop over individual
  bytes. Flat octet vectors now use the existing bounded copy primitive
  in blocks of up to 4,096 bytes, walking backwards for rightward
  overlap. Other layouts retain the general fallback.
* **Calls to AREF** fell from 18.8 ms to zero sampled time. Returning
  a single array element could invoke the variable-argument entry
  point. The compiler now emits the same checked read as in other
  expressions. Chipz's N-LENGTH-EXTRA-BITS grew from 158 to 608 bytes
  in T2 because it handles several layouts inline. SBCL uses 63 bytes
  with a bounds check and a single 16-bit load.

These two sampled paths shrank by about 60 ms. Other work offset about
14 ms of that saving. Zero samples cannot rule out short calls or work
inlined into callers. The inflate state machine still took 182 ms vs
22 ms on SBCL. It includes the array reads.

| Change | Warm gzip elapsed change | 95% interval | Instructions |
|---|---:|---:|---:|
| Direct reads | −4.1% | −5.2 to −1.0% | −3.4% |
| Bulk copies | −7.8% | −12.8 to −4.9% | −12.6% |
| Both | −12.2% | −14.5 to −8.4% | −16.1% |

The table uses requests 1–18 after request zero on CPU 0 and, except
for the copy-only run, CPU 4. The headline uses requests 31–60 in
two longer runs on CPUs 2 and 4. The [elapsed samples](vector-elapsed.csv)
rotate all six orders of fe28f929, the experimental build and SBCL
on shared Linux x86-64 with startup files disabled. These measurements
preceded the separate ocicl fixes in #1511. Intervals resample paired
ratios 10,000 times with seed 302. Adjacent requests share a process.
[Instruction counts](vector-counters.csv) come from separate main-thread
runs on CPU 2, requests 7–12.

Independent timings were inconclusive. With both changes, six warm
pairs each gave CL-JSON +3.2% (−4.6 to +7.4%), CL-PPCRE +0.6%
(−2.3 to +6.8%) and Babel −0.7% (−14.7 to +10.4%). CL-JSON took
3.624 s vs 1.358 s on SBCL, still 2.67×. Four [fresh-process pairs](vector-controls.csv)
on CPUs 0–1 gave startup +1.1%, compiling Alexandria −0.6% and
CL-JSON +1.7%. All three changed direction between pairs.

## Full suite at fe28f929

![Elapsed time across 16 workloads](comparison-fe28f929.svg)

EGCL led on six of 16 workloads, down from eight in the previous suite.
CL-JSON took 4.873 s vs 1.237 s (3.94×), up from 3.878 s vs 1.237 s.
The largest ratios were REPL startup (41.2×) and the warm float
recurrence (7.2×). The separate matched comparison below uses more
CL-JSON runs and randomizes the order of the three builds.

The [medians](comparison-fe28f929.tsv) use three fresh processes for each
implementation and workload on CPUs 2–3. Both skipped startup files.
The suite resumed after an interruption during SBCL compilation,
keeping 70 completed observations and collecting the remaining 26.
The [96 measurements](suite-fe28f929.csv) came from a shared Linux
x86-64 host with other work running on separate cores. Differences
between suite runs alone cannot establish an effect of T2 scheduling.

## CL-JSON at fe28f929

In [eight separate matched blocks](paired-fe28f929.csv), median elapsed
time fell from **16.715 s at eeef5066 to 4.102 s**, a 75.5% reduction.
SBCL took 1.391 s. EGCL still takes **2.95×** as long and needs to
save 1.32 s to reach 2×. The median paired reduction was 75.6%
(95% bootstrap interval 68.7–77.1%, 10,000 resamples, seed 5066).
Four blocks ran on CPUs 0–1 and four on CPUs 4–5. Each batch restarted
the seeded order. All three builds skipped startup files.

![CL-JSON flamegraphs and main-thread CPU differences](flame-warm-fe28f929.svg)

Decoding cost 1.090 s more than on SBCL, encoding 1.081 s more
and garbage collection 0.470 s more. Within encoding, writing object
members accounted for 479 ms of the gap plus another 245 ms converting
their keys to strings. The [CPU breakdown](flame-warm-fe28f929.csv)
counts collection separately. Parent frames in the flamegraphs include
their children.

Each profile covers request 12 after eleven checked warmups on CPUs
4–5. EGCL used frame pointers and automatic promotion. SBCL was 2.6.11.
We requested 997 Hz with perf and weighted the 1,847 EGCL and 611 SBCL
samples by main-thread user CPU (3.82 and 1.14 s respectively). Five
EGCL and 13 SBCL leaves were unresolved. Different call structures
and inlining affect attribution.

## Earlier T2 compilation at fe28f929

![Gzip round-trip time during warmup and after 30 requests](loop-rank.svg)

**The gain is in warmup.** EGCL used to count each function entry
as 16 loop iterations when deciding which eligible function to compile
next. Both now count equally. The thresholds for eligibility are
unchanged. In a diagnostic run, Chipz and Salza2 checksum loops and
the Salza2 chain update first appeared in T2 after requests 15, 16 and
17. With equal weighting they appeared after requests 2, 5 and 6 in
both counter runs.

The first 18 warm gzip round trips took **7.32% less time** (95% paired
interval 4.53–10.46% saved). A second series measured 6.82% less time
(3.63–8.51%). By requests 31–60, the difference was inconclusive
(−0.36%, interval −0.81% to +0.35%). Both policies took about 493 ms
at that point. SBCL took 86 ms, leaving a 5.76× gap.

The [timing samples](loop-rank-elapsed.csv) include request zero and
all six permutations of the previous build, the candidate and SBCL.
Each process ran on a shared Linux x86-64 host with startup files
disabled. The wall0 and wall4 batches ran on CPUs 0 and 4, respectively.
The chart shows the separate extended0 and extended4 batches on those
same CPUs. On CPU 6, a different core type, the first 18 warm requests
changed by −8.13% (−17.48% to +3.75%). First requests changed direction
between batches. Intervals resample within-request time ratios 10,000
times with seed 302. Consecutive requests share a process.

| Workload | Paired elapsed change | 95% interval | User cycles | Instructions |
|---|---:|---:|---:|---:|
| Gzip round trip | −7.32% | −10.46% to −4.53% | −10.96% | −15.53% |
| CL-JSON | −2.76% | −7.02% to +4.10% | −1.56% | +0.47% |
| CL-PPCRE | −2.37% | −12.81% to +0.63% | −2.56% | −0.51% |
| Babel | +8.34% | −7.13% to +21.12% | −0.85% | +0.00% |

The independent elapsed results are inconclusive. Warm CL-JSON took
3.571 s vs 1.387 s for SBCL (2.57×), leaving 0.80 s to save to reach
2×. The table uses the first 18 warm requests per CPU for gzip and
the first six for the other workloads. CL-JSON used both CPUs, Babel
CPU 0 and CL-PPCRE CPU 4. Separate [main-thread counters](loop-rank-counters.csv)
cover requests 7–12 on CPU 2, with two batches for gzip.

![Matched gzip call stacks and CPU differences for loop scheduling](loop-rank-profile.svg)

The [profile comparison](loop-rank-profile.csv) covers ten checked
round trips after eleven warmups on CPUs 4–5. Main-thread user CPU
fell from 568 to 480 ms per round trip. Disabling automatic promotion
on the previous build took 1,107 ms. SBCL took 71 and 69 ms alongside
the two builds. EGCL used native frame pointers for these profiles.
The previous Salza2 checksum loop ran in T1 with 60 static call sites
in 8,907 bytes. Its T2 body had 48 in 5,779 bytes. SBCL used shifts
and XOR instructions in a 360-byte body with no calls. Counts include
cold paths. The largest remaining subtree was the Chipz inflate state
machine, at 200 ms vs 16 ms on SBCL.


## Earlier results

Historical reports retain their original charts and data.

## CL-JSON profiles at 5a79e126

![Matched EGCL and SBCL flamegraphs with CPU gaps by call path](flame-warm-5a79e126.svg)

The largest single difference within encoding was **469 ms** under
`ENCODE-OBJECT-MEMBER` outside the nested key-string conversion.
That includes encoding the value and writing the member. The nested
`ENCODE-JSON-TO-STRING` path for keys added another 277 ms. Together
they explain about two thirds of the 1.106 s encoding gap.

Decoding added 1.142 s, spread across object keys (292 ms), number
parsing (278 ms), string reading (239 ms), token reading (204 ms)
and other work (129 ms). Collection added 394 ms across the request.
The [phase totals](flame-warm-5a79e126.csv) separate collection from
its callers. Rows below a parent partition its time. In the flamegraphs
each frame includes its children, including collection.

These are samples of one checked request per implementation on a shared
Linux x86-64 host. Both skipped startup files and ran eleven checked
requests before recording the twelfth on CPUs 4–5. EGCL used the
08f59c65 runtime with native frame pointers and automatic promotion.
SBCL was 2.6.11. We requested 997 Hz with perf on the main thread,
weighted the 1,743 and 451 samples by their respective user CPU totals
(3.57 and 0.87 s), and found seven unresolved leaves in each profile.
Inlining and different call structures affect the attribution. Use the
[paired timing results](#rechecking-the-original-cl-json-milestone)
below for the comparison with the original baseline.

## Full suite at 08f59c65

![Elapsed time with both implementations skipping startup files](comparison-no-init-08f59c65.svg)

EGCL finished ahead on eight of 16 workloads in this run. CL-JSON
took 3.878 vs 1.237 s (3.14×). The widest time ratios were REPL
startup (21.1×) and compression (12.5×).

We reran all 48 EGCL samples with system and user startup files disabled.
SBCL already skipped both, so the [96 samples](suite-no-init-08f59c65.csv)
include the same 48 SBCL observations as the previous suite. The
[medians](comparison-no-init-08f59c65.tsv) use three fresh processes per workload on
CPUs 2–3. Several short tests moved sharply in this separate run.
The host was shared. The change from five to eight wins cannot be
attributed to the startup flags alone.

### Isolating the cost of initialization

![Startup across all four modes](startup-08f59c65.svg)

The [startup control](startup-08f59c65.csv) rotates all 24 orders of
four modes on CPUs 2–3. With the same EGCL binary, skipping startup
files saved 19.7% of elapsed time on the median paired comparison.
Suppressing the banner alone had little
effect. Even with matching settings, EGCL took 25.4× SBCL's time
on separate medians in this larger control.

For [warm requests](startup-warm-08f59c65.csv), before and after
use that same EGCL binary with default and isolated startup respectively.
After request zero, we ran all six orders with SBCL on each of CPUs
0 and 4. None of the 12-pair timing intervals excluded zero. CL-JSON
took 3.908 s vs 1.410 s on SBCL (2.77×), leaving 1.09 s to save to
reach 2×. The paired changes were +1.47% for CL-JSON, −0.52% for
compression and −0.66% for Babel.

### Rechecking the original CL-JSON milestone

The median fell from 16.826 s at eeef5066 to 3.941 s at 08f59c65,
a **76.6% reduction**. The median paired reduction was 76.85% (95%
interval 75.97–76.97%). SBCL took 1.246 s. EGCL is at 3.16× SBCL and
needs to save 1.45 s to reach 2×.

[Seven complete blocks](paired-no-init-08f59c65.csv) used one CPU pair
per block on this shared Linux x86-64 host. One block ran on CPUs 0–1,
three on 2–3 and three on 4–5. Each batch restarted the seeded order.
A [partial block](paired-no-init-partial-08f59c65.csv) on CPUs 0–1
stopped after the candidate measurement and is excluded. All three
engines skipped startup files and used the same CL-JSON test with
its original ID checksum. Separate medians and paired ratios summarize
different quantities. The interval resamples paired ratios 10,000 times
with seed 5066.

| Build | SHA-256 of the executable |
|---|---|
| eeef5066 | `a36113f5dca0f90ce104d794245e1cda0e0c7cf157e3207465483563ced79f90` |
| 08f59c65 | `17c630667105b71213a57dd3a49022f8d437aa8761d2ad60c6f216f80454432f` |

Earlier comparisons below used default EGCL startup unless indicated
otherwise. SBCL already skipped both startup files.

## Full suite at 08f59c65

![Elapsed time and memory on 16 workloads](comparison-08f59c65.svg)

EGCL led on five workloads, including Ironclad compilation (20.86 vs
63.96 s). It used more peak and idle memory across all 16. CL-JSON
retained 362 MiB vs 35 MiB. A fresh process took **4.034 vs 1.237 s**
for CL-JSON (3.26×), leaving 1.56 s to save to reach 2×. The largest
time ratios were startup (34.4×) and gzip round trips (12.8×).

The [medians](comparison-08f59c65.tsv) cover [96 measurements](suite-samples-08f59c65.csv),
three fresh processes per implementation and workload. EGCL ran first,
then SBCL on CPUs 2–3. The suite resumed after 63 completed samples.
Other checks ran on separate cores. Use the paired runs below to
compare compiler changes on this shared Linux x86-64 host.

## Fresh builds at 08f59c65

![Fresh warm runs for compression, Babel and JSON](fresh-equal-08f59c65.svg)

With the bootstrap executable rebuilt from each revision, **gzip round
trips took 10.66% less time** (95% interval 9.71–11.93%). Babel took
2.90% less time (1.70–4.43%). CL-JSON took 3.678 s before, 3.869 s
after and 1.442 s on SBCL. Its paired change was inconclusive (+2.60%,
interval −6.58% to +11.42%). EGCL takes 2.68× SBCL's time and needs to
save another 0.99 s to reach 2×.

[All 198 timings](fresh-equal-wall-08f59c65.csv) include request zero
and all six orders of the three processes on CPUs 0 and 4. Compression
repeated the orders three times per CPU. The intervals resample warm
pairs 10,000 times with seed 302. Other verification ran on separate
cores of the shared Linux x86-64 host.

The earlier equality and structure measurements below used private
builds that reused a bootstrap executable. It embedded older compiler
sources. This caused a byte mismatch when rebuilding the compiler from
its own source. Rebuilding the bootstrap executable restored identical
images. Use the fresh timings here for the 36adfeb6 to 08f59c65 comparison.
The earlier raw results remain available for reproducibility.

[Counter measurements](fresh-equal-perf-08f59c65.csv) on CPU 0 show
11.77% fewer cycles and 10.50% fewer instructions for compression,
with 1.01% higher resident memory. Babel used 1.37% fewer cycles and
6.14% fewer instructions, with 0.58% higher resident memory. The
counter session ended during CL-JSON. We kept the [partial data](fresh-equal-partial-08f59c65.csv)
separate and repeated all 12 requests. Counter comparisons use only
requests 7–12 of each complete run.
CL-JSON used 0.76% fewer instructions, 0.15% more cycles and 0.92%
more resident memory.

### Where the warm CL-JSON gap remains

![Matched flamegraphs for request 12](flame-warm-08f59c65.svg)

The [phase totals](flame-warm-08f59c65.csv) put 1.12 s of extra user
CPU time in encoding, 1.04 s in decoding and 0.46 s in collection.
Association lists account for 0.93 s of the encoding gap, including
0.34 s under key encoding. Decoding keys cost an extra 0.30 s and
parsing numbers another 0.25 s. Each profile covers request 12 on
CPUs 4–5 with a requested sample rate of 997 Hz. EGCL used native
frame pointers. Three of 1,891 EGCL samples and 19 of 589 SBCL samples
had unresolved leaves. The chart weights samples by main thread user
CPU time and shows collection under its callers. The table separates it.

| Installed code | EGCL T2 bytes | SBCL bytes | EGCL call sites | SBCL call sites |
|---|---:|---:|---:|---:|
| ENCODE-JSON-LIST-GUESSING-ENCODER | 4,513 | 1,344 | 71 | 9 |
| ENCODE-JSON-ALIST | 2,223 | 910 | 38 | 11 |
| ENCODE-OBJECT-MEMBER | 1,203 | 394 | 12 | 6 |
| DECODE-JSON-STRING | 5,619 | 2,076 | 50 | 21 |

Call sites include cold paths. In a private experiment, EGCL restored
temporary bindings directly on local exits across catches. The list
encoder shrank by 64 bytes. Over [12 pairs](local-exits-wall-08f59c65.csv) CL-JSON took 1.28% less time
(interval −2.84% to +1.01%) and CL-PPCRE cycles rose 1.34% in a separate
[six-pair check](local-exits-perf-08f59c65.csv). We left that change out.

## Binary numeric equality

![Gzip round trip CPU cycles and instructions](compression-equal.svg)

Compression and decompression took **11.63% less
time** (95% bootstrap interval for time saved 10.77–12.23%).
Separate medians were 640 ms before, 575 ms after and 85 ms on SBCL.
That leaves EGCL at 6.77× SBCL. On the independent Babel UTF-8 workload,
elapsed time fell 3.12% (interval 1.67–11.24%) and cycles fell 3.89%.
Resident memory rose 0.57% for compression and 0.45% for Babel.

In matched profiles at 36adfeb6, compression and decompression took
286 and 282 ms of user CPU per request on EGCL vs 47 and 33 ms on SBCL.
Across the request, numeric equality consumed 57 ms on EGCL, including
27 ms from MATCH-LENGTH and 14 ms from LONGEST-MATCH. The corresponding
SBCL bodies contained no calls. EGCL now compares tagged fixnums directly
for two-argument = and shares the fallback call for other numbers and
type errors. The T2 MATCH-LENGTH body grew from 1,432 to 1,736 bytes.
An earlier version with two fallback calls took 1,937 bytes.

[Elapsed measurements](compression-equal-wall.csv) include setup request
zero and all six orders of three persistent processes on CPUs 0 and 2.
Compression repeated those orders three times per CPU. Intervals resample
warm pairs 10,000 times with seed 302. [CPU counters](compression-equal-perf.csv)
use requests 7–12 on CPUs 2 and 4 for compression, CPU 2 for Babel and
CPU 4 for CL-JSON. Other trials shared the host on separate cores.

Warm CL-JSON took 3.872 s before, 3.747 s after and 1.426 s on SBCL
(2.63×). EGCL needs to save another 0.90 s to reach twice SBCL's time.
The paired timing change was inconclusive (−3.13%, interval −6.80% to
+1.40%). Cycles rose 0.49%, instructions 0.38% and resident memory
0.70%. The counter run ended with signal 15 after both EGCL measurements
for request 12. The last SBCL counter observation is missing. All six
EGCL counter pairs and the separate elapsed measurements are complete.

## Full suite at 36adfeb6

![Elapsed time, peak and idle memory for 16 workloads](comparison-36adfeb6.svg)

EGCL finished ahead on five workloads including Ironclad compilation
(21.65 vs 62.78 seconds). It used more peak and idle memory on all 16.
CL-JSON retained 361 MiB vs 35 MiB and took **4.281 vs 1.156 seconds**
(3.70×). Reaching twice SBCL's time here requires saving another 1.97 s.
The largest ratios were startup (33×) and gzip round trips (13.6×).

The [medians](comparison-36adfeb6.tsv) come from [96 fresh processes](suite-samples-36adfeb6.csv),
three per implementation and workload on CPUs 2–3 of a shared Linux
x86-64 host. EGCL ran first, then SBCL. Other verification overlapped
on separate cores. Use the paired warm runs below to assess this change.
The earlier 75% reduction against eeef5066 was measured at e0cb96ed.
This suite did not rerun that baseline.

## Reusing structure tests at 36adfeb6

![Elapsed time for log redaction and CL-JSON](layout-wall-36adfeb6.svg)

[Redaction](redact.lisp) strips client addresses from 100,000 lines
and compares the entire output with an independently constructed
string. Median paired elapsed time fell **2.80%** (95% interval
2.31–3.16%). The separate medians were 149.8 ms before, 145.6 ms
after and 59.3 ms on SBCL. This closed 4.6% of the gap, leaving
EGCL at 2.46× SBCL.

[Unprofiled timings](layout-wall-36adfeb6.csv) include request zero
on CPUs 0–1 and 4–5, followed by all six orders of three persistent
processes on each pair's first CPU. Redaction repeated the orders
four times per CPU, CL-JSON once. The intervals resample paired
changes 10,000 times with seed 430. Warm CL-JSON took 3.714 s before,
3.918 s after and 1.437 s on SBCL. This widened the gap by 8.9% on
separate medians, but paired changes were inconclusive (+0.82%,
interval −4.17% to +5.18%). The candidate still needs to save 1.04 s
to reach twice SBCL's time.

### What changed

In the [earlier profile](flame-warm-ed3bf804.svg), the path through
association lists, object members and encoded keys reached
WRITE-JSON-CHARS and WRITE-CHAR. Decoding repeatedly reached READ-CHAR
and PEEK-CHAR. EGCL's x86-64 T2 code for WRITE-CHAR compared the
same layout at offsets 0x7f and 0xb9. SBCL's 359-byte wrapper delegates
to a stream callback. EGCL now checks the layout once for field reads,
including when each path to a join has tested its own input. A read
still loads the latest field value. The linked writer retains its
own checks and write barrier.

| Installed T2 body | Bytes before → after | Call sites before → after |
|---|---:|---:|
| WRITE-CHAR | 1,035 → 961 | 8 → 7 |
| READ-CHAR | 3,524 → 3,450 | 32 → 31 |
| PEEK-CHAR | 3,496 → 3,423 | 28 → 27 |

The [counter runs](layout-controls-36adfeb6.csv) use Linux perf on
the main thread. Within each trial, before is ed3bf804. Requests
7–12 on CPUs 2 and 4 with the final change (joined) used 3.94% fewer
instructions in both redaction groups. Cycles fell 1.97% and 2.63%.
RSS changed by less than 0.1%. With automatic T2 disabled on CPU 0,
neither process installed any T2 bodies and instructions were unchanged.
A separate CPU 6 trial had no hardware counts on that core and was
excluded. The earlier single-path version (single) only shortened
WRITE-CHAR and saved 1.82% of redaction instructions on CPU 0.
The six-request redaction rows in that trial use a separate bulk
WRITE-STRING implementation. The twelve-request rows use character I/O.

Requests 2–6 in separate groups on CPUs 2 and 4 used 0.31% and
0.19% fewer CL-JSON cycles. CL-PPCRE changed by +0.68% and −1.62%.
Babel cycles changed by −0.46% and −0.09%, but its resident memory
rose 3.14% and 2.48%. The CPU 4 Babel process was interrupted during
request five. The table uses the complete replacement group (repeat4).
The [partial measurements](layout-partial-36adfeb6.csv) are separate.

A discarded runtime trial (rebind) reused validation when dynamically
rebinding names to their current values. CL-JSON retired 0.60% and
0.90% fewer instructions but cycles rose 1.42% and 1.25%. CL-PPCRE
cycles rose 0.62% and 1.61%. Neither the runtime trial nor the
single-path compiler trial is part of 36adfeb6.

In [longer Babel runs](layout-babel-36adfeb6.csv) on CPUs 0 and 4,
median paired RSS rose 2.52% and 2.65% during requests 1–6.
It was within 0.12% in all six subsequent groups of six requests.
Both versions still grew to roughly 395 MiB by the last group.
This is a startup and warmup cost in these observations. The cause
is uncertain. Allocation reported by TIME for each warm request in
the short groups was 37,247,920 bytes in both builds.

### Matched CL-JSON profiles

![Request twelve on EGCL and SBCL](flame-warm-36adfeb6.svg)

[Earlier phase totals](flame-warm-ed3bf804.csv) · [Current phase totals](flame-warm-36adfeb6.csv)

We sampled request 12 on CPUs 0–1 at 997 Hz with EGCL frame pointers.
EGCL had two unresolved leaves in each run (1,703 and 1,443 samples).
SBCL had seven in 465 and nine in 599. Each stack is weighted by the
main thread's user CPU time for its own run. READ-CHAR, PEEK-CHAR,
UNREAD-CHAR and WRITE-CHAR together fell from 256 ms to 159 ms in
EGCL, counting each stack once outside collection. Corresponding
named frames in SBCL rose from 25 to 42 ms. Inlining, callbacks and
run-to-run variation limit direct comparisons. The timings above
are a better measure of the effect on the application.

The remaining CPU gaps were 757 ms in encoding, 692 ms in decoding
and 339 ms in collection. Within encoding, association lists account
for 636 ms of the difference, including 235 ms under key encoding.

A separate [allocation check](allocation-ed3bf804.csv) on CPUs 2–3
after one warmup used the original ID checksum on five rounds. Each
round encoded 20,000 records using 125 MB in EGCL and 74 MB in SBCL.
Decoding used 70 and 95 MB respectively. In fresh processes, three
diagnostic repetitions compared the normal encoding, encoding rows
individually, selecting the alist encoder directly and writing members
without a temporary row stream. All four results matched character
for character. The standard workload still uses the normal encoder.

## Full suite at e0cb96ed

![Application elapsed time and memory across sixteen workloads](comparison-e0cb96ed.svg)

All [96 samples](suite-samples-e0cb96ed.csv) passed. The [medians](comparison-e0cb96ed.tsv)
cover three fresh processes per workload and implementation on CPUs 0–1.
EGCL led on five workloads, including both warm pixel and audio loops.
It retained more memory after collection on all 16. For CL-JSON, median
retained memory was 360 MiB against 35 MiB on SBCL.

The largest elapsed deficits were CL-JSON (4.171 vs 1.423 s), gzip
compression and decompression (1.103 vs 0.067 s), and CL-PPCRE matching
(1.062 vs 0.232 s). Babel took 10.8× SBCL’s time. The new log workload
took 0.364 vs 0.103 s. The timing for starting a REPL includes startup.
Only the three compile rows include building dependencies.

The [separate baseline comparison](../characters/json-e0cb96ed.svg)
showed a 75.0% CL-JSON reduction and an 89.4% YASON reduction against
eeef5066. The runs used a shared x86-64 Linux host. Parts of the SBCL
suite overlapped the baseline comparison on other CPU pairs. Compare
implementations within the same experiment.

## Two-argument numeric inequality

![Compression cycles and instructions before and after specializing binary inequality](compression-distinct.svg)

In ten profiled requests after eleven warmups, compression and decompression
took 808 ms of user CPU per request in EGCL and 43 ms in SBCL. Of the 509 ms
under Salza2, 369 ms reached COMPRESS, 272 ms reached LONGEST-MATCH and
240 ms reached MATCH-LENGTH. Its two-byte comparison spent 173 ms in the
general `/=` function, including rest argument handling. SBCL used direct
byte loads and a comparison. The standalone MATCH-LENGTH bodies were
198 bytes with no calls in SBCL and 1,291 bytes with 15 call sites in T2.

After one warmup, [24 paired requests](compression-distinct-long.csv)
on CPU 6 took a median 24.4% less time (paired bootstrap 95% interval
19.7–30.3%). Separate medians were 1.346 s before, 0.969 s after and
0.127 s for SBCL, leaving a 7.62× gap. The [shorter run](compression-distinct-wall.csv)
on CPUs 0 and 4 was inconclusive (−10.8%, interval −25.7% to +14.4%).
Both runs cycled through all six implementation orders on a shared host.

[Hardware counters](compression-distinct-perf.csv) cover the main thread
on CPU 2 after setup. Medians for requests 7–12 show 27.1% fewer cycles,
23.4% fewer instructions and 67.1% fewer allocated bytes for compression.
Babel cycles fell 0.2% while RSS rose 0.3%.
CL-JSON cycles rose 1.6% and instructions rose 2.0%. A
[second run](compression-distinct-reverse.csv) on CPU 4 with reversed
startup order showed 1.4% fewer cycles and 1.0% fewer instructions.
There was no consistent CL-JSON gain. Its warmed medians were still
3.09× and 2.93× SBCL respectively. The separate full suite above
predates this compiler change.

## Character case tests at e0cb96ed

![Case-preserving replacement and CL-JSON elapsed time](case-wall-e0cb96ed.svg)

[Elapsed pairs](case-wall-e0cb96ed.csv) · [Counters](case-controls-e0cb96ed.csv) · [Matching repeat](case-recheck-e0cb96ed.csv)

[CL-PPCRE case-preserving replacement](replace-case.lisp) took
**5.4% less time** (95% bootstrap interval 5.2–6.2% faster).
Each request changed 90,000 product names in text and checked all
three capitalization patterns. Median time fell from 395 to 372 ms.
SBCL took 68 ms. The first requests improved by 0.5% and 5.7%.

The paired CL-JSON change was −3.8% (−8.7% to +3.4%), inconclusive.
First requests improved by 1.7% and 2.2%. Warm medians were 3.857 s
before and 3.806 s after versus 1.445 s on SBCL. That leaves a **2.63×
gap** and another 0.92 s to save to reach twice SBCL. The unprofiled
comparison used all six execution orders after warmup on each of
CPUs 0–1 and 4–5 on a shared host.

In five warm pairs each on CPUs 2–3 and 4–5, CL-JSON cycles fell
1.40% and 4.43%, and instructions fell 1.51% and 2.42%. Elapsed
time under perf rose 0.29% and 10.69%. The ordinary CL-PPCRE matching
control used 1.98% and 0.05% more cycles. A fresh 12-request repeat
showed cycles down 0.79% and 3.62% in the first six requests and
0.84% and 2.79% in the next six. Babel cycles fell 0.45% and 0.85%,
with resident memory up 3.10% and 2.92%.

![CL-JSON CPU gap by caller](gap-e0cb96ed.svg)

[Matched flamegraphs](flame-warm-e0cb96ed.svg) · [CPU totals](flame-warm-e0cb96ed.csv) · [Before](flame-warm-0754f597.svg)

At 0754f597, splitting object keys spent 33 ms in LOWER-CASE-P
and 25 ms in UPPER-CASE-P. Both converted the character to test its
case. Each T1 helper occupied 208 bytes with three static calls.
SBCL’s functions each occupied 118 bytes with no calls. Direct ASCII
tests now compare character codes in the caller. Other characters use
the existing Unicode routines. T2 CAMEL-CASE-SPLIT grew from 5,109 to
5,438 bytes with 42 static calls including fallback paths. SBCL used
1,479 bytes with 19 calls.

Splitting keys fell from 119 to 90 ms of main-thread user CPU.
Neither predicate appeared in the new key conversion samples.
Total key handling rose from 396 to 418 ms as interning and other
work grew. The matched profiles sampled request 12 at 997 Hz on
CPUs 0–1 with EGCL frame pointers. EGCL had 5 unresolved leaves
in 1,615 samples and SBCL 5 in 457. Individual callees have few
samples and can vary appreciably across processes.

## Rebinding current values at 0754f597

![Where the CL-JSON CPU gap remains](gap-0754f597.svg)

[Before](flame-warm-26d7bdf1.svg) · [After](flame-warm-0754f597.svg) · [Previous gap](gap-26d7bdf1.svg) · [Previous totals](flame-warm-26d7bdf1.csv) · [Current totals](flame-warm-0754f597.csv)

CL-JSON saves a set of dynamic variables for every aggregate. EGCL
built a list of current values, validated the symbols and walked both
lists to install bindings. SBCL’s x86-64 decoder saves each old value
and thread offset in a 16-byte entry. EGCL now snapshots short lists
of bound heap symbols directly into temporary stack storage, then
installs ordinary unwind records. It still evaluates both inputs.
The existing path handles different lists, missing cells, keyword
adoption and long lists. Primitive version 77 requires rebuilding
images and FASLs.

The separate PROGV name checks and SYMBOL-VALUE calls in decoding
fell from 41 and 47 ms to zero observed samples. The runtime control
helper grew from 87 to 119 ms there. The T2 string decoder grew from
5,427 to 5,619 bytes and 49 to 50 static calls including the fallback.
SBCL used 2,076 bytes and 21 calls. After the preceding stream change,
CLOSE had already fallen from 45 to 19 ms in the decoder.

Linux perf sampled request 12 at 997 Hz on CPUs 0–1 with EGCL frame
pointers. EGCL had 3 unresolved leaves in 1,859 samples before and
7 in 1,620 after. SBCL had 11 in 608 and 15 in 610. Each profile uses
its own main-thread user time. The largest remaining decode gaps
were key handling (322 ms) and parsing numbers (214 ms).

![Warm elapsed time](rebind-wall-0754f597.svg)

[Unprofiled runs](rebind-wall-0754f597.csv) · [Counters](rebind-controls-0754f597.csv) · [Extended runs](rebind-extended-0754f597.csv) · [Allocation and GC](rebind-allocation-0754f597.csv)

**CL-JSON allocated 35.2 MB less per warm request** (1,064,651,120
to 1,029,450,880 bytes). In five warm pairs each on CPUs 2–3 and 4–5,
cycles fell 3.41% and 7.87%, instructions fell 2.06% and 4.60%, and
resident memory rose 1.82% and 1.81%. In a fresh process group on
CPUs 4–5, cycles fell 4.44% on requests 1–6 and 5.36% on 7–12.
Resident memory rose 1.69% in both halves.

Unprofiled elapsed time was inconclusive. The paired median fell
1.5% (95% interval −8.6% to +11.5%). First requests changed −2.7%
and +6.1%. Warm medians were 3.741 s before and 3.785 s after versus
1.294 s for SBCL, **2.92×** or 1.20 s above twice SBCL. Separate
medians can move differently from within-pair changes.

CL-PPCRE cycles fell 0.80% and 0.37%, with instructions up 1.25%
and 0.21%. Babel cycles rose 0.47% and 1.05% and instructions rose
2.83% and 2.84%. The two builds promoted different mapping functions.
In a fresh 24-request run on CPUs 2–3 the instruction change was
+1.72% over the first six requests and within 0.03% of baseline in
each remaining group of six. Warm Babel elapsed time changed +0.2%
(−0.3% to +1.2%). All timing data came from a shared host.

## Closing native output streams at 26d7bdf1

![Warm access log and CL-JSON timings](close-wall-26d7bdf1.svg)

[Elapsed samples](close-wall-26d7bdf1.csv) · [Hardware counters](close-controls-26d7bdf1.csv) · [CL-PPCRE repeat](close-recheck-26d7bdf1.csv)

The [stream redactor](redact-output.lisp) opens a fresh output stream
for each of 100,000 lines, replaces the client address, checks every
result and closes the stream even on error. Checking native output
before five composite stream types saved 3.2% in warm paired runs
(95% bootstrap interval 1.9–4.3% faster). The medians were 69.3 ms
before, 67.4 ms after and 34.8 ms on SBCL.

CL-JSON showed no clear elapsed gain. The median paired change was
−2.3% (−14.4% to +4.1%). Both first requests slowed, by 3.0% and
4.3%. Warm medians were 3.953 s before and 3.995 s after versus 1.425 s
on SBCL. At 2.80× SBCL, EGCL needs another 1.15 s to reach 2×.
Both workloads used all six orders on CPUs 0–1 and 4–5 after warmup.

In separate runs of five warm pairs on CPUs 2–3 and 4–5, CL-JSON
cycles changed +0.13% and −0.71%, instructions −0.38% and −2.06%.
Babel cycles changed +0.26% and −1.14%. CL-PPCRE cycles rose 1.19%
and 0.01%, then fell 1.89% and 1.20% in fresh processes.

![CL-JSON CPU gap before changing CLOSE](gap-603baabe.svg)

[Matched flamegraphs](flame-warm-603baabe.svg) · [CPU by path](flame-warm-603baabe.csv)

At 603baabe, decoding accounted for 1.211 s of extra user CPU time
on request 12. Reading strings added 325 ms and handling keys added
307 ms. Retrieving the accumulated text and closing its stream took
84 ms in EGCL. CLOSE alone accounted for 45 ms, including 33 ms in
%CLOSE-WRAPPER. The x86-64 T1 wrapper had 18 static call sites in
2,346 bytes. SBCL’s native stream CLOSE method had one in 263 bytes.
The counts cover different dispatch paths.

Linux perf sampled the main thread at 997 Hz on CPUs 0–1 with EGCL
frame pointers. EGCL had 4 unresolved leaves in 1,677 samples and
SBCL 16 in 447. The chart scales samples by each thread’s user time.
The small sample counts limit precision for individual callees.

## Avoiding a temporary substring at 603baabe

![Log redaction and CL-JSON elapsed times](slice-wall-603baabe.svg)

[Elapsed measurements](slice-wall-603baabe.csv) · [Application counters](slice-controls-603baabe.csv) · [Allocation pairs](slice-allocation-603baabe.csv)

Redaction took 22.4 ms versus 29.3 ms before and 20.4 ms on SBCL.
The paired median fell 23.9% (95% bootstrap interval 20.6–27.0% faster).
CL-JSON took 4.170 s versus 4.125 s before, a paired change of +0.9%
(−0.1% to +2.6%). At 2.93 times SBCL’s 1.424 s, EGCL needs to save
another 1.32 s to reach twice SBCL’s time. Each workload ran all six
execution orders on each of two CPU pairs (0–1 and 4–5) after warmup.

Separate five-pair counter runs on CPUs 2–3 and 4–5 showed CL-JSON
cycles changing +0.04% and −1.26%, instructions −0.08% and −0.92%,
and peak memory within 0.1%. Babel cycles changed +0.56% and −0.65%.
CL-PPCRE used 2.30% and 0.61% more cycles. A [fresh repeat](slice-recheck-603baabe.csv)
gave +0.65% and −0.63% with instructions up 0.43% and 0.24%.
The larger cycle increase did not repeat.

In the [access log workload](redact-join.lisp), each line loses its client
address and gains an anonymous prefix. The previous compiler copied the
suffix to a temporary string and then copied that into the result. SBCL
used %CONCATENATE-TO-STRING-SUBSEQ. Its x86-64 routine had one inline
allocation sequence, updating the thread pointer at offset 0x177.

EGCL now checks the final SUBSEQ range and copies from the original
sequence straight into the new string. Earlier inputs still need a
snapshot because evaluating later arguments can modify them. The T2
redaction caller shrank from 8,601 to 8,058 bytes and from 59 to 57
static call sites. SBCL's caller occupied 490 bytes with four calls.

Each EGCL batch allocated 32,318,400 bytes, down from 61,102,400
(47.1% less). We compared the direct call with one that routed SUBSEQ
through a separate NOTINLINE function. The latter still allocated
61,102,400 bytes. Median SBCL allocation was 32.3 MB and 41.9 MB
respectively. Each process warmed both variants and timed three
alternating pairs, checking the text on all 100,000 lines per batch.

![Matched profiles with a common time scale](flame-redaction-603baabe.svg)

[Main-thread CPU by path](slice-paths-603baabe.csv) fell from 43.50 to
32.25 ms per batch versus SBCL’s 22.00 ms. Excluding collection, the
slice and join routines fell from 15.33 to 9.21 ms. Collection fell
from 9.24 to 5.19 ms. The profiles used Linux perf at 997 Hz on CPUs
12–13 with EGCL frame pointers. Median stack depths were 44, 46 and
25 frames respectively. No lost events were reported. SBCL had 14
unresolved leaves in 433 samples. Both EGCL profiles had zero.

## Direct string concatenation at 0e880823

![Warm log redaction and CL-JSON times](join-wall-0e880823.svg)

[Paired timings](join-wall-0e880823.csv) · [Application counters](join-controls-0e880823.csv) · [Log workload](redact-join.lisp)

**Redacting access logs took 56.6% less time** by median paired
change, with EGCL still taking 1.53× as long as SBCL. CL-JSON was
inconclusive at +0.8% (95% interval −2.6% to +3.9%). Its warm
medians were 4.168 s versus SBCL’s 1.422 s (2.93×), leaving 1.324 s
to reach twice SBCL's time in this batch.

In separate counter runs, each CPU pair supplied five warm comparisons.
CL-JSON used 0.27% and 0.07% more cycles, about 1% more instructions
and 0.8% less resident memory. CL-PPCRE cycles changed by −0.33% and
+2.17%. Babel cycles changed by +0.17% and −0.34%. All measurements
used a shared host. Compare revisions within the same batch.

The CL-JSON key conversion profile led to two paths through CONCATENATE.
The library handles calls through APPLY. Direct calls with a known
string result generated a character loop for each input. The resident
compiler now emits a call per input to copy contiguous strings in
blocks of up to 4,096 characters. Lists and other vector layouts keep
their element checks. The result is fresh, even for one input.

[Earlier trials](join-trials-0e880823.csv) also changed the library path. The first added 1.92%
and 1.16% to CL-JSON cycles. One CL-PPCRE process executed 21.17%
more instructions. Two fresh comparisons gave −0.50% and −0.16%.
A version that shared the helper across all sequence result types
added about 1.2% to CL-JSON cycles on both CPU pairs. We kept the
change to direct string concatenation. APPLY, MAP and COERCE retain
their existing paths.

![Log redaction CPU profiles](flame-redaction-0e880823.svg)

Load the log workload after workloads/ppcre/run.lisp in a fresh
process. Each call to CHECK-REDACTION replaces the client address on
100,000 lines and checks every result against separately prepared text.
The chart above uses Linux perf at 997 Hz on CPUs 12–13, with EGCL
frame pointers and 40 batches after 11 warmups. Widths show shares
within each profile. The EGCL T2 caller shrank from 10,900 bytes and
66 static calls to 8,601 bytes and 59 calls. SBCL's caller occupied
490 bytes with four calls, including a path to
%CONCATENATE-TO-STRING-SUBSEQ. EGCL still copies the suffix separately.

## CL-JSON at a5a47d5b

![Extra CPU time by CL-JSON path](gap-a5a47d5b.svg)

[Matched flamegraphs](flame-warm-a5a47d5b.svg) · [Path totals](flame-warm-a5a47d5b.csv) · [Warm elapsed pairs](../dispatch/json-a5a47d5b.csv)

The unprofiled warm medians were **3.899 s for EGCL and 1.436 s for
SBCL (2.71×)**. In a separate profile, decoding accounted for 1.305 s
of the extra main-thread user CPU time, encoding 0.991 s and collection
0.411 s. The profiles cover request 12 after 11 warmups on CPUs 0–1
with Linux perf at 997 Hz and EGCL frame pointers. Each chart scales
samples to that process’s measured main-thread user time. Collection
has its own category in the difference chart.

Within decoding, reading strings added 355 ms and processing object
keys added 321 ms. In the x86-64 disassembly, DECODE-JSON-STRING
occupied 5,427 bytes with 49 call sites in T2 and 2,076 bytes with 21
in SBCL. These are static counts, including cold paths.

Both implementations read the dynamically bound stream twice in
STRING-STREAM-ACCUMULATOR-ADD. SBCL indexes the thread by an offset
stored in the symbol. EGCL checks a cache keyed by symbol address and
can call a resolver. Across the entire request, stacks containing
EGCL’s %RESIDENT-VALUE accounted for 74 ms, including just 6 ms
directly under DECODE-JSON-STRING. Speeding up those misses alone
would leave most of the decoding gap intact.

![CL-JSON phase time and allocation](phases-a5a47d5b.svg)

The [phase diagnostic](phases-a5a47d5b.csv) measured five rounds of
20,000 records on CPUs 0–1 after one checked warmup. EGCL allocated
90 MB less during decoding, yet took 1.817 s against 0.530 s.
Subtracting all 0.243 s of EGCL collection would still leave a
1.044 s gap. Encoding allocated 256 MB more than SBCL.

In the separate one-round encoder check, all three paths produced
the same 1,320,395 characters. Holding the outer loop fixed, using
the known association-list encoder instead of generic row encoding
saved 40.6 MB in EGCL and 16.9 MB in SBCL. This comparison includes
the failed array attempt and recovery through a restart. The timed
application still uses the original encoder.

## CL-JSON method profiles at 5d8992ec

[Matched flamegraphs](flame-warm-5d8992ec.svg) · [Path totals](flame-warm-5d8992ec.csv)

![CL-JSON CPU difference by path](gap-5d8992ec.svg)

Loaded CLOS methods now retain profiler labels through T2 promotion.
Including GC, stacks with an unidentified frame accounted for 49 ms of
main-thread user CPU time, down from 649 ms at 699a63c3. Excluding GC,
the figures were 49 ms and 600 ms respectively. This measures
profile coverage. The last warm elapsed comparison remains 4.074 s
against SBCL’s 1.425 s (2.86×).

The symbol, number and string methods of ENCODE-JSON accounted for
311, 200 and 111 ms respectively, including callees. These times
overlap the application paths above. Decoding strings and converting
object keys together cost about 613 ms more than in SBCL.

Both profiles sample request 12 after 11 warmups on CPUs 0–1 with Linux
perf at 997 Hz. EGCL used frame pointers. The charts scale samples to
each process’s measured main-thread user CPU time.

## Built-in inputs and UNREAD-CHAR at 699a63c3

![Warm duration parsing and CL-JSON times](unread-wall-699a63c3.svg)

**Parsing durations took about 70% less time** in two batches. The
[independent parser](units.lisp) reads 400,000 integer fields followed
by a unit. It returns the first non-digit to the stream for the unit
parser and checks the total and end of input. In fresh processes the
median fell from 176.5 to 53.6 ms versus SBCL's 17.4 ms. Paired warm
improvements were 69.7% (95% interval 69.3–69.9%) and 69.6% (69.2–70.4%).
The initial requests improved 69.8% and 67.7%.

**CL-JSON warm time was inconclusive.** Medians were 4.076 s before,
4.074 s after and 1.425 s on SBCL 2.6.11. The paired change was −0.9%
(−6.5% to +7.0%). The gap is 2.86× or 1.22 s above twice SBCL.
First requests took 4.706, 4.448 and 1.455 seconds respectively.
[Unprofiled timings](unread-wall-699a63c3.csv) include six execution
orders per CPU pair after an initial request. The first batch used
CPUs 0–1 and 2–3, the repeat 4–5 and 2–3. Intervals use 10,000 bootstrap
resamples of 12 warm paired changes per row with seed 430.

[Counter runs](unread-counters-699a63c3.csv) on CPUs 2 and 4 showed
CL-JSON cycles down 0.9% and 1.9%, with resident memory down 1.3% and
5.7%. Babel cycles moved +0.1% and −0.5%. CL-PPCRE cycles rose 2.2%
and 8.3%. [Four fresh CPU 4 runs](unread-ppcre-699a63c3.csv) gave
+1.1%, −0.5%, −1.1% and −1.2%. The first three repeats installed
the same set of T2 names for each build. We could not reproduce the
large regression or determine its cause.

[Matched flamegraphs](flame-warm-699a63c3.svg) · [CPU difference](gap-699a63c3.svg) · [Path totals](flame-warm-699a63c3.csv)

On the baseline 6f1a05f5, reading tokens took 361 ms versus 22 ms
on SBCL. UNREAD-CHAR spent about 73 of its 90 ms probing the Gray
stream protocol. EGCL's T1 helper had 29 static calls in 3,112 bytes
versus five in 490 bytes on SBCL. The new helper still has 29 sites.
Checking for a built-in input first skips the protocol call on that
path. Request 12 now shows about 2 ms in UNREAD-CHAR and no samples
in Gray dispatch. Token reading took 216 ms versus 28 ms on SBCL.
These are separate CPU profiles, with 1,755 and 602 samples and 19
and 9 unknown leaves in the new pair.

## Smaller dynamic binding records at 6f1a05f5

![Warm elapsed changes across paired requests](binding-wall-6f1a05f5.svg)

**Restart validation ran faster in 22 of 24 warm pairs.** The paired
median improvement was 5.0% (95% interval 2.4–9.4%) in the first batch
and 1.5% (0.9–3.2%) in fresh processes. The [row validator](restart-rows.lisp)
took 158 ms in the repeat versus 161 ms before and 27 ms on SBCL.
The repeat's two initial requests were mixed, with one 55% slower.
This comparison supports a warm improvement only.

CL-JSON took 4.107 s before and 3.962 s after versus 1.192 s on
SBCL 2.6.11. The paired median change was −0.5% (−11.3% to +6.7%).
The gap remains **3.32×**, or 1.58 s above twice SBCL. SBCL was faster
in this batch than at the previous checkpoint. Compare builds within
a batch. First requests took 4.624, 4.627 and 1.444 s respectively.

[Elapsed samples](binding-wall-6f1a05f5.csv) use all six orders after
one initial request on each CPU pair (0–1 and 2–3, then 2–3 and 4–5).
Each interval resamples 12 paired changes 10,000 times with seed 430.
[Separate counters](binding-counters-6f1a05f5.csv) on CPUs 2 and 4
showed 2.9% and 1.2% fewer CL-JSON cycles. CL-PPCRE cycles changed
−1.3% and +0.2%, with 1.0% and 0.6% more instructions. Babel cycles
fell 0.2% and 0.5%. Median paired resident memory changed less than
1% for each workload. All comparisons use ac91b291 as the baseline.

[Matched flamegraphs](flame-warm-6f1a05f5.svg) · [CPU difference](gap-6f1a05f5.svg) · [Path totals](flame-warm-6f1a05f5.csv)

The list encoder in SBCL saves a thread offset and its old value in
16 bytes at offsets 0x189–0x1a7. EGCL uses a shared control stack for
bindings, catches and cleanups. An undo action restores the old root,
clears one path or reinstates a shadowed word. Storing these alternatives
in a union reduced the record stride from 88 to 56 bytes and the
control helper's stack reservation from 1,208 to 984 bytes on x86-64.
The CL-JSON control subtree took 281 ms versus 263 ms in the preceding
sample. The profiles do not establish a time saving there. Request 12
yielded 2,158 EGCL and 598 SBCL samples, with 28 and 11 unknown leaves.

## Single-conversion FORMAT at 32e57172

![Warm timing changes and uncertainty](format-wall-32e57172.svg)

**Exporting and checking sensor records took 5.5% less time.** The
[workload](sensors.lisp) writes 200,000 integer and floating-point
pairs to string streams, reads back each line and checks every field.
Warm medians were 262 ms before, 249 ms after and 83 ms on SBCL.
The paired 95% bootstrap interval was −6.4% to −5.1%.

CL-JSON took 4.263 s before and 4.005 s after versus 1.374 s on
SBCL 2.6.11. That leaves 1.26 s to reach twice SBCL's time (currently
2.92×). The warm paired change was −5.7% with an interval of −10.5%
to +2.1%. First requests moved the other way, from 4.397 to 4.524 s.
Neither result establishes a CL-JSON speedup.

[Timing samples](format-wall-32e57172.csv) include all six orders on
CPUs 2–3 and 4–5 after a separate initial request. Intervals resample
the 12 paired warm changes 10,000 times with seed 430. The
[initial trial](format-trial-32e57172.csv) had overlapping CPU use.
It is excluded from the chart. In [counter runs](format-counters-32e57172.csv)
CL-JSON cycles fell 1.2% and 0.7% against 3e1eead5. Median paired resident
memory moved by less than 1% across CL-JSON, CL-PPCRE and Babel.
The last part of the CPU 2 run overlapped the initial export trial.

[Matched flamegraphs](flame-warm-32e57172.svg) · [CPU difference](gap-32e57172.svg) · [Path totals](flame-warm-32e57172.csv)

In the previous profile, writing numbers under association-list
encoding took 211 ms versus 32 ms on SBCL. EGCL's T2 WRITE-JSON-NUMBER
had 14 static call sites in 1,603 bytes versus one in 333 bytes on
SBCL. The 24 KB T1 fixed-point formatter accounted for only 8 ms
itself. A caller spent 37 ms asking where the current line ends and
discarded the answer. A single conversion has no fresh-line directive.
Direct output streams now check for closure before printing. Indirect
streams retain their callbacks. The new check accounted for about
2 ms in a separate sample of request 12 (1,904 EGCL and 606 SBCL
samples). That difference is an estimate of CPU work on one path.

## Reading condition bindings once at 3e1eead5

![Cycles and instructions by workload and CPU](conditions-3e1eead5.svg)

**CL-JSON executed 1–2% fewer instructions.** The independent
[restart workload](restart-rows.lisp) validating 550,000 rows executed
8.6% fewer instructions and took 6.8–7.8% fewer cycles. CL-PPCRE cycles
moved in opposite directions (+0.82% and −1.76%). Babel stayed within
0.25% on both CPUs. These are paired medians from requests 2–6 per CPU
in the [counter runs](conditions-3e1eead5.csv). The baseline e07e696b
has the same code as the squash merge 0c4e1903.

| Warm elapsed | Before | After | SBCL 2.6.11 | After / SBCL | Paired change (95% interval) |
|---|---:|---:|---:|---:|---:|
| CL-JSON | 4.178 s | 4.125 s | 1.436 s | 2.87× | −1.6% (−5.3% to +3.3%) |
| Restart validation | 173 ms | 161 ms | 26.6 ms | 6.05× | −7.4% (−8.5% to +31.4%) |

Both intervals include zero. The [separate timing runs](conditions-wall-3e1eead5.csv)
used all six execution orders on each CPU pair (2–3 and 4–5).
Times are medians across 12 warm requests per version. The intervals
resample paired percentage changes 10,000 times with seed 430.
First requests, excluded above, took 4.860, 4.479 and 1.384 seconds
respectively for CL-JSON. The warm median still needs to fall by
1.25 seconds to reach twice SBCL's time.

![Extra CPU time by path](gap-3e1eead5.svg)

[Matched flamegraphs](flame-warm-3e1eead5.svg) · [Path totals](flame-warm-3e1eead5.csv)

CL-JSON's list encoder installs handlers and restarts while identifying
the input shape. SBCL loads a thread slot at offset 0xc4 in the encoder.
EGCL's T1 %HANDLERS called BOUNDP at 0x44 before probing the binding
again at 0x69. Using %READ-CELL with a NIL default removes one of three
static calls in each of the handler, restart and association readers.

In the [previous profile](flame-warm-eeb1bc56.svg), the readers and
dispatch's bound check accounted for about 95 ms outside GC. In the
new profile the readers accounted for 30 ms with no BOUNDP samples on
those paths. This is a sampling estimate across two runs. Request 12
yielded 2,122 EGCL and 607 SBCL samples with 18 and 15 unknown leaves.
The largest remaining CPU differences include decoding (+1.50 s),
association-list encoding (+0.90 s) and collection (+0.48 s).
Collection is counted separately in the path totals.

## Private stream readers at eeb1bc56

![Warm elapsed time for CL-JSON and log redaction](stream-wall-eeb1bc56.svg)

**Removing repeated checks made log redaction 18% faster.** We could
not establish a CL-JSON elapsed improvement. In the final comparison
with d7cbaefb the warm CL-JSON medians were 4.328 s before, 4.475 s
after and 1.402 s in SBCL. That leaves a **3.19× gap**, 1.67 s above
the 2× target. The earlier trial against 002cccc6 had a 2.85× gap.
Both paired timing intervals include zero.

[All 168 unprofiled observations](stream-wall-eeb1bc56.csv) include
request zero on each CPU pair. The following six requests rotate
through every order of the two EGCL builds and SBCL, pinning the
application thread to CPU 2 or 4. The chart resamples the 12 paired
changes 10,000 times with seed 430. These intervals describe the
sampled processes on a shared host. The two initial CL-JSON requests
per version had final medians of 4.567, 4.771 and 1.479 s respectively.

| Warm workload | Before | After | SBCL | Paired change (95% interval) | Gap closed |
|---|---:|---:|---:|---:|---:|
| CL-JSON trial | 4.294 s | 4.023 s | 1.413 s | −3.67% (−13.46 to +2.55%) | 9.4% |
| CL-JSON final | 4.328 s | 4.475 s | 1.402 s | +3.45% (−3.91 to +8.23%) | −5.0% |
| Redaction trial | 183 ms | 149 ms | 60 ms | −18.56% (−18.96 to −17.90%) | 27.5% |
| Redaction final | 184 ms | 151 ms | 62 ms | −18.13% (−18.58 to −17.89%) | 27.5% |

[Log redaction](redact.lisp) uses the CL-PPCRE workload’s generated
access logs. Each request removes the client address from 100,000
lines using character streams. It checks the entire remaining text
against a separately constructed string. The final median was 2.45×
SBCL. This measures a stream caller separately from regex matching.

The image compiler now expands direct calls to private input and
output structure readers and predicates in the defining package.
Writers remain linked. On x86-64 T2, a successful field read can
prove the layout for a later read of the same SSA value. A branch
that skips the first read retains the check. Each access reloads the
field so a mutation stays visible.

| T2 body | Bytes before → after | Static calls before → after |
|---|---:|---:|
| %WRITE-CHAR | 1,279 → 1,035 | 12 → 8 |
| %READ-CHAR | 4,136 → 3,524 | 41 → 32 |
| %PEEK-CHAR | 3,908 → 3,496 | 35 → 28 |

T1 grew from 1,011 to 1,281 bytes for %WRITE-CHAR, 3,804 to 4,281 for
%READ-CHAR and 3,921 to 4,384 for %PEEK-CHAR. The final [matched
stacks](flame-warm-eeb1bc56.svg), [difference chart](gap-eeb1bc56.svg)
and [phase totals](flame-warm-eeb1bc56.csv) use request 12 on CPUs 0–1.
EGCL recorded 2,191 samples over 4.44 user seconds and SBCL 596 over
1.13. Median depths were 56 and 32 and unknown leaves 25 and nine.
Character stream stacks fell from 384 to 306 ms in EGCL and from
87 to 68 ms in SBCL. These profiles use different CPU pairs and
include the intervening image compression change. Decoding still
accounts for 1.51 s of extra CPU time, encoding 1.24 s and GC 0.50 s.

![Cycles in the two trials, final build and repeat](stream-cycles-eeb1bc56.svg)

[All 360 counter observations](stream-cycles-eeb1bc56.csv) use six
orders per batch and exclude the first request from chart medians.
Direct expands private readers and predicates. Shared adds the T2
layout proof. Both compare with 002cccc6. Final restricts expansion
to the defining package and uses the d7cbaefb base. A separate
[control build](stream-control-002cccc6.csv) left all six binding
checks in place because the cold compiler inherited a helper
installer. Its 108 rows are excluded from the chart.

Final CL-JSON instructions fell 3.39% and 1.47%, branches fell 5.06%
and 3.02%, and cycles changed by +0.27% and −2.06%. Babel cycles
rose 0.85% and 0.08% with essentially unchanged instruction counts.
CL-PPCRE cycles rose 0.01% and 4.30% in the first comparison. The
larger change came with 0.26% more instructions and 2.20% more branch
misses. In separate processes repeating only CL-PPCRE, cycles fell
0.38% and 0.92%. The initial slowdown did not repeat. Its cause is
unresolved.

## Character streams across decoding and encoding at 002cccc6

![Extra user CPU time by path](gap-002cccc6.svg)

The [matched flamegraphs](flame-warm-002cccc6.svg) put 1.439 s of
extra CPU time in decoding, 1.189 s in encoding and 0.494 s in GC.
Within decoding, reading strings accounted for 396 ms of the gap,
object keys 355 ms and tokens 245 ms. Within encoding, writing
association lists accounted for 867 ms. [Phase totals](flame-warm-002cccc6.csv)
assign each sample once at each level.

Both paths operate on character streams. Counting a stack once if it
contains READ-CHAR, PEEK-CHAR, UNREAD-CHAR, WRITE-CHAR or the SBCL
string stream character callbacks gives 384 ms for EGCL and 87 ms
for SBCL outside GC. This overlaps the phases above and excludes
inlined work that leaves no frame.

In the same x86-64 JIT dumps, T2 %WRITE-CHAR occupied 1,279 bytes
with 12 static calls. At offset 0xe1 a check of the accessor binding
guards the field load at 0xee. A miss calls the function at 0x103.
There are six such binding comparisons. SBCL WRITE-CHAR occupied
359 bytes with two calls, plus a separate 160-byte string output
callback. T2 %READ-CHAR occupied 4,136 bytes with 41 calls, compared
with 646 bytes and six calls in the SBCL wrapper. These counts
include cold paths.

Request 12 followed 11 checked requests in each process on CPUs 2–3.
EGCL with frame pointers recorded 1,955 samples over 4.080 main-thread
user seconds, SBCL 2.6.11 recorded 474 over 0.900. Median stack depths
were 56 and 32. Unknown leaves accounted for 24 and seven samples.
Use the release comparisons below for elapsed time.

## Keyword lookup after integrating main at 661b3830

![Two comparisons of keyword lookup across three applications](keyword-591feaa4.svg)

**The earlier CL-JSON cycle reduction did not repeat consistently.**
Against 591feaa4, paired warm cycles rose 0.32% on CPU 2 and fell
1.11% on CPU 4. Instructions rose 0.20% and 0.07%. The paired elapsed
changes were +0.16% (95% interval −16.20% to +3.70%) and +5.94%
(−16.29% to +47.35%). Both intervals include zero.

Pooled warm medians were 4.277 s before, 4.450 s after and 1.420 s
for SBCL. That leaves a **3.13× gap**, or 1.61 s above the 2× target.
CL-PPCRE cycles changed by +0.99% and −6.12%, Babel by +0.13% and
−0.87%. Neither control moved consistently across CPUs.

[All 216 observations](keyword-591feaa4.csv) pair the original
final build comparison below with a repeat after integrating main.
Each used six rotating orders per CPU, including one initial request.
The profile below measures work removed on the original base.
The updated comparison measures the effect on whole applications.

### Rejected two-argument RASSOC trial

![Effect of the fixed entry on three applications](scan-661b3830.svg)

Following the alist encoder into WRITE-JSON-CHARS showed why EGCL
does more work per character. SBCL emitted 470 bytes and called a
90-byte leaf scan. EGCL emitted 2,939 bytes and went through a lambda,
a 1,853-byte T1 keyword entry and a 596-byte T2 scan. The trial gave
ordinary two-argument RASSOC calls a fixed entry, retaining EQL for
numbers that can have distinct representations.

[All 108 observations](scan-661b3830.csv) use 661b3830 as the
baseline. Warm CL-JSON instructions fell 1.79% and 1.33%, but cycles
rose 0.43% and 0.31%. Elapsed time changed by +0.59% and +8.67%,
with both intervals crossing zero. Both controls used more cycles
on both CPUs. The compiler and library changes were discarded.

## Guarded keyword lookup at d6bf6024

![Cycles across applications](keyword-313fd122.svg)

**CL-JSON used 1.57% and 1.96% fewer user cycles.** Interning a
registered keyword used to search two string tables, one for the
compilation world and one for the live package. In the resident
compiler, ordinary keyword entries are external. Until an edit can
change membership or status, the first lookup supplies both answers.
A host compiler still checks the package to isolate unrelated symbols.

[All 288 measurements](keyword-313fd122.csv) include the initial
trial, two extra control batches, and the final code. The baseline
executable was built from a7322aff, identical in code to 313fd122.
Each batch ran six orders of baseline, candidate and SBCL. Batches ran
concurrently on CPUs 2–3 and 4–5. Requests 2–6 pinned the main thread
to the first CPU. Intervals use 10,000 resamples of paired changes
with seed 430 and describe variation within those processes.

| Final warm requests | CPU 2 | CPU 4 |
|---|---:|---:|
| CL-JSON instructions | −1.20% | −1.45% |
| CL-JSON elapsed (95% interval) | −9.30% (−17.03 to −1.83%) | −5.06% (−9.40 to +1.70%) |
| CL-PPCRE user cycles | −0.70% | +0.02% |
| Babel user cycles | +0.16% | +0.86% |

CL-PPCRE varied from −1.0% to +3.0% in the earlier trial and repeats.
Babel instructions were effectively flat. In a separate [keyword
probe](keyword-probe-313fd122.csv), the trial used about 44% fewer
cycles. Each observation includes two checked loops of 800,000 lookups
on eight existing names including mixed case and Greek letters after
warmup. The probe isolates repeated lookups.

The warm elapsed medians were 4.480 s before, 4.021 s after and
1.435 s for SBCL (2.80×, 1.15 s over the 2× target). The [fresh
processes](fresh-d6bf6024.csv) gave 4.930, 4.919 and 1.292 s (3.81×,
2.33 s over target). All six orders after loading gave a paired
median change of −1.74% (95% interval −10.85% to +6.04%). Timing
on this shared host is too variable to promise an elapsed speedup.

![Where extra user CPU goes](gap-d6bf6024.svg)

[Matched stacks](flame-warm-d6bf6024.svg) and [CPU seconds](flame-warm-d6bf6024.csv)
use the same frame-pointer protocol as a7322aff below. Request 12
yielded 2,047 EGCL samples and 612 SBCL samples with median depths
57 and 32, 31 and seven unresolved leaves, and no reported sample loss.
Key interning went from 160 to 79 ms against 22 ms in SBCL. Of 78
earlier interning samples, 35 included %FIND-SYMBOL. None of the
39 new samples did. EGCL's T1 FIND-IN-TARGET-PACKAGE grew from
453 to 768 bytes including the fallback. SBCL's %INTERN used 352
bytes and %LOOKUP-SYMBOL 879 bytes. Static sizes cover different work.

Encoding association lists now accounts for 0.99 s of excess CPU.
Reading strings, keys, tokens and numbers together adds 1.08 s.
Collection across all phases adds 0.47 s.

## Updated main after the CLOS changes at a7322aff

![Extra main-thread user CPU by operation](gap-a7322aff.svg)

[Six fresh process groups](fresh-a7322aff.csv) rotated the release
build from 5a1c9c7d, the new build and SBCL through all six orders.
The first four groups ran alongside profiling on separate cores.
The timing process was interrupted after those groups. The last two
used the same CPUs and caches. Loading was outside the timed request.

| Fresh CL-JSON | 5a1c9c7d | a7322aff | SBCL |
|---|---:|---:|---:|
| Median seconds | 4.169 | 4.271 | 1.367 |
| Peak RSS in KiB | 368,094 | 367,176 | 135,878 |
| Idle RSS in KiB | 357,566 | 356,800 | 35,748 |

The paired elapsed change was +9.47% (95% bootstrap interval −10.46%
to +14.79%, 10,000 resamples, seed 430). This run cannot establish
a regression. EGCL took 3.12× SBCL, 1.54 seconds over the 2× target.

[Matched flamegraphs](flame-warm-a7322aff.svg) and
[phase times](flame-warm-a7322aff.csv) use the twelfth checked request
on CPUs 0–1. The EGCL build used frame pointers. There were 2,066
EGCL samples and 600 SBCL samples, median depths 57 and 32, with
21 and nine unresolved leaves respectively. Neither recording reported
lost samples. Decoding accounted for 1.48 extra CPU seconds, encoding
1.16 and collection 0.43.

Of 160 ms attributed to key interning in EGCL, about 72 ms were in
the compiler's keyword registry lookup and 70 ms under FIND-SYMBOL.
The registry hides names outside the current compilation world.
The package lookup checks the live entry and its status. SBCL spent
25 ms on this path. For number tokens, EGCL generated a 13,335-byte
T2 body with a separate 906-byte local function. SBCL generated
1,706 bytes for the parent. The callee contributed 72 ms in EGCL,
including character reads. Inlining alone cannot recover that whole cost.

## Should objects skip the survivor space?

In the [paired profile](flame-warm-fd8a5e8f.svg), 272 ms of CL-JSON
user CPU included forwarding a pointer during collection, counting
nested calls once. EGCL normally copies a live young cons into survivor
space, then promotes it if it survives the next collection. How much
of the second traversal could we avoid?

A private build logged [418 collections](cons-age-5a1c9c7d.csv) on the
main thread across three requests per application. At each collection
we compared the number of cons cells in survivor space on entry with
the number promoted. The table sums these counts for request two.
Some cells entered survivor space during the previous request.

| Application | In survivor space | Promoted | Share |
|---|---:|---:|---:|
| CL-JSON | 2,514,354 | 2,512,727 | 99.94% |
| CL-PPCRE | 802 | 284 | 35.41% |
| Babel | 117 | 101 | 86.32% |

![Changes in GC, cycles, elapsed time and resident memory](early-promotion-5a1c9c7d.svg)

[All 216 measurements](early-promotion-5a1c9c7d.csv) compare two private
policies separately with 5a1c9c7d and SBCL. Each batch used all six
orders of the three processes. After the first request we pinned the
application thread to the first CPU of its pair. The two batches ran
concurrently on CPUs 2–3 and 4–5. Each policy required room for the
whole used cons nursery in old space and excluded forced collections.

Promoting only cons cells increased CL-JSON collection time by 20% and
15%. Resident memory rose about 3% in CL-JSON, 2% in CL-PPCRE and 5%
in Babel. A promoted cons can still point to a young object. This
requires remembering a block of 32 cons cells for another scan.

Promoting cons cells and other objects together reduced CL-JSON GC
time by 19.5% and 20.5%, but user cycles fell only 1.3% in both runs.
The elapsed changes of −3.1% and −4.9% had 95% intervals spanning
zero (10,000 bootstrap resamples of the five warm pairs, seed 430).
The baseline took 4.275 and 4.325 s against 1.434 and 1.432 s in
SBCL, about 3× on this host. Even the trial took 3.915 and 4.208 s.
Babel GC rose from about 4–6 ms to 9 ms and RSS grew 7–8%.

A [separate lifetime check](short-lived-5a1c9c7d.csv) started with a
full collection. Each of 60 batches built a 100,000-element list,
requested a collection while the list was live, checked its length and
first element, then discarded it. With both groups promoted early,
final process RSS rose from 272,712 to 340,052 KiB. Repeating with
EGCL_AUTO_T2=0 gave 140,092 versus 203,992 KiB. These are residency
snapshots, not counts of reachable objects. The cost of keeping short-lived
objects in old space outweighs the case for changing the default.

## CL-JSON after grouped promotion at fd8a5e8f

![Paired application flamegraphs on the same time scale](flame-warm-fd8a5e8f.svg)

[Time by path](flame-warm-fd8a5e8f.csv) comes from one checked twelfth
request per implementation on CPUs 0–1. The profiles contain 2,205 EGCL
and 450 SBCL samples, scaled to 4.44 and 0.84 main-thread user seconds.
EGCL used frame pointers. Use the release measurements below for timing.

Separating collection from its callers leaves **1.72 extra seconds in
decoding**, 1.34 in encoding and 0.50 in collection. Within decoding,
object keys account for 551 ms of the difference, reading strings 399 ms,
numbers 318 ms and tokens 309 ms. Within encoding, association lists
account for 971 ms, including 323 ms under key string encoding.

Across both halves, stacks containing READ-CHAR, PEEK-CHAR, UNREAD-CHAR
or WRITE-CHAR account for 415 ms in EGCL and 30 ms in SBCL, excluding
collection and counting each sample once. Inlining and different stream
callbacks limit this comparison. These times overlap the phases above.

| x86-64 body | EGCL T2 bytes | SBCL bytes | Static call sites, EGCL / SBCL |
|---|---:|---:|---:|
| DECODE-JSON-STRING | 5,427 | 2,076 | 49 / 21 |
| CAMEL-CASE-TRANSFORM | 5,699 | 2,711 | 65 / 31 |
| ENCODE-OBJECT-MEMBER | 1,203 | 394 | 12 / 6 |
| %WRITE-CHAR / WRITE-CHAR | 1,279 | 359 | 12 / 2 |
| %READ-CHAR / READ-CHAR | 4,136 | 646 | 41 / 6 |

Call counts include cold paths. For example, EGCL checks each linked
accessor against its original binding. A hit loads the field directly,
yet the code can still spill and reload the stream around that check.
SBCL dispatches to a stream callback, so its wrapper size excludes work
performed in the callback. Removing all the guard calls would save much
less than the static counts suggest.

## Grouped promotions on Linux x86-64 at 72f14b71

![CL-JSON collection, user cycles and elapsed time](leaf-pages-72f14b71.svg)

Following the [object survival study](#how-long-do-young-strings-and-other-pointer-free-objects-survive),
we kept the promotion age and changed the destination. Strings and
doubles of up to 128 bytes leaving the leaf buffer can share a 4 KiB
mapping. An index for each page records which 16-byte positions start
objects. Mapping failure uses the original owned copy. The collector
still traces individual owners and releases the mapping with its last
live object.

[All 450 observations](leaf-pages-72f14b71.csv) include preliminary
64 KiB and 4 KiB trials, the revised index on 42f6d13c, and the final
build on 72f14b71. Each batch rotates two EGCL builds and SBCL through
six orders. Request one uses the CPU pair. Requests 2–6 pin the main
thread to the listed CPU. Separate batches on CPUs 2–3 and 4–5 ran
concurrently for the final build. TIME provides collection time and
allocation. A blank SBCL GC field means TIME omitted that number.

| Final warm comparison | CPU 2 | CPU 4 |
|---|---:|---:|
| CL-JSON collection time | −17.87% | −24.30% |
| CL-JSON user cycles | −7.52% | −6.71% |
| CL-JSON resident memory | −1.99% | −3.20% |
| CL-JSON elapsed, paired median | −7.08% | −18.64% |
| CL-PPCRE user cycles | +2.13% | −0.61% |
| Babel user cycles | +1.04% | −0.01% |

The CL-JSON elapsed intervals were −41% to +15% and −23% to +42%
(10,000 paired bootstrap resamples, seed 430). The host was busy.
Collection time and user cycles fell in all eight CL-JSON batches.
Elapsed time did not. Pooled warm medians on the final base were
3.315 s before, 3.076 s after and 0.900 s for SBCL. That leaves
3.42× SBCL and 1.276 s over the 2× target.

CL-PPCRE time deserves caution. Its paired median rose 24% on CPU 2
and fell 0.6% on CPU 4. Collection rose 15% and 10% on that workload,
where it accounts for roughly 20 ms. The earlier log parser trial
used 1.42% more cycles. Babel elapsed changed by −0.81% and +0.39%
on the final base. None of these controls establishes a speedup.

[Process accounting](leaf-cpu-42f6d13c.csv) on CPUs 0–1 compared
baseline, 4 KiB (after) and 64 KiB (large) on the earlier revision.
The 4 KiB build took a median 30 ms of system CPU per warm request
versus zero at 10 ms resolution before. Minor faults rose from 4
to 6,407. User-mode counters exclude these kernel costs.

The [sparse retention test](leaf-sparse.lisp) kept one string in
256 across 60 batches and checked all 6,000 survivors. After two
full collections at each checkpoint, [resident memory](leaf-sparse-72f14b71.csv)
ended about 35 MiB higher with 64 KiB regions. The 4 KiB build
ended 5.3 MiB below baseline on 42f6d13c and 5.1 MiB below on
72f14b71. This workload cannot bound worst-case fragmentation.

[Fresh-process checks](leaf-fresh-72f14b71.csv) used the standard
application driver on CPUs 2–3 and 4–5, running the two groups
concurrently. Across six orders the elapsed medians were 4.714 s
before, 4.841 s after and 1.299 s for SBCL. The paired change was
+0.37% (95% interval −20.92% to +22.55%). Peak RSS fell 2.14%
and idle RSS fell 4.95%. Fresh EGCL still takes 3.73× SBCL here,
2.24 s over target. Treat the change as a measured reduction in
collection cost and memory, with uncertain end-to-end timing.

## How long do young strings and other pointer-free objects survive?

The [matched profiles](flame-warm-2afa2b82.svg) on the tree merged at
42f6d13c put 654 ms of extra main-thread user CPU in collection. About
45 ms went to hash insertion below the old object registry while
scanning old pairs. Earlier disassembly at 9a925807
showed SBCL copying unboxed objects with a region cursor. EGCL adds
a registry entry per promoted object.

A diagnostic build copied pointer-free eden objects for eight collections
and promoted on the ninth. It tracked age by address, used 16 MiB
buffers to prevent overflow and kept forwarded aliases on dirty cards.
The [210 collections](leaf-age-42f6d13c.csv) cover two checked CL-JSON
requests. We traced main-thread writes to exclude worker collections.
Each row reports counts and bytes by collection age, starting at one.
No eligible object overflowed the buffer. This measures retention under
the modified policy. It cannot measure release speed or prove that every
retained object is reachable from live roots.

| Request | At second collection | Still copied at ninth | Retained | Bytes copied at ages 3–9 |
|---|---:|---:|---:|---:|
| 1 | 626,949 | 626,663 | 99.95% | 346,123,152 |
| 2 | 633,335 | 632,200 | 99.82% | 336,259,808 |

Each request had 105 collections. We followed objects first copied
in collections 1–97 through eight further collections within that
request. Counts never increased within a cohort. Delaying promotion
seven collections would avoid only 286 and 1,135 entries in these
groups, with more than 330 MB of further copying each time. The
default promotion age stays unchanged.

## Unwinding at 42f6d13c

![Cycles when skipping redundant packet swaps](unwind-42f6d13c.svg)

The [matched profiles](flame-warm-2afa2b82.svg) led to the list
encoder. Its x86-64 T2 code has 71 static calls, 20 to the control
dispatcher. SBCL has nine calls in the corresponding body. At offsets
0xd9–0xf1 SBCL saves the old binding and updates the thread-local
slot directly. At 0x114e–0x1165 EGCL requests unwind operation 7
and tests the returned destination. These serve different stages
of dynamic control.

Of 98 dispatcher leaf samples, 31 were unwinding and 23 entering or
leaving PROGV. We matched the JIT caller's return address to the call
through 0xa0(%r15) and read the operation loaded into EDX. Three
samples were unresolved. Nineteen samples were inlined packet swaps,
about 39 ms of 4.34 CPU seconds. Adjacent bindings often save the
same stack depth. In a separate build, 11,099,542 of the first
12 million preserved packets across three requests swapped with
themselves. Neither CL-PPCRE nor Babel reached 100,000 such transfers.

[Two three-way comparisons](unwind-42f6d13c.csv) isolated a guard
against self-swaps. It saved 4.19% and 3.33% of warm cycles validating
[550,000 fields with restarts](restart-rows.lisp). CL-JSON and
CL-PPCRE used slightly more cycles in both batches. CL-JSON RSS
changed by −0.01% and −1.27%. Paired elapsed changes of +3.22%
and −13.76% had bootstrap intervals spanning zero. Pooled warm
medians were 3.003 s before, 2.987 s with the guard and 0.975 s for
SBCL. The retained build is 3.08× SBCL, 1.05 s above the 2× goal.
The guard passed native tests and five differential Lisp files.
It stays out of the runtime given the application results.

## CL-JSON on 2afa2b82, merged unchanged as 42f6d13c

![Matched CL-JSON flamegraphs on request 12](flame-warm-2afa2b82.svg)

The [phase breakdown](flame-warm-2afa2b82.csv) separates collection
from caller time. In this diagnostic build with frame pointers, the
main thread used 4.34 user CPU seconds versus 0.76 for SBCL. Of the
3.58 s gap, 0.99 s was under association-list encoding, 0.43 s in key
decoding, 0.39 s reading strings and 0.65 s in collection. The two
profiles had 2,119 and 410 samples, including 17 and 9 unknown leaves.

### Rejected experiment with argument copies

ENCODE-OBJECT-MEMBER had 79 frame-pointer references in T1, 42 in T2
and 18 in SBCL. DECODE-JSON-STRING had 263, 217 and 51 respectively.
We skipped snapshots for argument results allocated during that
argument's evaluation. Existing lexical values kept their snapshots.
The first build lost the T2 specialization for multiplication with a
captured left operand. Accepting the shorter pattern restored it.
The corrected build passed default promotion, all 120 library files,
focused mutation cases and two self-hosted rebuilds.

The release bundle shrank by 282,192 bytes, but T2 member references
rose from 42 to 44. String decoding stayed at 217. Across 61 matched
named T2 bodies, code size fell by just 174 bytes. In the
[release comparisons](inputs-2afa2b82.csv), requests 2–6 used all
three implementations in rotating order after one initial request.
The first batch recorded EGCL JIT dumps for CL-JSON. The second
reversed the initial order and omitted dumps. CPU and instrumentation
changed together, so we cannot isolate their effects.

CL-JSON cycles changed by −1.83% and +1.49%, while resident memory
rose 3.74% and 1.94%. Paired median elapsed changes were −4.85%
and −0.47%, with wide bootstrap intervals spanning zero. Pooled warm
medians were 3.485 s before, 3.421 s in the experiment and 1.217 s
for SBCL. The retained build is 2.86× SBCL here, 1.05 s over target.
CL-PPCRE cycles fell 2.83% and 1.14%. Babel cycles fell 0.92% and
1.67% warm, but its first request rose 23.44% in the second batch.
The inconsistent CL-JSON result and memory cost outweighed the smaller
executable. The compiler change remains outside the release.

## Smaller T1 stack stores on x86-64 Linux

![Paired application cycles for two encoders on two revisions](stores-4adb8939.svg)

The [warm profile](flame-warm-186a4493.svg) led to the character I/O
paths. In the T1 disassembly of %WRITE-CHAR, 31 of 31 stores to nearby
frame slots used seven bytes. SBCL used the four-byte form for all
four nearby stores. Sharing the short load encoder with ordinary stores
reduced T1 %WRITE-CHAR from 1,077 to 1,011 bytes, %READ-CHAR from 2,678
to 2,534 and %GET-OUTPUT-STREAM-STRING from 1,636 to 1,543 on 0e7075be.
Those savings apply before promotion. On 4adb8939 the bundled executable
shrank from 60,225,488 to 59,805,360 bytes.

[Request data](stores-4adb8939.csv) include an initial request on each
CPU pair, then alternating requests pinned to one application CPU.
The first two batches tested a separate store encoder. The next two
tested the shared encoder with SBCL included in the rotation. Across
those two batches the warm CL-JSON elapsed medians were 2.887 s before,
2.936 s after and 0.867 s for SBCL. That leaves EGCL at 3.39× SBCL,
1.20 s above the 2× target. Timing was too variable to establish a
speedup. The last two batches repeated the shared change on 4adb8939.
CL-JSON used 0.90% and 0.76% fewer main-thread cycles, with paired
median RSS down 0.55% and 0.99%. CL-PPCRE cycles fell 1.16% and 0.15%.

Babel used 0.98% and 1.28% more cycles over requests 2–6. Two longer
repeats (batches 7–8 in the CSV) reproduced about 2.8% more retired
instructions during that interval. Over requests 7–12 the instruction
difference fell below 0.03% as both processes warmed up, while cycles
changed by −0.08% and +1.15%. The early penalty is repeatable on this
base. Its cause is unresolved.

## Fresh CL-JSON requests on merged main at 4adb8939

![Five-round CL-JSON time and allocation on main](phases-4adb8939.svg)

[Three fresh runs per Lisp](fresh-4adb8939.tsv) on each pair of CPUs
used the same pinned CL-JSON cache as the PR measurements below.
On CPUs 0–1 the medians were 3.582 s and 1.253 s (2.86×, 1.076 s
above the 2× target). On CPUs 2–3 they were 4.163 s and 0.828 s
(5.03×, 2.507 s above target). The two sets ran sequentially on a
busy host. The changing SBCL time alone accounts for much of the
spread. These runs do not isolate any effect of the concurrent changes.

[Separate phase measurements](phases-4adb8939.csv) on CPUs 0–1 show
the same EGCL allocation totals as on the PR head. Collection took
0.500 s of 3.528 s. Even without collection EGCL decoding took
1.616 s against 0.437 s for SBCL including collection. The ID
checksum and all three encoder comparisons passed.

## Fresh CL-JSON requests at 0e7075be

![CL-JSON time and allocation by phase](phases-0e7075be.svg)

[Fresh-process medians](fresh-0e7075be.tsv) across three runs per
Lisp were 4.251 s versus 0.933 s on CPUs 0–1 and 3.818 s versus
0.888 s on CPUs 2–3. That is 4.56× and 4.30× SBCL, leaving 2.385 s
and 2.042 s to reach twice SBCL's time. Peak resident memory was
about 360 MiB versus 133 MiB. Other cores were active in both sets.
These runs used PR head 0e7075be before the concurrent process and
FFI changes reached main.
The harness reused the existing pinned CL-JSON sources directly.
The cache lacked three unrelated compression and stream dependencies.

[Separate diagnostics](phases-0e7075be.csv) on CPUs 0–1 put 0.606 s
of the 4.278 s EGCL total in collection. Even excluding that time,
decoding took 1.902 s against 0.372 s for SBCL including collection.
The decoder allocated 90 MB less than SBCL. Encoding allocated
256 MB more. Allocation totals alone do not explain the gap.

The first four rows per Lisp sum five rounds. The last three each
encode one set of 20,000 records. All three produced identical text
of 1,320,395 characters. The generic row encoder allocated 114 MB
and the known-alist version 74 MB in EGCL. The standard benchmark
kept its original encoder and ID checksum.

## Direct LIST* construction

![Paired cycle changes for direct LIST* construction](list-star-186a4493.svg)

The [merged profile](flame-warm-186a4493.svg) attributed 41 ms of
key conversion to LIST*. The T2 camel-case transformer used 3,604
bytes and 217 frame references versus 2,711 and 83 for SBCL. EGCL
built a rest list, walked it to construct a reversed prefix, then
reversed that onto the last argument. Direct calls now evaluate the
arguments once in order and emit a cons per prefix element. A
two-argument T1 wrapper shrank from 380 to 335 bytes. In a nested
LIST example the body grew from 277 to 493 bytes.

[All 144 measurements](list-star-186a4493.csv) include unchanged
186a4493, the trial and SBCL. The six requests per batch cover all
execution orders. After request one, the main threads ran on CPU 2
then CPU 4 in the repeat. Each compiler comparison used six fresh
processes per implementation with empty caches on CPU 2 and reversed
the order on alternating runs. Other cores were active.

CL-JSON cycles fell 1.64% and 1.53%. Compiling Alexandria and CL-PPCRE
used 1.72% and 0.53% fewer cycles. Babel cycles changed by −0.40%
and +0.99%. Its elapsed time rose 1.06% and 2.95%. Paired elapsed
intervals from 10,000 bootstrap resamples included zero throughout.
Across ten warm requests the CL-JSON median was 2.769 s against
0.840 s for SBCL, **3.30×** and 1.09 s above twice SBCL's time.

## CL-JSON after integrating the profiler at 186a4493

![Twelfth checked CL-JSON request on merged EGCL and SBCL](flame-warm-186a4493.svg)

[Paired release runs](profiler-merge-186a4493.csv) compare c673a214
with the merged build, including the new terminal and profiler code.
EGCL's sampler was off. For requests 2–6, median paired CL-JSON cycles
changed by +0.85% and −1.22%, instructions by +0.43% and −1.38%.
Resident memory rose 2.71% and 2.45%. CL-PPCRE cycles rose 0.34% and
2.55%, Babel cycles changed by −0.01% and +0.28%. Each batch alternated
two persistent processes and pinned their main threads after request
one. The repeat reversed the starting order and moved from CPUs 2–3
to 4–5. Other cores were busy during part of the comparison.
CL-JSON elapsed changes of +13.78% and −2.40% were inconclusive.

[The profile breakdown](flame-warm-186a4493.csv) uses one separate
request per implementation with native frame pointers in EGCL.
Decoding accounted for 1.207 s of the sampled CPU gap, including
0.378 s in keys and 0.325 s reading strings. Encoding added 0.935 s
and collection 0.539 s. One stack in each recording lacked the request
root. These individual profiles locate work under variable load.
Use repeated release runs to compare application speeds.

## Reusing binary method history at c673a214

![Log field extraction before and after receiver history reuse and on SBCL](flame-receiver-c673a214.svg)

[The log parser](log-fields.lisp) loads after workloads/ppcre/run.lisp.
Call `(bench-app::check-response-fields)` for 100 passes over 1,000
preformatted lines. Each pass scans two fields per line, parses them
in place and contributes to checked totals. Six requests after ten
warmups used 1.46, 1.24 and 0.28 main-thread user seconds respectively.
The stacks include 118, 91 and 4 samples missing the workload root.

Before this change, SCAN went through a second cache even after EGCL
had proved that only the receiver affects selection. SBCL's 475-byte
effective method had one static call. EGCL's general T1
%CACHED-APPLICABLE alone had 39 in 4,352 bytes. Reusing the existing
receiver history reduced samples under that function from 80/727 to
15/613. The side-table lookup %PROFILE-EXTRA fell from 36 samples to
zero. Most scanner work remains.

[Unprofiled pairs with hardware counters](receiver-c673a214.csv)
alternated checked requests in two persistent processes per workload.
The second batch reversed starting order. Main threads were pinned
after request one to CPU 2 then CPU 4. Median paired changes over
requests 2–6 follow in batch order. Negative numbers mean less work.

| Workload | Instructions | Cycles | Elapsed |
|---|---:|---:|---:|
| Log fields | −22.2%, −10.1% | −24.8%, −13.9% | −25.2%, −13.6% |
| CL-PPCRE | −4.1%, −4.1% | −5.2%, −5.6% | −17.1%, −5.3% |
| CL-JSON | −0.3%, −0.3% | −1.4%, −0.9% | −1.8%, +8.5% |

Only the second log field batch excluded zero in a 95% paired
bootstrap interval for elapsed time (−18.6% to −11.2%, 10,000 resamples).
CL-JSON remains about 3.19× SBCL in the longer post-merge comparison.
A separate PARSE-INTEGER experiment changed direction between fresh
processes and was discarded.

## Why hot library code stayed in T1 at 430b91c4

![Twelfth request with default and broader T2 selection and SBCL](flame-retention-430b91c4.svg)

**Keep the default selection rule.** The image builder saved compiler
data for 3 of 247 named sequence functions and 27 of 186 numeric
functions. The rest could run indefinitely without becoming T2
candidates. A private build retained both families up to 384 Core
operations each, covering 244 and 185 functions respectively. It
increased the executable from 58,547,456 to 60,409,680 bytes.

[Diagnostic builds](coverage-430b91c4.csv) logged selection during
image construction, heat at input boundaries and installed names in
the JIT map. Heat can exceed the threshold between observations.
After 12 CL-JSON requests, sequence and numeric T2 names rose from
7 to 68. Newly covered names accounted for 335 ms of T1 leaf time in
the earlier default profile. This measures opportunity, not savings.
On x86-64, %JOIN grew from 3,523 bytes and 161 frame references in
T1 to 3,663 bytes and 210 in T2. SBCL's string concatenation helper
used 846 bytes and five RBP references. The EGCL helper handles
several result types. %CHAR-UPCASE shrank from 701 to 374 bytes
but still had five static calls against zero in SBCL's 122 bytes.

[Release pairs](retention-430b91c4.csv) excluded diagnostic logging.
Each batch alternated two persistent processes for 12 checked requests.
The first used CPUs 2–3, the repeat 4–5 with opposite starting order.
After request one the application thread was pinned to the first CPU
of each pair. The table shows median paired changes for requests 7–12.
Intervals resample the six pairs 10,000 times with seed 430. They
describe within-process variability, not independent launches.

| Application | Elapsed on 2–3 (95% interval) | Elapsed on 4–5 (95% interval) | Main thread cycles, both batches |
|---|---:|---:|---:|
| CL-JSON | +2.5% (+0.7 to +6.2%) | −2.0% (−18.2 to +10.9%) | +4.3%, +2.4% |
| CL-PPCRE | +2.0% (+0.4 to +5.4%) | −1.0% (−3.4 to +2.2%) | +3.9%, −0.9% |
| Babel | −8.2% (−59.9 to +9.2%) | −1.7% (−2.7 to +0.04%) | −5.1%, −1.9% |

CL-JSON branch misses rose 14.5% and 13.8%. Resident memory rose
on every workload. Separate [frame-pointer profiles](flame-retention-430b91c4.csv)
on CPUs 0–1 put 0.447 s in T1 and 1.027 s in T2 outside GC for the
trial. The default took an unusually high 3.94 s of main-thread user
CPU compared with 2.50 s earlier. Concurrent work on other cores
and variable machine load limit comparisons of individual profiles.

## How much does promotion help?

![Elapsed times over twelve requests in each process](tiers-7202cce8.svg)

Across requests 7–12, default EGCL took **2.483 s** for CL-JSON,
versus **3.022 s** with T2 disabled and **0.777 s** for SBCL.
Automatic promotion saved 18% against T1 alone. EGCL still took
3.19× as long as SBCL, leaving 0.928 s to remove to reach 2×.
CL-PPCRE and Babel took 14% and 31% less time with promotion.

The [interleaved runs](tiers-7202cce8.csv) used PR head 7202cce8
on CPUs 4–5. Each application had three persistent processes, one
per configuration. Each group of six requests used all six execution
orders, with an input boundary after each checked result. T2 counts
come from the JIT map after the boundary and include setup. Other work
ran on separate cores. The [earlier sequential runs](tiers-sequential-7202cce8.csv)
on CPUs 2–3 saw a large shift in SBCL timings, so the chart uses the
interleaved comparison. These warm medians are separate from the
fresh-process benchmark.

![Twelfth checked CL-JSON request on merged main and SBCL](flame-warm-430b91c4.svg)

On merged main 430b91c4, [request 12](flame-warm-430b91c4.csv)
took 2.50 vs 0.60 seconds of main-thread user CPU with native EGCL
frame pointers on CPUs 0–1. The [leaf samples](tier-share-430b91c4.csv)
put 0.676 s directly in T1 and 0.659 s in T2 outside collection.
Only about 5 ms of T1 time had a corresponding T2 name in the JIT
map. Names can alias or be reused, and absence alone cannot explain
why a function stayed in T1. The hottest T1 names included sequence
joining, bounds handling and numeric comparison. Object key handling
accounted for 0.272 s of the 0.838 s decoding gap.

## CL-JSON at d433e9a0

![Matched CL-JSON flamegraphs for EGCL and SBCL](flame-registry-d433e9a0.svg)

The latest [fresh requests](registry-d433e9a0.csv) took a median
**2.687 s vs 0.808 s** on CPUs 2–3. EGCL needs to save another
**1.071 s** to reach twice SBCL's time. Six groups covered all
execution orders. In the data, mark is 4b4e243a and sync is d433e9a0.
The prior build slowed from 2.63–2.82 s in the first three groups
to 3.67–4.32 s in the last three. Some runs overlapped profiling
or compilation on other cores. The apparent 15% paired improvement
is unreliable. CL-PPCRE and Babel showed small paired increases
(+1.2% and +0.4%) with wide intervals spanning zero.

The [phase breakdown](flame-registry-d433e9a0.csv) measures main-thread
user CPU for one checked warm request per implementation on CPUs 0–1.
With native frame pointers, 1,212 of 1,215 EGCL samples and 391 of
393 SBCL samples included the request root. Each stack contributes
once to the top-level totals. Decoding explains 0.821 s of the
1.860 s difference, including 0.233 s in object keys and 0.207 s
reading strings. Encoding adds 0.618 s, including 0.466 s under
association lists. Collection across all callers adds 0.391 s.

## Short dynamic bindings at d433e9a0

The CL-JSON flamegraph above includes 55 ms in PROGV name validation.
On x86-64, EGCL emits a 2,050-byte T1 validator with 19 static call
sites, then walks both lists in the control helper. SBCL checks names
while setting up the bindings. Its 427-byte ASSERT-DYNBINDABLE-SAFE
has five static call sites. The functions cover different work.

A private x86-64 build used the existing symbol read cache to recognize
bound heap symbols during the runtime walk. A miss, keyword adoption,
an unbound variable or a long list kept the Lisp validation path.
Nested and repeated names passed 5,000 rounds and the PROGV module
matched SBCL under both T1 and T2.

[Two batches of four alternating pairs](bind-lists-d433e9a0.csv) used
opposite starting orders after one warmup per process. Mean paired
CL-JSON cycles fell 1.36% and 1.22%, but elapsed time changed by −1.86%
and +7.31%. CL-PPCRE cycles changed by −1.97% and +1.30%, and Babel
by −6.32% and +11.23%. With no repeatable elapsed win, the extra
control operation stayed out of the compiler and runtime.

## Full collections after a checked request

![Full collection times before and after checking marks first](mark-8c551e6d.svg)

Checking the mark set before resolving a shared object's owner saved
**24% and 25% after Babel** in two batches. This measures forced full
collections. The [fresh application runs](mark-8c551e6d-fresh.csv)
showed no clear change in elapsed time. CL-JSON still took **3.38×**
as long as SBCL, about 1.10 seconds above the 2× target.

| Fresh request, median ms | 8c551e6d | Mark first | SBCL | Paired change (95% interval) |
|---|---:|---:|---:|---:|
| CL-JSON | 2706 | 2701 | 800 | −0.9% (−13.0 to +31.4%) |
| CL-PPCRE | 539 | 539 | 114 | +0.1% (−0.6 to +1.1%) |
| Babel | 200 | 201 | 34 | +0.2% (−0.9 to +14.6%) |

Each group used one of the six orders of the three builds. Intervals
resample six paired percentage changes 10,000 times and take the
2.5th and 97.5th percentiles of the median. With so few groups,
the estimates are imprecise. [Warm runs](mark-8c551e6d-warm.csv)
also showed no consistent win across two batches of four pairs.

For the [collection timings](mark-8c551e6d-full.csv), discard warmup
group zero. The first batch timed a single collection on CPUs 6–7.
The repeat on CPUs 2–3 averaged five and reversed the order.
CL-JSON and CL-PPCRE both had higher paired medians in the repeat
(+5.7% and +7.7%), with intervals spanning zero.

The [sharing check](mark-8c551e6d-graphs.csv) used a million slots
pointing cyclically into a pool of one-element vectors holding their
indices. Each process warmed up twice, then timed a full collection
and checked alias identity and the last payload in all six groups.
At 32 owners the paired median fell 33%. At 100,000 and 200,000
owners the intervals included zero.

## Full suite at 8c551e6d

![Elapsed time, peak and retained memory across fourteen workloads](comparison-8c551e6d.svg)

All [28 rows](comparison-8c551e6d.tsv) passed three fresh runs on CPUs 0–1.
EGCL led on four workloads including Ironclad compilation. SBCL
used less memory after collection on all fourteen. The full cold
suite passed and all 25 self-host modules matched SBCL in T1 and T2.

**CL-JSON took 2.625 s versus 0.791 s, or 3.32× SBCL.** Closing the
gap to 2× would save another 1.043 s. Idle RSS was 352 versus 35 MiB.
The earlier [c07a5414 suite](comparison-c07a5414.tsv) measured 4.252 s
for EGCL. These sequential suites ran under different host loads.
The paired controls below isolate the latest allocator change.

### CL-PPCRE compilation recheck

The only EGCL median above the c07a5414 suite was CL-PPCRE compilation,
up 30.3%. The three times were 0.765, 1.263 and 1.375 s. In a separate
[recheck with empty caches](compile-recheck-8c551e6d.csv), all six
execution orders gave medians of 643 ms at c07a5414, 632 ms at
8c551e6d and 930 ms for SBCL. The median paired change was −1.65%
with a 95% bootstrap interval of −3.05% to +8.55% (10,000 resamples,
seed 58). The apparent slowdown did not repeat.


## Instance allocation at 8c551e6d

![Application elapsed time relative to SBCL](gap-8c551e6d.svg)

**CL-PPCRE improved by 2.1% in paired runs. CL-JSON stayed near
3.36× SBCL.** The first CL-JSON request took 2.691 seconds, leaving
1.09 seconds to remove to reach 2× SBCL in this batch. Both EGCL
builds ran much faster than in the previous session. Only compare
revisions measured together.

| First checked request | f63d1ea1 | 8c551e6d | SBCL | Median paired change (95% interval) |
|---|---:|---:|---:|---:|
| CL-JSON | 2.680 s | 2.691 s | 0.801 s | +1.19% (−3.83% to +2.41%) |
| CL-PPCRE | 550 ms | 535 ms | 116 ms | −2.07% (−9.22% to −1.03%) |
| Babel | 201 ms | 200 ms | 35 ms | −0.36% (−1.03% to +62.04%) |

[Fresh runs](layout-f63d1ea1-fresh.csv) used all six execution orders on
CPUs 0–1. Intervals use 10,000 paired bootstrap draws (seed 58).
Babel varied widely. CL-JSON median idle RSS went from 350 to 348 MiB.
The cache costs 128 bytes per allocator. CL-JSON allocated the same
1,080,651,040 bytes per warm request.

### Why construction was expensive

The string stream constructor in SBCL bumps an allocation pointer
and stores a known header. The EGCL T2 constructor called the runtime
for both the character buffer and the stream. The runtime hashed the
layout number to check the size of every instance, including conditions
and restarts. Each allocator now saves 16 recent layout and size pairs.
An exact hit skips hashing. A collision consults the original table.
The encoded size includes any trailing untraced words.

The [matched flamegraphs](flame-layout-f63d1ea1.svg) and
[phase totals](flame-layout-f63d1ea1.csv) cover one warm request per
implementation on CPUs 2–3. Both EGCL runs took 2.49 main-thread user
seconds. SBCL took 0.61. The aggregate constructor fell from 21 of
1,221 samples to 16 of 1,460. Seven samples in hashing below it fell
to zero. These small counts support the assembly finding but give an
imprecise estimate of time saved. Decoding still accounts for 0.84 s
of the gap, encoding 0.62 s and collection 0.40 s.

[Warm counters](layout-f63d1ea1-warm.csv) used four alternating pairs
after a checked warmup per process. Reversing the starting order on
CPUs 2–3 gave a second check.

| Mean paired cycle change | CPUs 0–1 | CPUs 2–3 |
|---|---:|---:|
| CL-JSON | −1.27% | −0.52% |
| CL-PPCRE | −2.06% | −1.89% |
| Babel | −0.64% | +2.23% |

The independent [restart workload](restart-rows.lisp) checks the
sum of validated fields. At 1.1 million rows, median time fell from
166.2 to 155.8 ms against SBCL's 37.7 ms. The median paired change
was −5.23% (−12.65% to −2.41%). At 110,000 rows it was −6.18%
(−14.62% to +0.06%). [All row samples](layout-f63d1ea1-rows.csv)
use CPUs 4–5 and six execution orders after a warmup.


## Condition handlers and local exits at f63d1ea1

![Paired elapsed changes and allocation](handlers-850901eb.svg)

**Parsing 500,000 fields took 190 ms before and 131 ms after.** SBCL took
22 ms, leaving a 6× gap. All six pairs improved. In CL-JSON each warm
round trip saved 25.6 MB (2.3%). Neither application's elapsed time
changed conclusively. The first-request CL-JSON median was **4.44× SBCL**.
Reaching 2× in this batch would require saving another 2.67 seconds.

| First checked request | 850901eb | f63d1ea1 | SBCL | Median paired change (95% interval) |
|---|---:|---:|---:|---:|
| CL-JSON | 5.297 s | 4.867 s | 1.096 s | −10.4% (−16.4% to +6.4%) |
| CL-PPCRE | 891 ms | 988 ms | 235 ms | +8.7% (−1.1% to +23.0%) |

The apparent CL-PPCRE slowdown did not repeat on the second request
across six new process pairs. Mean paired CPU cycles rose 0.11% and
instructions fell 2.49%. CL-JSON cycles fell 1.35% and instructions
fell 1.04%. Timing varies substantially on this shared host.

### Where the remaining time goes

[Matched flamegraphs](flame-handlers-f63d1ea1.svg) · [Phase data](flame-handlers-f63d1ea1.csv)

One warm request took 4.29 seconds of main-thread user CPU in EGCL
and 1.10 in SBCL. Decoding accounts for **1.49 seconds of the gap**,
including 0.48 seconds in object keys and 0.37 in string reading.
Encoding adds 1.13 seconds, mostly in association lists. Collection
adds another 0.51 seconds. These estimates scale 2,055 EGCL and 648
SBCL samples to measured CPU time. The chart reuses the earlier
850901eb profile for context. Use the paired runs above to judge changes.

### What the profiles showed

On the [previous profile](flame-restarts-58bd6989.svg), control and
value packet helpers appeared on 301 ms of encoding stacks and 167 ms
of decoding stacks, counting each stack once outside GC. The list
encoder protects a test for association lists with IGNORE-ERRORS.
Even a successful test used to build handler closures and captured
cells. SBCL keeps landing information on the stack. EGCL now reuses
the handler cluster as the private catch tag. When a local exit can
safely pop intervening catches, the compiler emits those pops and a jump.

| Live x86-64 handler code | Bytes | Static call sites |
|---|---:|---:|
| Original EGCL | 2,535 | 35 |
| Shared cluster only | 1,774 | 28 |
| With direct exits | 1,626 | 23 |
| Corresponding SBCL handler | 528 | 3 |

These counts describe individual compiled bodies. They exclude the
original separate 594-byte exit closure. Inlining and code boundaries
differ between implementations.

### Controls and samples

[Fresh samples](handlers-850901eb-fresh.csv) cover all six execution orders
after setup. The revision labelled handler is the candidate in each trial.
The chart uses the combined trial. It shows medians of within-group
ratios with percentile intervals from 10,000 paired resamples (seed 58).
The handler-only trial gave −6.4% for CL-JSON and −11.6% for CL-PPCRE.

[Warm counters](handlers-850901eb-warm.csv) follow one checked warmup.
Two persistent batches used four alternating pairs each with opposite
starting orders. Relaunch rows use new processes per pair.

| Mean paired change in main-thread cycles | Handler only, CPUs 2–3 / 4–5 | Combined, CPUs 2–3 / 4–5 |
|---|---:|---:|
| CL-JSON | +1.0% / +1.2% | −3.0% / +3.3% |
| CL-PPCRE | +2.3% / +1.9% | +3.8% / +1.1% |
| Babel | −3.0% / −3.1% | +0.2% / −3.6% |
| Quantity parsing | −23.5% / −22.1% | −26.6% / −30.9% |

The [quantity test](parse-quantities.lisp) calls `(check-quantities 500000)`
with 10% invalid fields and checks a sum of 22,700,000. Its
[six warm groups](handler-quantities-850901eb.csv) use all execution
orders on CPUs 4–5 after one warmup. Allocation fell from 154.4 to 34.4 MB.
This isolates the handler cost and does not predict whole-application speed.

## Small T1 frames at f63d1ea1

![Paired main-thread cycles](small-frames-f63d1ea1.svg)

**Dropped the trial.** In the decoding profile, key conversion took
359 ms in EGCL and 56 ms in SBCL. EGCL's LOWER-CASE-P stored the result
of a call and immediately copied it to another stack slot. SBCL used
one frame reference and no calls in 118 bytes. EGCL used 19 frame
references and three static calls in 232 bytes.

A private build applied the existing slot reuse pass to small prebuilt
functions and reserved an environment slot only when present. It reduced
LOWER-CASE-P to 15 frame references in 207 bytes and CHAR-UPCASE from
51 references to 44. The executable shrank by 155,408 bytes.

[All 30 application pairs](small-frames-f63d1ea1.csv) followed one
checked warmup per process. In persistent processes CL-JSON averaged
17.5% less elapsed time but only 0.81% fewer main-thread cycles.
After relaunching processes for each pair and pinning the main thread
to CPU 0, the median went from 2.680 to 2.692 s. Instructions fell
1.18% but cycles were flat. CL-PPCRE cycles fell in both batches.
Babel cycles rose 2.33% in the second batch and median time rose from
200 to 262 ms. Allocation matched within each pair.

[Startup samples](small-frames-f63d1ea1-start.csv) include process
launch, compiling a summation function, checking 499500 and exit on
CPU 2. Group zero warms the file cache. The trial passed bootstrap,
88 library cases, template tests, default promotion and three targeted
recovery tests on Linux x86-64. The full cold and self-host suites
passed on f63d1ea1 before this experiment.

## Clean build recheck of 850901eb

![Six fresh CL-JSON comparison groups](restart-clean.svg)

**CL-JSON allocated 7% less. Elapsed time remains inconclusive.**
The [fresh observations](restart-clean-fresh.csv) put EGCL at
3.76× SBCL on CPUs 2–3. Reaching 2× would require saving another
2.386 s per request at these medians. The trial ran faster in two
groups and slightly slower in the other four.
Separate medians favor the trial by 2%, while the median change
within groups was +0.33% (95% paired bootstrap interval −8.25%
to +0.62%, 10,000 draws, seed 58). CL-PPCRE changed by −0.81%
(−24.37% to +81.73%) and remained 4.86× SBCL.

The [four warm pairs](restart-clean-warm.csv) on CPUs 0–1 reproduced
the 83,200,640-byte saving exactly. CL-JSON cycles averaged 0.50%
higher, reversing the small decreases in the earlier builds. Median
elapsed rose from 4.363 to 4.479 s. CL-PPCRE and Babel cycles fell
1.05% and 0.88%. Row validation allocated 44.7% less and used
16.8% fewer cycles. Its separate elapsed medians rose from 319 to
339 ms, despite three of four pairs being faster. Other verification
ran on different cores of the same host.

Use this clean comparison for the restart change. The earlier trial
reused a bootstrap executable that predated the new restart protocol.
The application loaded the new code, but cold macro expansion failed
when the old helper received a private tag. Rebuilding 58bd6989
and 850901eb in separate empty trees reproduced the expected 42 and
43 from the cold condition test. The frame-pointer builds used for
the CPU profiles were compiled separately and include the matching
helper in the trial.

## Cons forwarding experiment at 850901eb

At 0x40bc3d and 0x40bc47 SBCL 2.6.11 stores the destination in the
old CDR and a marker in the old CAR. EGCL loads a separate forwarding
word at 0x45de85. A private build kept a side bitmap to distinguish
ordinary list data from copied cells and stored destinations in the
evacuated CDR. For a full 4 MiB nursery this cuts forwarding storage
from 2 MiB to 32 KiB.

[Two groups of four alternating warm pairs](cons-forwarding-850901eb.csv)
used opposite starting orders. CL-JSON cycles fell 1.48% on CPUs 0–1
and 1.86% on CPUs 2–3. Median elapsed rose from 3.220 to 3.251 s and
from 2.592 to 2.819 s. Mean paired collection time changed by −4.64%
and +3.54%. CL-PPCRE cycles rose 0.41% and 0.44% despite about 28%
less time in collection. Babel cycles changed by −5.27% and +9.29%.
The prototype passed 44 heap tests with one ignored. The mixed results
leave the original collector in place.

## Buffered input experiment at 850901eb

In the matched profiles, read, peek and write character paths
accounted for 365 ms in EGCL and 45 ms in SBCL, excluding collection
and counting nested calls once. SBCL's string input callback takes
128 bytes, including error paths. Its common path reads the cursor,
source and end, checks the boundary, advances the cursor and fetches
the character. The EGCL functions also handle optional arguments,
stream resolution, refill and fallback to other stream types.

A private build separated the common buffered read and peek paths
from the other cases. T2 READ-CHAR shrank from 2,707 to 1,699 bytes
and PEEK-CHAR from 3,908 to 1,705, excluding the new fallback bodies.
The three stream library comparisons passed. In [four alternating
warm pairs on CPUs 2–3](buffered-850901eb.csv), CL-JSON instructions
fell 0.50% and cycles fell 0.62%. Median elapsed went from 2.518 to
2.521 s. CL-PPCRE cycles rose 0.34% and Babel cycles fell 1.52%.
Their elapsed medians rose from 0.776 to 1.014 s and 0.342 to
0.436 s respectively. The split stayed out of the runtime.

## CL-JSON gap after 850901eb

![Main-thread CPU gap by phase and individual cost](gap-850901eb.svg)

The [matched samples](flame-restarts-58bd6989.csv) put 47% of the gap
in decoding and 35% in encoding. The largest individual cost was
collection. The chart partitions time by call path, so it counts
collection only once. These are CPU estimates from the private tag
trial that became 850901eb. See the fresh elapsed results below.

One candidate shared across paths was dynamic variable access.
In ACCUMULATOR-ADD-KEY, SBCL indexes the thread with an offset
from the symbol. T2 probes a 32-entry table and calls a helper
on a miss. The T2 body has 2,223 bytes and 84 explicit frame or
stack references versus 390 bytes and nine in SBCL. These are
static counts from objdump on the profiled code.

[Diagnostic counters](control-counts-850901eb.csv) on CPUs 2–3
separate operations sharing that helper. They cover the second checked
request, excluding load and warm-up. Of 5.80 million runtime reads,
2.30 million involved pinned symbols, 2.30 million found an empty
slot and 1.20 million found a different symbol. The helper also
handled 4.71 million CDR stores. The entire symbol helper and cons
store together accounted for about 132 ms in the uninstrumented
profile. Fixing collisions alone would address only part of that.


## CL-JSON restart transfers against 58bd6989

![Matched CL-JSON profiles before and after private restart tags, and SBCL](flame-restarts-58bd6989.svg)

**7% less allocation, no clear elapsed win.** CL-JSON tries an array
encoder before recovering through a restart for association lists.
Passing the selected clause and arguments through a private catch tag
saves 83.2 MB per warm request (1,189,451,680 to 1,106,251,040 bytes).
It removes captured cells and transfer functions from RESTART-CASE.
Ordinary RESTART-BIND still invokes its function.

The [phase counts](flame-restarts-58bd6989.csv) estimate main-thread
user CPU from one checked warm request per build, with EGCL frame
pointers enabled. Encoding fell 125 ms, including 77 ms in error
handling outside the alist encoder. Decoding rose 118 ms. The full
profiles took 4.49, 4.50 and 0.86 CPU seconds. Sampling cannot tell us
whether the decoding increase is repeatable. Decoding accounts for
1.71 s of the remaining gap, including 0.54 s processing keys and
0.41 s reading strings. Parent rows include their children. GC has
its own row in the CSV and appears under callers in the flamegraphs.

[Fresh process measurements](restarts-58bd6989-fresh.csv) cover all six
orders of main, trial and SBCL 2.6.11. Seconds are separate medians of
the first checked request after loading. Change is the median of the
six within-group trial/main ratios minus one. Intervals use the 2.5th
and 97.5th percentiles of 10,000 paired bootstrap draws (seed 58).

| Application and CPUs | Main | Private tags | SBCL | Change (95% interval) | Trial/SBCL |
|---|---:|---:|---:|---:|---:|
| CL-JSON 0–1 | 5.299 | 5.387 | 1.320 | +9.9% (−16.4 to +35.8%) | 4.08× |
| CL-JSON 10–11 | 7.377 | 7.128 | 2.401 | +1.4% (−9.8 to +6.3%) | 2.97× |
| CL-PPCRE 0–1 | 1.399 | 1.296 | 0.226 | +0.4% (−18.8 to +79.0%) | 5.74× |

[Warm counters](restarts-58bd6989-warm.csv) cover four alternating
pairs after a warm-up. Across CPUs 0–1 and 2–3 (tags and tags-repeat),
CL-JSON used fewer cycles in all eight pairs, averaging 2.2% and 2.6%
less. CL-PPCRE averaged 3.1% and 1.5% fewer cycles. Babel averaged
1.2% fewer then 12.2% more, including one 56.7% increase. Neither
control changed allocation. The earlier values and direct experiments
kept transfer functions and saved only 32 and 56 MB on CL-JSON.

The independent [row validation probe](restart-rows.lisp) checks
1,100,000 fields with two recovery choices. Load the file and call
`(validate-rows 1100000)` for a total of 54,450,000. Its median fell
from 412 to 328 ms across four warm pairs. Allocations fell from
432,800,048 to 239,200,048 bytes and mean paired cycles fell 21.1%.
This isolates restart costs. It cannot predict application speedups.
BOUNDED-FIELD shrank from 5,393 to 4,750 bytes of T1 code and from
65 to 58 static calls. SBCL used 530 bytes and reserved stack space
for two restart records. EGCL still allocates those records on the heap.

## CL-JSON allocation at 58bd6989

![Where the two implementations allocate memory](alloc-58bd6989.svg)

The [allocation counters](alloc-58bd6989.csv) point to encoding.
Over five rounds it allocated 338.8 MB more in EGCL. Decoding
allocated 48.3 MB less despite taking more CPU in the earlier
matched profile. Allocation measures bytes created, including
short-lived objects. It does not measure retained memory or time.

On CPUs 4 and 5 after one checked warm-up, the phase probe read
EGCL-PRIM:CLOCK 5 or SB-EXT:GET-BYTES-CONSED around the four forms
in [each round](workloads/json/diagnostics.lisp). Both passed the ID
sum check. The encoder probe used a separate warmed process per Lisp.
It compared the original encoder, ENCODE-ROWS with ENCODE-JSON, then
ENCODE-ROWS with ENCODE-JSON-ALIST. The fourth variant wrote each
row directly with WITH-OBJECT and ENCODE-OBJECT-MEMBER, skipping the
per-row temporary output stream. Every variant matched the original
text in all three runs. None of these substitutions change the timed
benchmark.

For 20,000 rows, selecting the encoding dynamically cost an extra
54.7 MB in EGCL versus 17.0 MB in SBCL, comparing generic rows with
known alists. CL-JSON first tries to encode a list as an array and
can use a restart to switch to an object. The comparison includes
the failed attempt, generic dispatch and condition handling. It
does not isolate any one of those costs.
## Skipping nonmoving values during collection at 58bd6989

![Early tag checks in two groups](gc-filter-58bd6989.svg)

The paired CL-JSON profiles at 84751b79 put 576 ms in collection
versus 125 ms for SBCL. On x86-64 SBCL checks the low bits of each
field in heap_scavenge before calling scav1. EGCL called the object
copier for every field outside the cons nursery, including fixnums
and old list pointers. A private trial checked tags in the scanner.

Separate main-thread instruction samples on CPUs 4 and 5 used a period
of 200,003 instructions on the second checked request. Samples in
Copies::forward_slot fell from 2,064 to 1,397 and Objects::source
from 1,975 to 1,187. Across the entire request the counts were
171,867 and 172,066. Inlining moved some work between functions.

In [eight pairs per application](gc-filter-58bd6989.csv), CL-PPCRE
used fewer cycles in every pair. Its elapsed results disagreed across
groups. CL-JSON cycles fell less than 0.5% in both groups and Babel
cycles rose 10.06% in the second. The trial stayed out of the runtime.
## Control helper experiments at 58bd6989

![Control helper trials across three applications](control-58bd6989.svg)

The [72 observations](control-58bd6989.csv) compare each trial with its
own unchanged build. Moving PROGV scratch space into a separate routine
reduced the x86-64 control helper’s stack reservation from 1,112 to 536
bytes. The initial 7.42% reduction in CL-PPCRE cycles disappeared on
58bd6989. CL-JSON used about 1.3% fewer cycles on both revisions, but
the elapsed change went from −3.83% to +1.87%.

Checking owners before popping records and skipping self-swaps of
delivered values brought the reservation down to 264 bytes. Against
unchanged 58bd6989, CL-JSON elapsed time fell 5.84% and CL-PPCRE fell
2.83%, while Babel rose 30.78%. Babel cycle changes ranged from −34%
to +20%. With that spread and only four pairs, the results do not
establish a repeatable elapsed win. Neither trial is in the runtime.

Each pair alternated execution order in two persistent processes after
one warm-up. The chart reports mean percentage changes within pairs.
Linux x86-64 user counters cover the application thread on CPUs 0 and 1.
Other tests ran concurrently. These are EGCL comparisons only. The
[matched SBCL profile](flame-84751b79.svg) below remains the reference
for the CPU gap.

## Where merged main spends time at 84751b79

![CL-JSON main thread flamegraphs for EGCL and SBCL](flame-84751b79.svg)

The [matched CPU profiles](flame-84751b79.csv) on CPUs 4 and 5 put
the second checked request at 3.63 s for EGCL and 0.81 s for SBCL.
That is 4.48× in main-thread user CPU, leaving 2.01 s to reach twice
SBCL on this measure. The elapsed target uses separate unprofiled
runs. Decoding accounted for 1.274 s of excess CPU, encoding 1.056 s
and collection 0.451 s. Excluding collection, EGCL sampled 1.143 s
directly in T1 and 0.956 s directly in T2. These tier totals span
the phases above. The frame-pointer build and SBCL yielded 1,746
and 428 samples, with 20 and 8 unresolved leaves respectively.

[Separate instruction samples](instruction-84751b79.csv) on the same
cores used cpu_core/instructions/upp with period 200003 on the main
thread. Of the 130,421 additional EGCL samples, 67,364 were outside
the mapped Lisp bodies. This includes native helpers, collection and
unresolved addresses. The control and symbol cell helpers alone had
9,486 and 6,394 samples. The x86-64 control dispatcher saves five
callee-saved registers in addition to the frame pointer, reserves
1,112 bytes and selects one of 18 operations through a jump table.

Inside generated code, EGCL had 26,125 explicit stack moves versus
3,232 for SBCL. Two thirds of EGCL's stack moves were in T1. The
counts include MOV and VMOV using RBP or RSP, excluding implicit
stack access. Jump counts include unconditional jumps. The 22 SBCL
samples inside mapped code without a decoded instruction are separate.
Instruction samples describe the work performed, without estimating
how many seconds removing it would save.

## Optional arguments at 84751b79

![CPU cycles and elapsed time for each optional argument trial](optional-84751b79.svg)

In the matched profiles below, READ-CHAR, PEEK-CHAR and WRITE-CHAR
accounted for 206 ms of EGCL self time. T2 READ-CHAR checked the
argument count at offsets 0x5c through 0x93 to populate its inputs,
then checked it again to initialize defaults. SBCL used an indirect
jump at 0x20 to select the supplied arguments.

A private build initialized omitted arguments to NIL instead of
tagged zero and skipped the second check for literal NIL defaults
without supplied-p flags. T2 READ-CHAR shrank from 2,707 to 2,621
bytes, PEEK-CHAR from 3,908 to 3,782 and WRITE-CHAR from 1,279 to
1,254. Neither the application nor its inputs changed.

Four [warm pairs](optional-84751b79-warm.csv) on CPUs 4 and 5
used one process per build, alternating order after one warmup.
CL-JSON used 1.68% fewer cycles on average, CL-PPCRE 1.36% fewer
and Babel 0.28% fewer. A separate [stream test](optional-84751b79-writes.csv)
used 2.22% fewer cycles across four whole-process pairs. CPU times
in that file are medians in microseconds over five batches per case.

In [four fresh pairs](optional-84751b79-fresh.csv) measuring request
two, the mean cycle savings fell to 0.20% for CL-JSON and 0.16%
for CL-PPCRE. All four CL-JSON elapsed pairs favored the original.
[Unprofiled runs](optional-84751b79-elapsed.csv) on CPUs 6 and 7
used all six orders of both builds and SBCL. Median paired elapsed
time fell 9.42% for CL-JSON but rose 9.49% for CL-PPCRE. The host
was shared and individual results varied widely. The trial's CL-JSON
median was 7.069 s versus 2.088 s for SBCL (3.38×). These results
do not establish a reliable application gain. Only the differential
test and measurements were retained.

## CL-JSON flamegraphs at 384aeb52

![Matched CL-JSON call stacks and excess CPU time](flame-384aeb52.svg)

The [main-thread samples](flame-384aeb52.csv) put 1.433 s of excess
user CPU time in decoding, 1.408 s in encoding and 0.613 s in GC.
These are separate costs. The full stacks include GC under its
callers. The [elapsed comparison](comparison-384aeb52.svg) used
separate unprofiled processes.

The largest single branch within encoding was association lists.
Of the 1.080 s gap, 345 ms came from encoding keys to strings under
ENCODE-OBJECT-MEMBER and 526 ms from the rest of that function,
including encoding values and writing separators. Another 114 ms
came from UNENCODABLE-VALUE-ERROR outside that member path.
The remaining 93 ms includes the list traversal itself. Each sample
is charged to the innermost ENCODE-JSON-ALIST.

The second checked request on CPUs 6 and 7 used 4.50 s in EGCL
with frame pointers and 0.99 s in SBCL 2.6.11. At a requested
997 Hz the main threads yielded 2,205 and 523 samples. Each had
three samples without RUN. Unresolved leaves numbered 31 and 9.
Inlining and sampling limit attribution on short paths.

### Restoring dynamic bindings at 84751b79

Across encoding and decoding, EGCL spent 180 ms directly in the
control helper and 100 ms directly in the symbol cell helper.
Only some of that work involves special variables. T2
DECODE-JSON-STRING has seven symbol identity probes. The runtime
clears a read slot when a binding ends. SBCL restores the previous
thread value using the binding stack.

Two private builds restored the newest remaining binding in the
bucket, or a global lookup when the bucket became empty. The second
also expanded both tables from 32 to 256 slots. Each trial used
[four alternating pairs](restore-84751b79.csv) against main after one
warmup per process on CPUs 4 and 5. Values below are mean paired
changes in user cycles.

| Slots | CL-JSON | CL-PPCRE | Babel |
|---|---:|---:|---:|
| 32 | +0.59% | −1.87% | −0.12% |
| 256 | −0.32% | −2.26% | −0.02% |

CL-PPCRE cycles fell in all eight pairs but median elapsed time
rose in both trials. CL-JSON median elapsed time fell from 4.229
to 3.850 s with 32 slots and rose from 3.781 to 3.839 s with 256.
The host was shared. Neither trial established a repeatable
CL-JSON gain, so neither change shipped.

## Why the short stream buffer trial was dropped

The 384aeb52 profiles put 404 ms under ENCODE-JSON-TO-STRING
inside ENCODE-OBJECT-MEMBER versus 59 ms for SBCL. This includes
encoding the text. Only part of that time goes to the stream.

A private build of 84751b79 detached partially filled private buffers
of up to 16 characters. It shortened the logical string without
changing the physical size. This skipped the final allocation and
copy but kept the full buffer alive with the result.

[Four pairs per workload](detach-84751b79.csv) alternated order on
CPUs 4 and 5 after one warmup per process. Each CL-JSON request
allocated 55,920,000 fewer bytes (4.7%). Median collection time
rose from 635 to 771 ms. CPU cycles increased in every pair, by
3.31% on average. Median elapsed time barely moved (3.791 to
3.774 s). CL-PPCRE and Babel allocated the same bytes in each pair.
Their mean paired cycles fell 0.73% and 0.82%, while median elapsed
time rose from 857 to 917 ms and 222 to 264 ms on the shared host.

## Full suite at 384aeb52

![Application times and memory](comparison-384aeb52.svg)

All 28 [rows](comparison-384aeb52.tsv) passed three runs on Linux
x86-64. EGCL led on five workloads. CL-JSON took 4.207 s versus
1.309 s (3.22×), leaving 1.590 s to reach twice SBCL. Retained
memory was 356 versus 35 MiB. Both implementations slowed down
since the d0977504 suite. The smaller ratio can reflect host load.

Babel improved from 252 to 228 ms in the sequential suites.
[Six fresh-process groups](recheck-384aeb52.csv) on CPUs 10 and 11
tested all orders of d0977504, 384aeb52 and SBCL. EGCL improved
in five groups, with a median paired reduction of 6.4%. Changes
ranged from 41.6% faster to 1.9% slower in elapsed time. SBCL took
44 to 147 ms. The cycle measurements below provide a second check.

## Comparing long string spans at 384aeb52

![String comparison and three application controls](string-384aeb52.svg)

Babel checks its UTF-8 and UTF-16LE round trips with STRING=. In
the second request, 20 of 210 EGCL main-thread samples landed in
that function (about 40 ms). T1 emitted a 2,887-byte body containing
the scalar comparison loop. SBCL emitted a 474-byte STRING= entry
and a separate 1,440-byte SB-KERNEL:STRING=* body. EGCL's primitive
declines more than 4,096 characters to bound work between safepoints.
Previously that meant the entire long comparison ran character by
character. Comparing in blocks left zero of 195 samples in STRING=.
The sample count cannot resolve the remaining time.

[Four pairs](string-384aeb52.csv) on CPUs 4 and 5 alternated d0977504
and 384aeb52 after one warmup per process. Babel cycles fell 8.16%
and instructions fell 9.44%. CL-JSON cycles fell 0.39% and CL-PPCRE
cycles rose 0.40%, both with mixed signs. For an independent check,
feed [compare-long.lisp](compare-long.lisp) to fresh processes on
CPUs 0 and 1. A mismatch in the final block must be detected before
timing 512 equal comparisons. [All six orders](string-384aeb52-long.csv)
gave median times of 149.20 ms before, 5.42 ms after and 7 ms for
SBCL. The shared host and SBCL's millisecond timer limit precision.

## Full suite at d0977504

![Application times and retained memory](comparison-d0977504.svg)

All 28 [rows](comparison-d0977504.tsv) passed three runs on Linux
x86-64. EGCL led on five workloads. CL-JSON took 3.328 versus
0.970 s (3.43×), leaving 1.388 s to reach twice SBCL. Retained
memory was 355 versus 35 MiB. Both implementations took longer
than in the previous suite, so the smaller ratio alone does not
establish an improvement.

Compared with the previous sequential run, Fibonacci rose from
14 to 54 ms, hash from 173 to 282 ms and Babel from 211 to 252 ms.
CL-JSON and CL-PPCRE each rose about 7%. Sort fell from 295 to
246 ms, while SBCL sort rose from 183 to 362 ms. These runs
shared a host with other tests. The alternating measurements below
separate the collector change from some of this variation.

### Rechecking the suite changes

[Six groups](recheck-d0977504.csv) ran all orders of the three
executables in fresh processes on CPUs 4 and 5. The last column
uses the median ratio within groups. Individual columns show
medians of elapsed milliseconds, so their ratios can differ.

| Workload | 2aabcfa9 | d0977504 | SBCL | Paired change |
|---|---:|---:|---:|---:|
| Fibonacci | 28.3 | 27.0 | 23.2 | −4.5% |
| Hash | 236 | 300 | 69 | +48.5% |
| Babel | 213 | 214 | 34 | +0.6% |
| CL-JSON | 3435 | 3133 | 1093 | −2.3% |
| CL-PPCRE | 886 | 696 | 117 | −29.9% |

Hash slowed down in five of six groups. In [12 additional alternating
pairs](hash-pauses-d0977504.csv) with GC tracing and allocation
counters, d0977504 was faster in eight pairs. The median paired
change was −6.1%. All 24 requests allocated 97,850,496 bytes and
none ran a major collection during the timed request. The changed
sweep cannot directly explain the first result. The size and
direction of the elapsed effect remain uncertain.

![Second CL-JSON request on the two implementations](flame-d0977504.svg)

[Main-thread samples](flame-d0977504.csv) put 831 ms of excess time
in decoding, 773 ms in encoding and 403 ms in collection. The largest
individual branches were association-list encoding (534 ms excess),
key handling (272 ms) and string decoding (212 ms). These profiles
exclude compiler threads and count collection separately.

## Garbage collection at d0977504

![CPU cycle changes by workload and pair](identity-d0977504.svg)

The collector now checks assigned identity hashes once per major
collection. Previously it tried to remove a hash for each dead object,
even when the object had never received one. In [four alternating
pairs](identity-d0977504.csv) against 2aabcfa9, CL-JSON and CL-PPCRE
used fewer cycles in every pair. Babel varied from −14.36% to +5.97%.
JSON instructions increased 0.25%. These are user-mode process
counters on CPUs 4 and 5 after one warmup per process. The previous
matched stack profiles below predate this change.

## Full suite and matched profiles at 2aabcfa9

![Application times and retained memory](comparison-2aabcfa9.svg)

All 28 [rows](comparison-2aabcfa9.tsv) passed three runs on Linux
x86-64. EGCL led on six workloads. CL-JSON took 3.119 s versus
0.756 s (4.13×), leaving 1.607 s to reach twice SBCL. After the
request EGCL retained 356 MiB versus 35 MiB. CL-PPCRE took 674 ms
versus 114 ms. First mix and brightness still took 15 and 8 ms.

Compared with the c07a5414 suite, CL-JSON fell 27% while TAK rose
66%, sort rose 11% and warmed brightness rose 6%. TAK ranged from
32 to 65 ms and JSON ranged from 2.751 to 3.422 s. The sequential
suites shared the machine with verification on other cores. Use
paired runs to attribute differences to code changes.

[Six alternating pairs](recheck-2aabcfa9.csv) on CPUs 0 and 1 used
fresh processes and the suite warmup rules for c07a5414 and 2aabcfa9.
The median within-pair increase was 8.5% for TAK, 1.2% for sort and
2.7% for warmed brightness. TAK ranged from 31 to 65 ms, including
one pair that went from 32 to 65 ms and another from 40 to 33 ms.
The six pairs leave the size and cause of these changes uncertain.

[Twenty-four more TAK runs](tak-promotion-2aabcfa9.csv) alternated the
same revisions and switched automatic promotion on and off. The JIT
map showed only T1 for TAK at request completion and after process
exit in every run. With default settings the medians were 37.4 and
38.3 ms. With promotion disabled they were 36.6 and 37.2 ms, with
outliers of 59 and 63 ms. A switch to T2 cannot explain those outliers.
The matched profiles were short (23 EGCL and 21 SBCL samples), so
we compared the generated function bodies. T1 emitted 994 bytes
with 76 frame references versus SBCL’s 269 bytes with 23. These
are static counts and include cold paths.

![CL-JSON main thread stacks at the same time scale](flame-2aabcfa9.svg)

In the [second-request CPU profiles](flame-2aabcfa9.csv), decoding
accounted for 932 ms of excess time, encoding 678 ms and collection
467 ms. Object keys, reading strings and parsing numbers contributed
267, 224 and 195 ms of the decode gap. Association lists accounted
for 509 ms of the encode gap. The collector spent about 42 ms in
hash table removals under reclamation and sweep. Collection is
counted separately from its callers. These are sampled main-thread
times, so their sum differs from elapsed time.

## Full suite at c07a5414

![Application times and retained memory](comparison-c07a5414.svg)

All 28 [rows](comparison-c07a5414.tsv) passed three runs. EGCL led
on five. JSON took 4.252 versus 0.761 s (5.59×), leaving 2.731 s
to reach twice SBCL. It retained 355 versus 35 MiB. First mix and
brightness took 15 and 8 ms. CL-PPCRE took 698 versus 207 ms.

JSON rose from 3.248 to 4.252 s between suite runs. The three EGCL
samples ranged from 3.701 to 4.517 s. Alexandria compilation rose
from 420 to 515 ms. SBCL sort also rose from 212 to 375 ms. These
sequential runs shared the machine with other tests. The alternating
[dispatch controls](../dispatch/controls-c07a5414.csv) measured a
0.09% drop in JSON cycles, so we repeated the elapsed comparison.

In [five randomized groups](recheck-c07a5414.csv) on CPUs 4 and 5,
47966821 (original) took 3.423 s and c07a5414 (candidate) took 3.506 s.
The 2.4% increase in medians was much smaller than the suite difference.
The median within-group ratio was 0.943, with a 95% bootstrap interval
of 0.921 to 1.196. The direction remains uncertain. The separate
[seven-group comparison against eeef5066](../characters/json-c07a5414.svg)
measured 3.399 s versus 0.892 s for SBCL.

## CL-JSON CPU profile at c07a5414

![CPU stacks after one warmup](flame-c07a5414.svg)

The [matched CPU profile](flame-c07a5414.csv) puts the largest measured
excess under association-list encoding (888 ms), followed by garbage
collection (488 ms) and key decoding (352 ms). Stacks with unresolved
frames account for 522 ms within association-list encoding. These are
inclusive samples and can overlap named callees. Only 20 ms landed
directly in unnamed code. Most of the 522 ms passed through an unnamed
caller between ENCODE-JSON and named functions such as WRITE-JSON-STRING
(205 ms) and WRITE-JSON-NUMBER (136 ms).

## Full suite at 47966821

![Application elapsed times and retained memory](comparison-47966821.svg)

All 28 [rows](comparison-47966821.tsv) passed three runs. JSON took
3.248 versus 0.799 s (4.07×), leaving 1.650 s to reach twice SBCL.
It retained 356 versus 35 MiB. CL-PPCRE took 742 versus 117 ms.
Startup rose from 195 to 265 ms since bee2031e. Other tests ran on
separate cores and the host was shared, so these comparisons describe
the suite under load. The [paired measurements](../dispatch/README.md)
isolate the change to integer printing.

## Full suite at bee2031e

![Application elapsed times and retained memory](comparison-bee2031e.svg)

All 28 [application and runtime pairs](comparison-bee2031e.tsv) passed
three times with concurrent tests on other cores. EGCL led on seven
rows. First brightness and mix remained at 8 and 15 ms. Retained memory
was higher throughout, with JSON at 356 versus 35 MiB.

JSON took 3.710 versus 0.833 s (4.45×), leaving 2.043 s to reach 2×.
CL-PPCRE matching took 765 versus 147 ms. Ironclad compilation rose
from 7.20 to 9.48 s and Tak rose from 32 to 64 ms. SBCL compilation
times also varied widely. The [alternating comparisons](../dispatch/README.md)
show a smaller CL-PPCRE regression and no clear JSON difference.


## Full suite and CL-JSON at 9a925807

![Time and retained memory for both systems](comparison-9a925807.svg)

All 28 [application and runtime pairs](comparison-9a925807.tsv) passed
three times. EGCL led on five rows. First brightness fell from
462 to 8.1 ms, versus 204 ms for SBCL. First mix remained at 15.2 ms
versus 36.5 ms. CL-PPCRE compilation rose from 660 to 744 ms.
EGCL retained more memory throughout, including 356 versus 35 MiB
after JSON. Tests ran concurrently on separate cores.

JSON took 2.815 versus 1.061 s, or 2.65×. The difference from 3.50×
at 3f176cce came from slower SBCL runs. EGCL elapsed changed by
less than 1%. The remaining gap to 2× in this suite was 693 ms.

[Matched flamegraphs](flame-9a925807.svg) and [CPU differences](flame-9a925807.csv)
put excess decoding at 781 ms, encoding at 639 ms and collection at
392 ms. These second requests had 1,323 EGCL and 434 SBCL samples
with 10 and 8 unresolved leaves. EGCL spent 30 ms in hash insertion
directly beneath the owner registry. In the profile build,
Copies::forward_slot calls Owners::insert at 0x3776a8. SBCL's
copy_unboxed_object advances a region cursor at 0x42f43c and calls
memcpy at 0x42f453 without a per-object registry insertion.

A private build counted the newly appended old owners at each sweep,
starting at the owner count after the previous sweep and testing each
tagged address against the mark set before retention. Across ten
[sweeps during three requests](promotion-lifetime-9a925807.csv),
1,366,505 of 1,797,904 new strings were already unmarked. Counts
include objects promoted before the request when the sweep crossed
a request boundary. Neither control workload triggered a major sweep.

A [private trial](promotion-pages-9a925807.csv) copied small strings and
doubles from survivor buffers into 64 KiB mappings while retaining the
owner index. Across four alternating pairs after warmup, JSON used 2.47%
fewer instructions and 0.78% fewer cycles. CL-PPCRE cycles rose 0.50%
and Babel cycles fell 2.29%. The small mixed results do not justify
shipping this allocation policy alone.


## First-request byte sums at 9a925807

![Brightness and independent checksum timings and matched profiles](brightness-9a925807.svg)

The [paired first-request stacks](brightness-profiles-9a925807.csv)
put 464 of 470 ms inside T1 PIXEL-SUM, versus 186 ms for the entire
SBCL scan. EGCL loaded one byte at +0x399 in a 2,037-byte function.
SBCL loaded one at +0x3c in 116 bytes. EGCL already had a packed T2
loop. The 2,359-byte T1 body now uses PSADBW at +0x32b to sum groups
of 16 bytes after checking layout, bounds, accumulator and overflow.
The main-thread scan dropped to about 12 ms. Only 13 EGCL samples
remained, down from 236. SBCL had 27 of 91 and 43 of 93 unresolved
leaves, so compare the enclosing scan.

[Six fresh groups](brightness-9a925807.csv) used the audio protocol
below with 3f176cce, 9a925807 and SBCL 2.6.11, substituting the
brightness prelude and either brightness/run.lisp or the independent
[packet checksum](checksum.lisp). The latter varies the limit and
starts with a negative or zero accumulator. Paired first-call ratios
were 0.0174 [0.0155, 0.0182] and 0.0256 [0.0233, 0.0275] respectively.
Warm ratios were inconclusive at 0.981 [0.670, 1.026] and 0.992
[0.936, 1.032]. Intervals use the same paired bootstrap as audio.

[Four alternating pairs](brightness-controls-9a925807.csv) after one
warmup gave mean cycle changes of −0.47% on JSON, −1.23% on CL-PPCRE
and −0.61% on Babel. The profile and control jobs shared CPUs for part
of the run. These small differences do not establish independent gains.


## Full suite at 3f176cce

![Application medians after first-call vector maps](comparison-3f176cce.svg)

All 28 [application and runtime pairs](comparison-3f176cce.tsv) passed
three times on Linux x86-64. First audio mix fell from 2.164 s to
15.1 ms versus 35.1 ms on SBCL. First brightness still took
462 versus 179 ms. EGCL led on five warm or single-request rows.

CL-JSON took 2.801 versus 0.801 s, or 3.50×. Saving another 1.199 s
would reach 2×. Paired JSON counters below show no material change
from vector maps, so the suite difference alone cannot establish
a JSON gain. CL-PPCRE matching rose from 541 to 551 ms and Ironclad
compilation from 7.33 to 7.84 s. Babel took 6.24× as long as SBCL.
Idle memory remained higher on every row, including 356 versus
35 MiB after JSON. Tests ran concurrently on separate CPU cores.


## First-request double vector maps at 3f176cce

![First and warm requests and matched flamegraphs](mix-3f176cce.svg)

The [main-thread profiles](mix-profiles-3f176cce.csv) put 2.054 of
2.140 EGCL user seconds inside T1 MIX-BLOCK, versus 38 of 40 ms for
SBCL. The largest child, generic arithmetic, consumed 1.525 s.
SBCL used a scalar double add at +0x68 in a 146-byte body without calls.
The previous 2,648-byte T1 body had 16 call sites. T2 already had a
packed loop, but the first request finished before it could benefit.

The new 3,053-byte T1 body checks array layouts, lengths and floating
point state before a packed add at +0x239. It retains the scalar fallback.
The second profile had 17 EGCL and 25 SBCL samples. None showed generic
arithmetic under MIX-BLOCK. Three EGCL samples lacked RUN. Use the
unprofiled measurements for the size of the gain.

[Fresh processes](mix-3f176cce.csv) ran the 57637722 compiler, 3f176cce
and SBCL 2.6.11 in all six orders on CPUs 4–5. Load mix/run.lisp or
[residual.lisp](residual.lisp) with the mix prelude, time GO through
BENCH-DONE, wait 250 ms, issue READY and time GO again. The independent
case subtracts 4,097-element traces in place and checks every sample.
Median paired after/before ratios with 95% bootstrap intervals
(20,000 resamples of six groups, seed 9831) were 0.0078 [0.0074, 0.0080]
for first mix and 0.0160 [0.0140, 0.0183] for first subtraction.
Warm ratios were 0.953 [0.887, 1.022] and 0.972 [0.899, 1.010].
The warm differences are inconclusive.

[Separate allocation and control runs](mix-controls-3f176cce.csv)
show 3 GiB saved on the first mix, 48 bytes per sum. The alternating
batch had no pause between requests. In four warm alternating pairs,
mean cycle changes were +0.19% for JSON, +0.94% for CL-PPCRE and
−2.54% for Babel. Twelve more CL-PPCRE pairs averaged +0.97% with
individual changes from −15% to +19%. Treat this as a possible
small regression. The machine was shared.


## Full suite at 57637722

![Time and memory before first-call vector maps](comparison-57637722.svg)

All 28 [application and runtime pairs](comparison-57637722.tsv) passed
three times. CL-JSON took 3.093 s versus 0.799 s with SBCL 2.6.11.
Both clocks improved from df71baa8 while the ratio stayed at 3.87×.
Reaching 2× here requires saving 1.495 s. Idle memory after JSON
remained 356 versus 35 MiB, with higher EGCL retention on every row.

EGCL led on five rows. Alexandria compilation moved behind SBCL
(406 versus 363 ms). CL-PPCRE matching was 4.43× and Babel 6.16×.
First audio mix took 2.164 s versus 34 ms despite a warm advantage
of 30 versus 49 ms. Other tests ran concurrently on separate cores.
Use paired measurements for attribution across revisions.

## Full suite at df71baa8

![Time and memory for EGCL and SBCL](comparison-df71baa8.svg)

All fourteen applications passed three times on both systems.
The [medians](comparison-df71baa8.tsv) put CL-JSON at 3.970 s
for EGCL and 1.025 s for SBCL 2.6.11. Reaching 2× would require
saving 1.920 s. Idle memory after that workload was 356 versus
35 MiB. EGCL retained more memory on every workload.

EGCL was faster on six rows. Two require warmup. The first call took
459 versus 176 ms for brightness and 2.552 versus 0.070 s for audio
mixing. Among the slower rows, Babel took 6.33× as long as SBCL,
CL-PPCRE matching 2.95× and idle startup 37.15×.

This build predates the FORMAT change below. The runner used CPUs
0 and 1 with EGCL first and verification on separate cores. Compared
with 098953d4, CL-JSON was slower on both implementations and the
ratio rose from 3.66× to 3.87×. These separate suite runs cannot
isolate the cause. Use paired measurements for individual changes.

## Follow-up experiments at 0fa060fc

None of these private changes improved CL-JSON and a second workload
consistently. The table gives the mean of four paired changes in
main-thread user cycles. Negative means fewer cycles. See the
[raw counters](trials-0fa060fc.csv) for instructions and branches.

| Trial | CL-JSON | CL-PPCRE | Babel |
|---|---:|---:|---:|
| Direct primitives in result position | +0.86% | +0.87% | −0.41% |
| Local exits across bindings | +1.19% | −3.69% | +4.72% |
| Same exit change with T2 disabled | +1.14% | −1.77% | — |
| ASCII case checks and single-pass string conversion | +0.88% | +0.57% | +1.10% |
| Precise T2 stack maps across dynamic bindings | −0.76% | +1.74% | +1.81% |

The return trial removed the indirect CHAR call at offset 0x12f
in %CHAR-UPCASE but grew that body from 701 to 903 bytes. The exit
trial removed four RETURN-FROM operations in PARSE-NUMBER and two
in the guessing encoder. The maps trial removed stack clearing
at entry to DECODE-JSON-STRING, shortening it from 5,846 to 5,757
bytes. In each case the change appeared in the generated code.

The return trial used new processes for each pair and timed the
second request. Other trials alternated requests two through five
in one process per build. CPU affinity was 4 and 5 except for the
T1 control on 2 and 3. The first build alternated by pair.
Automatic promotion during the sample makes Babel particularly
variable. Its individual cycle changes in the local exit trial
ranged from −11.77% to +24.36%.

## Where CL-JSON spends time at 63e53d7f

![Matched CL-JSON profiles and excess time](flame-json-callables.svg)

On request thirteen the application thread used 3.560 CPU seconds
in EGCL and 0.810 in SBCL. The [breakdown](flame-json-callables.csv)
attributes 1.365 extra seconds to decoding, 0.807 to encoding and
0.536 to GC. Within decoding, keys account for 383 extra ms,
strings for 317 ms, numbers for 252 ms and tokens for 241 ms.
The profiles cover 1,740 and 432 samples, with 11 unresolved leaves
on each side. These CPU measurements exclude compiler threads.

The collector handles the lists built by both phases. In this EGCL
build the old pair scanner calls the forwarding routine twice at
0x40c1c7 and 0x40c1d9. A newly copied tail goes on a worklist.
In SBCL 2.6.11, 18 samples in the list scanner land at 0x40bc68.
It checks for an existing forwarding address, then loops back from
0x40bc7b to 0x40bc20 to copy the next cell when space permits.

### List traversal experiment

Walking new tails immediately during the dirty card pass lost a live
reference on the second CL-JSON request. A later card could clear
the mark the new tail had just set. Test 74ccae54 reproduces this
on the private build. The released collector passes.

Delaying traversal until after that pass fixed the failure. It also
took more work. Across [four counter pairs](tail-counts.csv) on
CPUs 4 and 5, mean cycles increased 2.00% for CL-JSON and 1.04%
for CL-PPCRE. Instructions increased 0.42% and 0.40%. Across
[five alternating requests](tail-scan.csv) on CPUs 2 and 3, median
CL-JSON elapsed time rose from 3.189 to 3.630 s and median collection
time rose from 627 to 652 ms. CL-PPCRE elapsed time fell from
643 to 592 ms. Allocation was unchanged. Only the test was retained.

## Callable dispatch at 63e53d7f

CL-PPCRE passes a scanner function to a generic function. EGCL
classified it for profiling and again for method lookup. Sharing
the result removed 17.6 MB of allocation per 100,000 lines.
Across [four warm pairs](callables-counts.csv) mean cycles fell
4.21% and instructions fell 4.32%. CL-JSON changed little in those
counters (−0.84% and −0.32%). Its five warm elapsed medians were
3.321 s before and 3.387 s after.

[Warm trials](callables-warm.csv) alternated the two processes.
Four requests on CPU 4 took a median 2.967 s before and 2.756 s
after, faster in eight of ten pairs. On CPUs 2 and 3 single requests
fell from 751 to 632 ms across five pairs. The [fresh runs](callables-ppcre.csv)
on those CPUs split two wins each, with medians of 748 and 825 ms
versus 193 ms for SBCL. Fresh performance remains uncertain.

In the [earlier](flame-before-callables.svg) and [later](flame-callables.svg)
profiles of four warm requests, receiver observation fell from
139 to 66 ms. Total sampled user time rose from 2.53 to 3.00 s
versus 0.70 s for SBCL. These single profiles locate the work.
The alternating runs give a better estimate of the timing change.

## FORMAT output at 718e723c

CL-PPCRE builds 100,000 log lines per run. The EGCL plan renderer
sent each literal and converted field to a temporary stream, then
drained the stream into a result. The renderer now collects whole
pieces and copies them into the final string. It still resolves the
destination before rendering and sends the result once.

[Before](flame-before-pieces.svg) and [after](flame-pieces.svg)
profiles on CPUs 4 and 5 cover four checked runs in a single request
after one warmup. The candidate ran first. Excluding GC, rendering
fell from 1.140 to 0.856 user CPU seconds. The old send and drain
paths used 0.178 and 0.214 s. The new assembly of pieces took 0.146 s.
[Log line construction](flame-before-pieces.csv) fell from 1.324
to [1.041 s](flame-pieces.csv), still well above SBCL at 0.131 s.
Scanning has the largest remaining gap at 1.413 s. Unresolved leaves
account for 153 of 1,675 samples before, 145 of 1,448 after and two
of 215 in SBCL. A shorter one-run profile in the opposite order had
higher total time after the change, 0.86 versus 0.60 s.

[Four counter pairs](pieces-counters.csv) on CPUs 4 and 5 showed
7.88% fewer main-thread cycles on CL-PPCRE and 15.47% fewer on
timestamps. CL-JSON used 0.50% more cycles. [Alternating runs](pieces-alternating.csv)
allocated 3.2 MB less for CL-PPCRE and the same amount for CL-JSON.

On CPUs 2 and 3, [four fresh CL-PPCRE groups](pieces-ppcre.csv) gave
medians of 0.807 s before, 0.622 s after and 0.191 s for SBCL. In
[five timestamp groups](pieces-timestamps.csv) the medians were
0.260, 0.208 and 0.076 s. Each timestamp process warmed up with
5,000 conversions and then ran five checked batches of 200,000.
The counter runs used one full batch as warmup. Treat the elapsed
ratios as estimates given the small samples and timing variation.
## Constant bit masks at a5f67632

The compiler uses the complement of a constant mask to select the
bits to keep. The remaining bits are disjoint, so adding them cannot
carry. Other operand types still use the library. The [Babel stacks](flame-bitmask.svg)
show no samples under binary LOGXOR, down from 90 ms. Binary LOGIOR
still accounts for 45 ms. The [profile totals](flame-bitmask.csv)
rose from 1.21 to 1.35 s in EGCL while SBCL fell from 0.39 to 0.29 s.
The new profiles have 660 and 147 samples with no unknown leaves.
Use the interleaved runs below to compare builds.

[Mean main-thread cycles](bitmask-counters.csv) on CPUs 2 and 3
compared both experiments with f5ef1e48. The broader experiment
expanded both operators even when neither argument was constant.

| Workload | All binary calls | Constant mask only |
|---|---:|---:|
| Babel, second request | +2.07% | −4.45% |
| Babel, six runs after twelve warmups | −13.65% | −10.45% |
| CL-JSON, second request | — | −0.43% |
| CL-PPCRE, second request | — | −1.04% |

The six-run rows use two pairs, the other rows four. In [ten alternating
six-run pairs](bitmask-alternating.csv) on CPUs 0 and 1, the constant
version won eight. Median elapsed fell from 1.399 to 1.237 s. The median
paired ratio was 0.9272 with a 95% bootstrap interval of 0.8148–1.0031.
Allocation matched. The elapsed file also includes the first five
individual requests for each build.
Two fresh CL-JSON comparisons on CPUs 0 and 1 disagreed. The
[first seven groups](bitmask-json.csv) gave medians of 3.675 s before,
3.887 s after and 0.924 s for SBCL, a **4.21× gap**. The paired ratio
was 1.0569 with a 95% bootstrap interval of 0.9801–1.0814. The
[repeat](bitmask-repeat.csv) gave 3.685, 3.648 and 1.160 s, a **3.14×
gap**, with a paired ratio of 0.9829 and interval of 0.8920–1.0438.
Neither series establishes a CL-JSON speedup.

[CL-JSON after twelve warmups](flame-json-promoted.svg) still shows
1.129 s of excess CPU time in decoding, 0.826 s in encoding and
0.549 s in GC. [Within decoding](flame-json-promoted.csv), strings
account for 315 ms, key processing 287 ms and number parsing 226 ms.
EGCL had 15 unresolved leaves in 1,649 samples and SBCL five in 459.

## Babel after automatic promotion at f5ef1e48

The [steady-state flamegraphs](flame-babel-steady.svg) cover six checked
runs in one request after twelve warmups on CPUs 4 and 5. All eight
conversion loops ran in T2. EGCL used 1.21 s of main-thread user CPU
and SBCL used 0.39 s. The [difference by operation](flame-babel-steady.csv)
puts 487 ms of the gap in decoding and 218 ms in encoding. EGCL had
594 samples with no unknown leaves, SBCL 188 with one.

Across those runs, EGCL spent 90 ms under binary LOGXOR and 53 ms
under binary LOGIOR. In a separate instruction profile, SBCL's UTF-8
decoder combined bits with an OR between registers at offset 0x10b9.
EGCL's 614-byte T2 LOGIOR helper checks arity and both tags, subtracts,
masks and adds even on the short path.

### Sweeping identity hashes

The collector probes the identity table for every dead pair. In a
private build, scanning assigned hashes at each major collection
reduced CL-JSON median pause time from 633 to 598 ms across five
requests. Separate [four-pair counter runs](sparse-sweep.csv) on CPUs
2 and 3 showed 1.72% fewer cycles for CL-JSON, 1.95% more for CL-PPCRE
and 0.06% more for Babel. Elapsed and counter rows are separate
experiments. [Fresh hash workload groups](sparse-hash.csv) were noisy.
The mixed result did not justify changing the collector.

## Direct result writes at f5ef1e48

[Matched Babel stacks](flame-direct-babel.svg) put 121 ms in decoding
and 77 ms in encoding, against [44 and 29 ms](flame-direct-babel.csv)
in SBCL. EGCL now writes a block-local result directly to its final
destination when the next instruction copies it for the last time.
Across the six busiest T1 conversion bodies the listing shrank from
109,328 to 105,022 bytes and lost 622 stack moves. A separate sample
of retired instructions counted **more** stack references, 13,212
versus 12,219. Static counts cannot establish dynamic savings.

Mean main-thread changes from b65c5211 in [four warm pairs](direct-counters.csv)
on CPUs 2 and 3 were as follows.

| Application | Cycles | Instructions |
|---|---:|---:|
| Babel | −6.25% | −3.40% |
| CL-PPCRE | −2.30% | −1.49% |
| CL-JSON | −0.79% | −0.37% |

[Five alternating requests](direct-alternating.csv) allocated the same
number of bytes in every pair. Elapsed times varied widely, including
in [four fresh groups for each independent workload](direct-extra.csv).
[Seven fresh CL-JSON groups](direct-json.csv) on CPUs 0 and 1 gave
medians of 3.5522 s before, 3.3508 s after and 0.7774 s for SBCL.
The paired ratio of 0.9433 has a 95% bootstrap interval of 0.8638–1.0145.
The **4.31× gap** remains. A CL-JSON speedup is uncertain.

[Matched CL-JSON stacks](flame-direct.svg) and [operation totals](flame-direct.csv)
show 1.27 s of excess decode time, 0.88 s in encoding and 0.54 s
in collection. The profiles used frame pointers on CPUs 4 and 5.
EGCL and SBCL respectively recorded 1,654 and 342 samples for CL-JSON
and 111 and 38 for Babel. Treat short branches as leads for inspection.

## Where the generated code moves values

![Stack operations and total instruction samples](instruction-mix.svg)

The [instruction counts](instruction-mix.csv) cover the second verified
request on CPUs 0 and 1 with the release leaf-buffer screen build and
SBCL 2.6.11. Linux perf sampled cpu_core/instructions/upp at period
200003 on the main thread. Total samples include native code. Stack
counts include MOV and VMOV to or from RBP and RSP in generated code,
decoded from EGCL jitdump or SBCL function starts. Adjacent reloads
follow a store to the same address in the listing. Entry clears use a
zeroing idiom before the first instruction outside the prologue pattern.
Both are estimates. These categories are disjoint. Inline data and
samples outside the maps limit attribution.

Babel showed the biggest difference. EGCL recorded 11,880 stack moves
in 37,363 samples versus four in 3,530 for SBCL. Six T1 conversion
loops account for 26,119 EGCL samples. The T1 encoder stores a character
code and copies it through three more frame slots. The SBCL UTF-16LE
encoder shifts the code in registers and stores bytes directly.

The [tiering run](babel-tiering.csv) used 14 checked requests in one
fresh process per mode with 100 ticks per second. With automatic
promotion the JIT map gained one local conversion body at each input
boundary from request two through nine. With EGCL_AUTO_T2=0 it gained
none. In a separate CPU profile on CPUs 4 and 5, EGCL spent 126 ms
decoding and 85 ms encoding out of 240 ms. SBCL used 80 ms in total.
The short SBCL profile had only 38 samples.

## Special variable reads

T2 DECODE-JSON-STRING has seven probes that mask the symbol address
with 0x1f0 and compare identities. SBCL reads an offset from the
symbol and indexes the thread directly, using the global cell if
the thread slot is empty. In [instrumented processes](variable-read-misses.csv)
running two CL-JSON requests, retaining one displaced entry per slot
reduced occupied-slot misses from 9.20 million to 0.80 million.
Each row includes setup. Addresses vary across launches. Folding high
address bits into the index raised misses in the single-request run.

[Four pairs per experiment](variable-read-trials.csv) on CPUs 2 and 3
measured the second request without the diagnostic counters. Two-way
lookup with 64 entries cut mean CL-JSON user cycles by 2.09% and
raised CL-PPCRE cycles by 0.79%. Keeping 32 entries cut cycles by
0.69% and 0.99%, respectively, but raised CL-PPCRE instructions by
1.21%. Neither change was retained.

## Copying small leaf objects at 68431199

EGCL used to allocate and index a separate box for each string,
double or packed vector surviving its first collection. The collector
now copies these payloads into two alternating buffers of up to
1 MiB each. They contain no outgoing references. Overflow still uses
the original index and promotion happens at the same age.

[Matched flamegraphs](flame-leaves.svg) and [operation totals](flame-leaves.csv)
show 780 ms of collection on the second CL-JSON request versus 176 ms
in SBCL 2.6.11. At 098953d4 the same profile took 966 ms in collection.
Time sampled directly in the source lookup fell from 126 to 29 ms.
The x86-64 code now checks two address ranges before searching the
indexes. SBCL also copies consecutive list cells in a loop. EGCL still
queues each cons for scanning. These frame-pointer profiles on CPUs
6 and 7 recorded 2,219, 1,957 and 665 samples for the original,
candidate and SBCL, including 24, 26 and 17 unresolved leaves.

In the release build screen, all [five alternating requests](leaves-alternating.csv)
spent less time paused. Median pauses fell from 697 to 581 ms with
unchanged allocation. Mean [user cycles](leaves-counters.csv) on
CPUs 2 and 3 fell 3.5% in four pairs. [Seven fresh groups](leaves-json.csv)
on CPUs 0 and 1 gave medians of 3.341, 3.170 and 0.763 s, a 4.15× gap.
The paired ratio was 0.9875 with a 95% bootstrap interval of
0.8927–1.0438. Elapsed savings remain uncertain. The screen preceded
the helper extraction and test edits. Verification ran on other cores.

| [Fresh controls](leaves-controls.csv), four groups | Before s | After s | SBCL s |
|---|---:|---:|---:|
| CL-PPCRE matching | 0.862 | 0.764 | 0.119 |
| Babel | 0.248 | 0.236 | 0.075 |
| Compile CL-PPCRE | 0.709 | 0.775 | 1.156 |

The first two controls were slightly slower in persistent processes.
Compilation rose 9.2% in the short screen. [Eight fresh pairs](leaves-compile-counters.csv)
on CPUs 2 and 3 measured 3.237 vs 3.238 billion main-thread user
cycles with separate empty caches. They do not explain the elapsed
difference. Median idle RSS grew by 4.5 MiB for Babel and fell by
0.4 MiB for CL-JSON.

## Full suite at 098953d4

![Time and memory for EGCL and SBCL](comparison-098953d4.svg)

All fourteen workloads passed on both implementations. The
[three-run medians](comparison-098953d4.tsv) put CL-JSON at 2.906 s
for EGCL and 0.795 s for SBCL 2.6.11, a 3.66× gap. The 2× target for
this run is 1.590 s. Babel took 6.95× and CL-PPCRE matching 5.34× as
long on EGCL. Idle RSS after CL-JSON was 363 MiB versus 35 MiB.

EGCL won five time comparisons, including compiling Ironclad in 8.30 s
versus 37.91 s. Two wins depend on warming up. Brightness took 456 ms
versus 178 ms on the first call and audio mixing took 1.93 s versus
34 ms. EGCL retained more memory on all fourteen workloads.

The runner used CPUs 0 and 1, EGCL first, with preview tests on
separate cores. The older ccbf2560 suite used CPUs 2 and 3. Tak rose
from 36.5 to 48.9 ms across those runs. The different CPUs and run
order limit comparisons across revisions. Use the paired trials below
to assess the individual changes.

## Exact mixed comparisons in the number parser

A floating zero exponent led from PARSE-NUMBER to EXPT, ZEROP and a
generic real comparison. EGCL converted the float to an exact rational
just to compare it with the integer zero. At 098953d4 the runtime uses
the existing lossless integer conversion when the entire fixnum value
fits the precision of the other operand. It keeps exact comparisons for
larger integers and ratios. SBCL's PARSE-NUMBER code calls 10EXPT and
its EXPT implementation includes native floating comparisons.

[Matched stacks](flame-mixed.svg) and [CPU totals](flame-mixed.csv) on
CPUs 6 and 7 show time in %REAL-EXPT below PARSE-NUMBER dropping from
37 to 2 ms. The parser took 302 ms before and 233 ms after, compared
with 19 ms in SBCL. These are estimates for the second checked request
with GC charged separately. Total main-thread user time was 4.50, 3.98
and 0.89 s. The frame-pointer builds yielded 2,204 and 1,950 samples,
including 15 and 25 unknown leaves. SBCL yielded 481 with five unknown.

[Seven fresh-process groups](mixed-json.csv) on CPUs 0 and 1 used the
default 001b03c8 and 098953d4 builds, with verification on other cores.
The median paired ratio was 0.9320 with a 95% bootstrap interval of
0.9105–0.9573. Six pairs improved. In [five alternating requests](mixed-alternating.csv)
within two persistent processes, the median paired ratio instead rose
to 1.0589. Allocation matched every time. The size and consistency of
the full application gain remain uncertain. In [four alternating
counter pairs](mixed-counters.csv) on CPUs 2 and 3, second-request
median application-thread user cycles fell 1.03% from 12.490 to
12.361 billion. Retired instructions fell 0.89% from 36.291 to 35.968
billion. Those smaller changes fit the size of the removed branch.

| Median seconds | Original | Candidate | SBCL | Candidate / SBCL | Gap closed |
|---|---:|---:|---:|---:|---:|
| CL-JSON | 3.1273 | 2.9148 | 0.9608 | 3.03× | 9.81% |
| Zero powers | 0.01526 | 0.00501 | 0.00200 | 2.51× | 77.29% |
| YASON decimals | 0.18343 | 0.18297 | 0.04450 | 4.11× | 0.33% |

The [control samples](mixed-controls.csv) used four groups with reversed
order on alternating runs. The [power probe](../numbers/zero-power.lisp)
used the third 100,000-call sample on CPUs 6 and 7. SBCL's millisecond
resolution limits the comparison. [YASON](../numbers/yason-decimals.lisp)
validated three encodings of 20,000 prices on CPUs 8 and 9. It changed
little. The host was Linux x86-64 on an Intel Core Ultra 7 255H with
SBCL 2.6.11.

## Short dynamic bindings in PROGV

CL-JSON uses PROGV to give each decoded aggregate its own dynamic
bindings. The second checked request issued 1,200,010 list binding calls.
SBCL's DECODE-JSON-STRING checks the symbols and updates the thread
binding stack in place. EGCL passed each set through the runtime's
generic packet handling. At 001b03c8 short lists use the existing
unlocked cons reader and the same symbol binding path as LET. Long
vector packets still take the heap lock.

In the thread suite, four workers each executed 300,000 short scopes.
The original acquired the heap lock 1,200,000 times at the control site,
including 671,375 contended acquisitions. The candidate acquired it
zero times there. Both runs completed all operations. The standard
JSON benchmark runs on one application thread, so its timing measures
different effects from the parallel lock probe.

[Matched profiles](flame-progv.svg) and [CPU totals](flame-progv.csv)
on CPUs 6 and 7 used the second request with frame pointers. User CPU
in the control helper under DECODE-JSON-STRING fell from 80 to 31 ms.
Total main-thread time also varied widely, from 5.12 to 3.82 s versus
0.87 s for SBCL. The candidate yielded 1,849 samples with 14 unknown
leaves and SBCL yielded 471 with 11. The chart excludes compiler workers.

[Seven randomized groups](progv-json.csv) on CPUs 0 and 1 compared
the original 5b51a6d9 build and the new runtime with default tiering.
The median paired change was **2.54% faster**, with a 95% bootstrap
interval for the ratio of 0.8318–0.9780. Dividing the two medians
suggests 17.82%, which overstates the typical paired gain. An [earlier
build before naming the lock trace site](progv-prototype.csv) had a
paired ratio of 0.9175 with a much wider interval of 0.8595–1.1800.
Other verification ran concurrently. All measurements used Linux
x86-64, Intel Core Ultra 7 255H and SBCL 2.6.11.

| Median seconds | Original | Candidate | SBCL | Candidate / SBCL | Gap closed |
|---|---:|---:|---:|---:|---:|
| CL-JSON | 3.8231 | 3.1418 | 0.9223 | 3.41× | 23.49% |
| Compile CL-PPCRE | 0.6857 | 0.6775 | 0.9307 | 0.73× | — |
| CL-PPCRE matching | 0.8225 | 0.9552 | 0.1773 | 5.39× | −20.57% |
| Babel | 0.2367 | 0.2365 | 0.0530 | 4.47× | 0.11% |

In the [four control groups](progv-controls.csv), CL-PPCRE matching
regressed 16.1% by separate medians. Its warm request issued one
million resident symbol binds and no list PROGV calls. [Hardware
counters](progv-counters.csv) for the second request across four
alternating groups on CPUs 2 and 3 gave median user cycles of 2.899
billion at 545c29d3, 2.922 billion after the hash fix and 2.901 billion
after the binding change. This check found a much smaller difference
in warm work. It leaves the fresh-process regression unexplained.

## Avoiding pathname lookups when hashing symbols and packages

A package startup failure and the CL-JSON stacks both led to the same
operation. At 545c29d3 EQUAL hashing asked FIND-SYMBOL for PATHNAMEP
even for ordinary symbol keys. During startup this required a registry
that was still under construction. At 5b51a6d9 identity hashing handles
symbols and packages directly. Distinct keys of these types also fail
EQUAL immediately on collision. SBCL's x86-64 SXHASH dispatches on tags
without finding PATHNAMEP by name.

The [new flamegraphs](flame-hash.svg) and [operation totals](flame-hash.csv)
cover the second checked CL-JSON request with frame pointers on CPUs 6
and 7. There were 1,969 EGCL and 475 SBCL samples, with 28 and 7 unknown
leaves respectively. FIND-SYMBOL disappeared below %EQUAL-HASH, which
fell from 110 to 16 ms of sampled CPU time excluding GC. Total EGCL
profile time rose from 3.36 to 4.03 s across recordings on different
cores. Use the paired measurements below to judge elapsed time.

[Seven randomized groups](hash-json.csv) and [four control groups](hash-controls.csv)
used default release builds on CPUs 0 and 1 with verification on other
cores. The machine was an Intel Core Ultra 7 255H on Linux x86-64,
running SBCL 2.6.11. The original binary was 545c29d3. The candidate
includes the vector preview fix. CL-JSON's median paired ratio was
0.9856 with a 95% bootstrap interval of 0.9270–1.0169. The median
elapsed reduction of 1.73% remains inconclusive.

| Median seconds | Original | Candidate | SBCL | Candidate / SBCL | Gap closed |
|---|---:|---:|---:|---:|---:|
| CL-JSON | 3.5078 | 3.4471 | 0.8353 | 4.13× | 2.27% |
| Compile CL-PPCRE | 0.8458 | 0.7696 | 1.1533 | 0.67× | — |
| CL-PPCRE matching | 0.7084 | 0.7190 | 0.1209 | 5.95× | −1.80% |
| Babel | 0.2260 | 0.2575 | 0.0513 | 5.02× | −18.05% |

CL-PPCRE matching slowed in all four controls and [five alternating
pairs](hash-alternating.csv). In a [12-pair repeat](hash-recheck.csv)
on CPUs 6 and 7 starting in reverse order, eight pairs were slower
with a median paired increase of 2.49%. The sampled EQUAL and hash
functions together took less time in the new recording. The cause
of the overall slowdown remains open. Babel was slower in all four
fresh groups, but split evenly on repeat with a paired ratio of 1.0004.

## Does a larger nursery close the gap?

The [CL-JSON profiles](flame-join.csv) put 739 ms in EGCL collection
and 139 ms in SBCL. A private build of 545c29d3 varied cons space and
the collection threshold inside the existing 16 MiB object space.
Separate traced runs counted which allocation triggered collection
during the checked request. [Two untraced runs per setting](nursery-screen.csv)
used reversed order on CPUs 2 and 3, with verification on other cores.

| Cons / object trigger (MiB) | Cons triggers | Object triggers | GC seconds | Peak process MiB |
|---|---:|---:|---:|---:|
| 4 / 8 (default) | 73 | 55 | 0.750, 0.727 | 363, 361 |
| 4 / 14 | 118 | 5 | 0.696, 0.700 | 364, 364 |
| 8 / 8 | 6 | 94 | 0.666, 0.694 | 373, 374 |
| 8 / 14 | 37 | 31 | 0.771, 0.632 | 381, 381 |

Doubling cons space shifted most collections to object allocation.
Increasing both limits nearly halved the trigger count, but collection
time still exceeded 630 ms. At 8 / 8, CL-PPCRE matching took 698–731 ms
versus 614–623 ms by default. At 4 / 14, Babel took 456–492 ms versus
226–363 ms. These short runs are noisy. They give little reason to
increase the default heap for every application.

### What moves during collection?

A private build counted work in each [pause](collection-work.csv) during
five checked diagnostic rounds on CPUs 0 and 1. The counters separate
first copies into survivor space from subsequent promotions to old space.
A pause can promote data made in an earlier phase. The extra tracing
and separate phase calls make this unsuitable for comparing wall times.

| Phase | Pauses | Pairs copied | Pairs promoted | Other bytes copied | Other bytes promoted | Pause ms |
|---|---:|---:|---:|---:|---:|---:|
| Build records | 11 | 1,045,335 | 734,468 | 10,349,744 | 7,952,592 | 127 |
| Encode | 64 | 307,587 | 686,979 | 109,179,792 | 30,650,512 | 280 |
| Decode | 54 | 1,399,813 | 1,127,458 | 20,545,872 | 42,145,104 | 417 |
| Check IDs | 0 | 0 | 0 | 0 | 0 | 0 |

Promoting 2.55 million pairs required a scan of each pair. That alone
accounts for 79% of 3.25 million old-pair scans. Narrower dirty cards
could only affect the remainder. Each input record already needs 12
pairs including its outer list cell, and the decoded list has a similar
shape. Even with no intermediate lists, five batches of 20,000 rows
create around 2.4 million pairs for those two trees.

## Reusing argument lists in APPLY and CONCATENATE

On the decode path through ACCUMULATOR-ADD-KEY, CL-JSON already has
a list of sequences. The compiler now lets CONCATENATE walk that list
directly when it knows the result type and the list is short and
proper. Previously APPLY spread the elements into an argument packet
and CONCATENATE built a new rest list. The T2 body of CAMEL-CASE-TO-LISP
shrank from 658 to 246 bytes.

The [matched flamegraphs](flame-join.svg) and [CPU seconds](flame-join.csv)
show 244 ms under key conversion, compared with 352 ms at 038e0aed.
The packet calls disappeared from this path. The new helper used 60 ms,
including 50 ms in %JOIN. The old CONCATENATE took 94 ms including 52 ms
in %JOIN. Other paths also varied between recordings. The size of the
timing change cannot be attributed to the helper alone.

The profiles use the second checked request on CPUs 2 and 3, Linux
x86-64, Intel Core Ultra 7 255H, EGCL with frame pointers and SBCL
2.6.11. At a requested 997 Hz the main threads yielded only 1,624 and
485 samples over 3.36 and 0.91 user seconds. Two stacks per system
lacked RUN. There were 11 and 9 unknown leaves, median stack depths
58 and 33, and no reported lost records. The chart scales observed
samples by thread CPU time. Short branches have substantial uncertainty.

[Seven randomized groups](join-json.csv) used the default release
builds with automatic promotion and timed the first checked request in
each fresh process. The median reduction was 2.03%, but the median
paired candidate/original ratio was 0.9955 with a 95% bootstrap interval
of 0.9489–1.0766. The wall-time result is inconclusive. The baseline
uses the merged 038e0aed code. The [independent workloads](join-controls.csv)
use four groups, reversing the order of all three processes each time.
Compilation starts with empty caches. Verification ran on other cores.

| Median seconds | Original | Candidate | SBCL | Candidate / SBCL | Gap closed |
|---|---:|---:|---:|---:|---:|
| CL-JSON | 3.9591 | 3.8788 | 1.0167 | 3.81× | 2.73% |
| Compile CL-PPCRE | 0.8532 | 0.6855 | 1.0055 | 0.68× | — |
| CL-PPCRE matching | 0.8989 | 0.8621 | 0.1691 | 5.10× | 5.04% |
| Babel | 0.2264 | 0.2507 | 0.0546 | 4.59× | −14.19% |

The compiler uses this idiom when generating structure names.
The controls cannot isolate its effect. Babel's median rose 10.8%,
while its four paired ratios were 0.64, 1.00, 1.00 and 1.37. In
[separate alternating CL-JSON requests](join-gc.csv) every pair saved
19,200,000 allocated bytes. Excluding the first pair, median GC time
fell from 768 to 719 ms and elapsed time from 3.551 to 3.535 seconds.
The reliable saving is the eliminated allocation.

## CL-JSON on merged main at 038e0aed

The [matched flamegraphs](flame-038e0aed.svg) and [operation totals](flame-038e0aed.csv)
cover the second checked round trip after one warmup. On CPUs 2 and 3,
EGCL with frame pointers used 4.04 seconds of main-thread user CPU,
4.54× the 0.89 seconds used by SBCL 2.6.11. These samples measure CPU
time. The earlier grouped measurements below estimate elapsed time.

| Operation | EGCL user s | SBCL user s | Excess s |
|---|---:|---:|---:|
| Decode | 1.723 | 0.328 | 1.395 |
| Encode | 1.486 | 0.408 | 1.077 |
| Collection | 0.773 | 0.134 | 0.638 |

The table charges collection separately. Key processing accounts for
0.450 seconds of the decode gap and association lists for 0.811 seconds
of the encode gap. RUN appeared in 4,048 of 4,052 EGCL samples and 898
of 900 SBCL samples. There were 27 and 22 unresolved leaves respectively.

Of 196 samples in EGCL’s old-pair scanner, 184 came from the promotion
worklist, 11 from dirty cards and one lacked a resolved caller in the
collector. The x86-64 loop takes a 48-byte work item for each 16-byte
pair. This includes space for the larger variable-sized object case.

### Stack traffic and time spent converting keys

![Generated stack moves during checked requests](frame-038e0aed.svg)

The [samples](frame-038e0aed.csv) show 27,950 stack moves in EGCL
generated code and 3,189 in SBCL on the second CL-JSON request. T1
accounts for 18,854 of the EGCL samples. After six warmups the EGCL
total still reached 27,097. More warmups made a larger difference to
Babel, where the count fell from 12,422 to 8,774.

Each profile used a fresh process on CPUs 2 and 3 and perf record on
the application thread with cpu_core/instructions/upp at period 200003.
The counts use the MOV and VMOV classifier in bench/fasl/traffic.py,
decoding from EGCL jitdump entries or SBCL 2.6.11 simple function
entries recorded after the request. They exclude implicit stack
accesses, native runtime functions and addresses outside the maps.
Inline data such as SBCL trap arguments can disrupt linear decoding.
The samples estimate instruction mix and cannot measure time saved.

Two [experiments](frame-trials-038e0aed.csv) used the mean user cycles
from two fresh-process pairs in opposite orders, measuring request two
on the application thread. Both prototypes started from 038e0aed.

| Experiment | CL-JSON | CL-PPCRE | Babel |
|---|---:|---:|---:|
| Broader T2 eligibility | +4.84% | +3.80% | −3.39% |
| Remove local copies before assigning stack slots | −3.32% | −2.27% | +1.39% |

The first prototype retained more library functions for promotion,
adding 2.8 MB to the image. Both versions installed 46 T2 bodies in
each CL-JSON run. The second prototype removed copies when the original
value remained available in the same block. Its [elapsed times](frame-time-038e0aed.csv)
varied widely. Across four alternating requests after warmup in one
process per version, median CL-JSON time rose from 2.878 to 3.090 s,
CL-PPCRE fell from 0.723 to 0.615 s and Babel rose from 0.276 to 0.479 s.
Allocation matched within each pair. Neither prototype was retained.

The matched CPU profiles above point to repeated work under
ACCUMULATOR-ADD-KEY. CAMEL-CASE-TO-LISP used 353 ms in EGCL and 35 ms
in SBCL, excluding GC. The EGCL T2 caller has 13 static calls in 658
bytes including cold paths. SBCL has two calls and a tail jump in
166 bytes. EGCL builds a packet for APPLY, then CONCATENATE builds
a rest list for the same sequences. CONCATENATE alone used 94 ms,
including 52 ms in %JOIN and 24 ms determining the result type.

### Pair scanning experiment

The [raw results](pairscan-038e0aed.csv) compare the merged runtime with
a prototype that scanned contiguous survivor pairs in place and queued
only indices for promoted pairs. Both builds used the default release
flags. Four timed requests per process followed one warmup, alternating
the two processes on CPUs 2 and 3. The first timed pair ran the prototype
first. Separate user counters cover two fresh-process pairs in reverse orders.

| Workload | Median elapsed before → after | Median GC before → after | Mean cycle change |
|---|---:|---:|---:|
| CL-JSON | 3.705 → 3.914 s | 712 → 684 ms | −1.09% |
| CL-PPCRE | 0.814 → 0.795 s | 17.7 → 17.9 ms | +0.42% |

Allocation was unchanged in every pair. Elapsed times varied widely
and the smaller worklist produced no consistent application speedup.
The prototype was set aside.

### String output allocation at 038e0aed

A second checked CL-JSON request allocated 1,208,651,680 bytes in EGCL
and 874,090,464 in SBCL, using each implementation’s own counter.
The [allocation samples](stream-sites-038e0aed.csv) cover EGCL’s
variable-sized object placement paths. They exclude conses and allocations
that bypass those paths. Each sample represents 4,093 sixteen-byte blocks.
The probe resolved frame-pointer return addresses against the live JIT map.
Periodic sampling can favor sites with particular allocation patterns.

Opening a buffered string stream accounted for an estimated 243 MB,
including 116 MB under the JSON decoder’s string accumulator. The generated
EGCL constructor calls the runtime twice, once for the initial character
buffer and once for the stream. Two isolated trials tested how much of
that allocation was necessary.

| Trial | Workload | Median elapsed before → after | Median allocated MB before → after |
|---|---|---:|---:|
| Smaller initial buffer | CL-JSON | 3.140 → 3.785 s | 1,209 → 1,184 |
| Smaller initial buffer | CL-PPCRE | 0.820 → 0.875 s | 287 → 287 |
| Combined growth changes | CL-JSON | 3.147 → 3.133 s | 1,209 → 1,163 |
| Combined growth changes | Babel | 0.227 → 0.306 s | 37 → 37 |

The [timed runs](stream-trials-038e0aed.csv) used the same warmup and
alternation as the pair experiment. Group zero is the warmup. The first
trial (streams) reduced initial capacity from 16 to 8 characters. Opening
streams saved about 51 MB, but growth and multi-chunk draining each added
about 15 MB. CL-PPCRE had no sampled calls to this constructor.

The second trial (combined) also copied the first short prefix into the
next buffer and stored full chunks without a separate length cons.
It saved 45.4 MB per JSON request. Draining a 16-character stream still
allocated 192 bytes including setup, up from 144. In [two reversed counter
pairs](stream-counters-038e0aed.csv), mean user cycles changed by −0.20%
on CL-JSON and −0.03% on Babel. Babel was slower in all four timed
pairs despite similar cycle counts. The cause remains uncertain.
Neither trial established a consistent elapsed improvement, so both
were set aside.

## CL-JSON after integrating main at 6976bc70

The [matched flamegraphs](flame-6976bc70.svg) and [operation totals](flame-6976bc70.csv)
cover the second request on CPUs 2 and 3 with frame pointers in EGCL.
EGCL used 4.05 seconds of main-thread user CPU and SBCL 2.6.11 used
0.92 seconds. RUN was visible in 4,059 of 4,064 EGCL samples and 922
of 925 SBCL samples. There were 21 and 20 unresolved leaves respectively.
The longest stacks were 57 and 32 frames deep.

| Operation | EGCL user s | SBCL user s | Excess s |
|---|---:|---:|---:|
| Decode | 1.729 | 0.326 | 1.403 |
| Encode | 1.503 | 0.434 | 1.069 |
| Collection | 0.770 | 0.140 | 0.630 |

The table excludes other work and samples missing RUN. Key handling
accounts for 0.445 seconds of the decode gap. Association lists account
for 0.770 seconds of the encode gap. The [profiling skill](../../.agents/skills/profile-performance-gap/SKILL.md)
shows how to rank these nested paths without counting them twice.

A separate unprofiled smoke run took 4.351 seconds against 0.938 on
SBCL (4.64×). CL-PPCRE took 0.873 against 0.238 and Babel 0.418 against
0.055. Each ran once on a shared host. Use the earlier grouped comparison
for the milestone estimate.

## Numeric work in Babel and CL-JSON at e7b8832f

The [earlier Babel stacks](babel-b28fee46.svg) and [new stacks](babel-e7b8832f.svg)
show encoding falling from 174 to 116 ms of sampled user time including
collection. SBCL used 12 ms. Decoding remains the largest difference.
See the [earlier](babel-b28fee46.csv) and [new](babel-e7b8832f.csv) breakdowns
with GC charged separately. These are diagnostic builds with frame pointers
after one warmup on Linux x86-64, CPUs 2 and 3. The application entry frame
appeared in 446/452 and 365/371 EGCL stacks and 43/46 and 39/41 SBCL stacks.

SBCL's UTF-16LE encoder used SHR RDX,8 and MOVZX EDX,DL. EGCL's 9,942-byte
T1 encoder had 56 calls, including a call to a 1,705-byte T2 LDB helper.
Lowering constant fields and branching directly on real signs removed
the sampled LDB and PLUSP subtrees, previously about 31 and 30 ms.

[Raw measurements](bit-fields-e7b8832f.csv) compare 618c3e9d with e7b8832f.
Six pairs alternated order. Intervals are 95% paired bootstrap estimates
with 10,000 draws and seed 9831.

| Application | User cycles | Instructions |
|---|---:|---:|
| Babel | −17.25% [−18.41, −13.74] | −15.83% [−15.88, −14.17] |
| CL-JSON | −0.44% [−1.26, +0.10] | −0.54% [−0.67, −0.27] |
| CL-PPCRE | −0.58% [−1.00, +0.20] | −2.41% [−2.95, −2.12] |

In four separate alternating groups Babel elapsed medians went from 298
to 273 ms against SBCL 2.6.11 at 34 ms, still 8.06× slower. The first
candidate took 497 ms. The paired interval spans −15.85% to +71.8%, so
a wall-time gain remains uncertain. The independent [RGB sum](../numbers/channels.lisp)
checks each channel. Run each timed form separately after the warmup.
The short case took only 5 ms on the candidate. Four passes over all
24-bit inputs took 1.781 s before, 0.334 s after and 0.411 s on SBCL
(four groups, substantial variation).

The [current CL-JSON stacks](flame-e7b8832f.svg) and [breakdown](flame-e7b8832f.csv)
show 1.335 extra seconds decoding, 0.898 encoding and 0.651 collecting.
Key handling accounts for 0.412 of the decode gap and association lists
for 0.691 of the encode gap. RUN appeared in 3,853/3,858 EGCL and 927/930
SBCL samples. Both profiles had 24 unresolved leaves.

## Survivor storage experiment on 618c3e9d

[Raw measurements](survivors-618c3e9d.csv) compare the current collector
(before) with an experimental pair of 512 KiB areas for small objects
surviving a minor collection (after). The prototype indexed their
descriptors by block offset and boxed overflow. It was set aside.

| Median | Before | After | SBCL 2.6.11 |
|---|---:|---:|---:|
| CL-JSON seconds, 9 groups | 3.959 | 3.867 | 0.964 |
| CL-JSON peak MiB | 351.5 | 356.0 | 132.8 |
| GC seconds, 4 separate TIME groups | 0.810 | 0.717 | 0.141 |
| YASON seconds, 6 groups | 0.859 | 0.882 | 0.022 |

On the same Linux host and CPUs as below, paired.py with nine groups
gave an elapsed ratio of 0.965 (95% interval 0.861–1.004). In the
separate counter runs user cycles fell 2.25% (1.71–3.22%) on CL-JSON.
CL-PPCRE and Babel were inconclusive. The extra 4.5 MiB of peak
memory and uncertain elapsed benefit outweighed the pause reduction.
YASON improved in five pairs despite the higher standalone median.
The json-time rows use the [nursery protocol](../characters/README.md#cl-json-collection-frequency)
with default sizes. Their peak KiB values were converted from rounded MiB.

## Method selection at 618c3e9d

[CL-PPCRE flamegraphs](ppcre-618c3e9d.svg) and [sampled seconds](ppcre-618c3e9d.csv)
use the same second-request procedure as d11efd66 below. Of 605 EGCL
and 120 SBCL samples, 3 and 2 lacked RUN, 49 and 1 had unknown leaves.
Under SCAN, EGCL spent 0.014 user seconds selecting applicable methods,
down from 0.235. Receiver observation fell from 0.096 to 0.043.
A function no longer goes through Gray stream classification, and
the method cache can serve two arguments when only the first affects
selection. Compare absolute timings cautiously given clock variation.

[Raw pairs](dispatch-618c3e9d.csv) compare d11efd66 with 618c3e9d
using the measurement order and bootstrap procedure below. The
[table workload](../dispatch/table.lisp) calls a generic with two
arguments and a keyword 200,000 times after 1,000 warmup calls.
Run it like the timestamp case. Its SBCL times are only 2–4 ms.

| Median elapsed seconds | Before | After | SBCL | After / SBCL | Gap closed |
|---|---:|---:|---:|---:|---:|
| CL-PPCRE | 1.031 | 0.743 | 0.162 | 4.58× | 33% |
| Table | 0.248 | 0.214 | 0.0025 | 85× | 14% |

All four groups improved on each workload. Median paired reductions
were 28% (95% interval 6–46%) and 25% (5–54%). The six counter
pairs show −17.6% cycles on CL-PPCRE (−18.6 to −16.8%), +0.7%
on CL-JSON (−0.4 to +1.1%) and −0.04% on Babel (−0.9 to +1.7%).
Only CL-PPCRE showed a clear change in cycles.

## Constant integer fields in FORMAT at d11efd66

One padded field made EGCL parse the entire constant control on every
line. SBCL's LOG-LINE calls FORMAT-PRINT-INTEGER for the two padded
fields. EGCL now records their widths and pad characters at compile time.

Compare the [earlier stacks](ppcre-b28fee46.svg) and [operation totals](ppcre-b28fee46.csv)
with the [new stacks](ppcre-d11efd66.svg) and [operation totals](ppcre-d11efd66.csv).
The second checked request used the sampling procedure below after
one complete warmup. Excluding GC, LOG-LINE fell from 0.894 to 0.401
main-thread user seconds. The parser accounted for 0.406 seconds
before and no samples after. SCAN-TO-STRINGS now dominates. Of 1,241
EGCL and 224 SBCL samples after the change, 5 and 2 lacked RUN,
111 and 8 had unresolved leaves. Median depths were 49 and 28.

[Raw measurements](format-d11efd66.csv) compare b28fee46 (before)
and d11efd66 (after) on CPUs 2 and 3, Core Ultra 7 255H, Fedora x86-64.
Four groups timed fresh processes in table order, reversed in even
groups. CL-PPCRE uses run.py's checked first request. Run the independent
[timestamp workload](timestamps.lisp) via EGCL standard input or SBCL
--script. It times 200,000 timestamps after 5,000 warmups.

| Median elapsed seconds | Before | After | SBCL 2.6.11 | After / SBCL | Gap closed |
|---|---:|---:|---:|---:|---:|
| CL-PPCRE | 1.615 | 0.995 | 0.116 | 8.58× | 41% |
| Timestamps | 0.646 | 0.140 | 0.073 | 1.94× | 88% |

The small sample and large variation limit precision. Paired median
reductions were 40% (95% interval 33–50%) and 76% (45–85%). Separate
user-mode perf stat runs attached to the process over the first
request, alternating order for six pairs. Median paired cycle changes
were −33.3% for CL-PPCRE (−33.7 to −31.6%), −0.3% for CL-JSON
(−1.5 to +0.3%) and +0.6% for Babel (−0.3 to +1.7%). The latter two
are inconclusive. Intervals resample whole pairs 10,000 times with
seed 9831. Missing fields indicate separate measurement runs.

## Inclusive CL-JSON costs at b28fee46

[Updated flamegraphs](flame-b28fee46.svg) and the
[comparison by operation](flame-b28fee46.csv) repeat the procedure below.
The application threads used 4.00 and 0.88 user seconds respectively.
The 3.12 second gap includes 1.49 decoding, 0.97 encoding and 0.63
collecting garbage. Under encoding, association lists alone account
for 0.78 seconds of excess work. The optional dispatch helper contains
calls to method bodies, so its entire width cannot be saved by making
method selection faster.

RUN appeared in 4,000 of 4,004 EGCL samples and 860 of 862 SBCL
samples. Median depths were 56 and 32, with 28 and 18 unresolved
leaves. Sampling is diagnostic. Compare the release builds separately.
In six alternating pairs against 7d872e86, CL-JSON user cycles fell
in every pair (median 2.34%). PPCRE and Babel were mixed.
See also [exact proration](../numbers/README.md#exact-proration-on-linux-x86-64).

## Inclusive CL-JSON costs at 197e92df

[Matched flamegraphs](flame-197e92df.svg) and the
[comparison by operation](flame-197e92df.csv) show the first checked
request on a Core Ultra 7 255H, Fedora Linux x86-64, CPUs 2 and 3.
EGCL used 3.77 main-thread user seconds and SBCL 2.6.11 used 0.76.
These are single diagnostic samples. Use repeated unprofiled timings
for speed claims.

After accounting for GC separately, decoding explains 1.46 seconds
of the difference. Key handling contributes 0.42 seconds of that,
split between case conversion and interning. Encoding accounts for
0.95 seconds, including 0.74 under ENCODE-JSON-ALIST. Those costs
include the callees. Removing a dispatch frame alone would leave
most of the work underneath it intact.

To reproduce the sampling conditions, build with
`RUSTFLAGS="-C force-frame-pointers=yes" compiler/bootstrap/build-cold.sh --bundle`.
The ordinary release build lost the RUN ancestor in 37% of samples.
Use run.py's JSON prelude, READY and GO with fresh caches. Set
EGCL_PERF_MAP and EGCL_PERF_JITDUMP to fresh disk-backed paths.
Between BENCH-READY and BENCH-DONE attach
`perf record --no-buildid --no-inherit -F 997 -g --user-callchains -e cpu-clock:u -t PID`
to the main thread of each process. Take user ticks from field 14 of
/proc/PID/task/PID/stat over that interval. Compiler workers are excluded.

Decode `perf script -F ip,sym` with the EGCL map. For SBCL enumerate
SB-VM:MAP-CODE-OBJECTS after the run and before exiting. For each
entry use its simple function name, instruction address and text length.
The instruction address on this build is the tagged function address
minus the pointer lowtag (11) plus the instruction offset (16).
A post-run map can miss moved code.

Multiply sample fractions by measured user seconds. EGCL recovered RUN
in 3,769 of 3,773 stacks and SBCL in 761 of 765. Median depths were
57 and 32 including inline frames. No lost events were reported.
34 and 12 leaves were unresolved. Some anonymous intermediates remain
unknown on paths totaling 1.04 and 0.08 seconds respectively. Use
visible ancestors for attribution and verify the children separately.

The comparison assigns each sample once. Separate collect_at_poll
and SUB-GC first, then group by the outer encode or decode call.
Within decoding, identify key processing before number parsing,
string decoding and token reading. Within encoding, identify alist
encoding before error handling. The stack views retain GC at the
point of interruption, which can differ from the source of allocation.

## Where the application thread spends its work at 8a7ec072

![Application thread counts and tier samples](thread-8a7ec072.svg)

On the second CL-JSON run EGCL executed 40.13 billion instructions
and SBCL executed 8.86 billion. EGCL retired 495 million near calls
against 147 million and 8.35 billion stores against 1.30 billion.
Disabling automatic T2 raised the EGCL instruction count to 46.78
billion. The remaining gap spans both generated code and the runtime.

The difference in Babel was larger. EGCL retired 133 million near
calls against 182 thousand. In a separate warm EGCL branch trace,
roughly a third of 85,087 sampled call edges belonged to one chain
through %ASH, key_operation and integer_operation. A single source
operation can account for all three calls. CL-PPCRE also spent most
of its sampled instructions in T1, with 306 million near calls across
all code against 30 million in SBCL.

[Thread counts](thread-8a7ec072.csv) use one fresh process per
configuration on CPUs 2 and 3 of an Intel Core Ultra 7 255H, Linux
x86-64, SBCL 2.6.11. Run the application prelude through BENCH-READY,
attach perf stat with --no-inherit -t PID and the six cpu_core user
events named in the CSV, then measure each of two consecutive GO
requests through BENCH-DONE separately. The t1 control sets
EGCL_AUTO_T2=0. Counts include library and runtime code on the
application thread. They exclude worker threads and kernel work.
Near calls exclude tail jumps. These single observations diagnose
code generation and cannot establish elapsed-time improvements.

[Tier samples](tier-8a7ec072.csv) come from separate runs on CPUs
0 and 1 using cpu_core/instructions/upp with period 400009 and
the same thread scope. A diagnostic build published anonymous T1
ranges in the JIT dump. Later names at the same address take
precedence. Anonymous and stack move columns are subsets. Stack moves
count sampled MOV and VMOV instructions addressing RBP or RSP.
Sampling can bias short instruction sequences. The separate branch
trace used any_call,u with a period of 50021 retired near calls.

## Performance branch at ccbf2560

All fourteen workloads passed three times on both systems. On this
Intel Core Ultra 7 255H running Linux x86-64, EGCL was faster on
warm pixel sums and audio mixing, recursive Fibonacci and Ironclad
compilation. CL-PPCRE compilation was within 1%. SBCL used less idle
memory throughout. First calls remained expensive. The audio mix
took 2.41 seconds on EGCL and 34 ms on SBCL before warming up.

![Application time and memory at ccbf2560](comparison-ccbf2560.svg)

[Suite medians](comparison-ccbf2560.tsv) use CPUs 2 and 3 and three
fresh processes per workload with SBCL 2.6.11. The runner completed
EGCL before starting SBCL. CL-JSON took 5.24 vs 0.81 seconds (6.46×).
The [21 randomized CL-JSON groups](../characters/json-ccbf2560.svg)
used fresh matched controls and gave 5.04 vs 0.92 seconds (5.47×).
The different gaps show the uncertainty of a short sequential run.
Babel and CL-PPCRE matching remain 35.5× and 22.1× slower, respectively.

## Earlier comparison at a2d16d3d5

EGCL summed grayscale pixels **14.2× faster** and mixed audio blocks
**1.5× faster** on the second call. First-call latency matters for
short jobs. EGCL took 1.95 s for the first audio mix against SBCL's
47 ms. EGCL also ran recursive Fibonacci **2.2× faster** and compiled
and loaded Ironclad **2.1× faster**. CL-PPCRE compilation was within
5%. SBCL was faster on the other nine workloads and retained less
memory after collection on all fourteen.

These are medians of three fresh processes per workload on an Intel
Core Ultra 7 255H running x86-64 Linux, with EGCL `a2d16d3d5` and
SBCL 2.6.10. Rows are sorted by EGCL time divided by SBCL time,
with incomplete comparisons last. The three warm rows were rerun
together on both Lisps after adding a REPL response between calls.
That run overlapped part of the SBCL Ironclad build. These numbers
describe this machine under load.

![EGCL and SBCL time, peak RSS and idle RSS on fourteen workloads](comparison-a2d16d3d.svg)

This suite compares EGCL with SBCL on small programs. It also tracks
which libraries EGCL can run. A workload that fails on EGCL stays in
the chart as a target. The [saved results](comparison-a2d16d3d.tsv) hold the
EGCL commit, both versions and the platform.

## Run it

The suite, paired runner and JSON diagnostics suppress both startup
files and the banner in EGCL and SBCL. Keep workload dependencies in
the explicit setup forms so the runs do not depend on local init files.

Run from the repository root on Linux with Python 3.9+, SBCL, Git and
[ocicl](https://github.com/ocicl/ocicl):

```sh
python3 bench/apps/run.py --build-head          # full comparison, three runs
python3 bench/apps/run.py --runs 1 fib babel    # quick check with target/release/egcl
python3 bench/apps/run.py --lisp egcl ppcre     # one Lisp only
python3 bench/apps/chart.py                     # SVG beside build/bench-apps/results.tsv
```

`--build-head` builds the bundled `egcl` from the committed sources at
`HEAD` with `compiler/bootstrap/build-cold.sh --bundle`. Local edits do
not affect it, and the TSV records the commit. Without it, the runner
uses `target/release/egcl`, or the file `--egcl` names. It records the
commit that `--egcl-commit` gives, or `local`. Only publish results that
name their commit, for example
`--egcl /usr/bin/egcl --egcl-commit 15d448e2cf62` for the packaged build.

The first run fetches the [pinned libraries](ocicl.csv) into
`build/bench-apps/deps/`. Alexandria, Babel and trivial-features are the
Evergreen ports from `tests/asdf/ports/`. CL-PPCRE and CL-JSON are
upstream. Each Lisp's output goes to `build/bench-apps/LISP.log`. A failed
or timed-out workload has blank measurements. The runner continues and
exits nonzero.

## Compare two EGCL builds on CL-JSON

Build each revision with plain `make` and keep both executables. Run on
a quiet machine with the same CPU affinity for all three engines.

```sh
taskset -c 2,3 python3 bench/apps/paired.py path/to/original/egcl \
    path/to/candidate/egcl build/bench-apps/json-pairs
```

The output directory must be new. Each of the 21 blocks runs both builds
and SBCL in a seeded random order. Each process loads the same workload
and checks the sum of IDs over five round trips. Each engine has its own
cache. Setup is untimed. The driver clears EGCL tier and perf overrides.

`samples.csv` records run order, elapsed seconds and process CPU seconds
(including compiler threads). CPU time
comes from Linux process ticks sampled around the timed region. The
environment file records tick frequency, affinity, versions and EGCL
executable hashes. Keep the revision IDs alongside those hashes.
Each process has a separate log. A failed trial stops the comparison
and preserves earlier rows.

The reduction and fraction of the SBCL gap closed use the three elapsed
medians. The paired estimate instead takes the median of within-block
candidate/original ratios. Its 95% percentile interval resamples whole
ratios 10,000 times with seed 5066. Use `--runs 1` for a smoke test.

## Diagnose CL-JSON

After `make`, run `python3 bench/apps/diagnose-json.py` to collect
per-phase timings and allocation counts for both Lisps. The logs in
`build/bench-apps/{egcl,sbcl}-json-diagnostics.log` include five rounds
of record construction, encoding, decoding and ID validation.

The last three measurements encode one batch three ways. Compare
**Generic rows** with **Known alist rows** to measure the cost of
asking CL-JSON to choose a representation for each row. Both use the
same outer loop. The probe requires both outputs to match the original
encoder character for character. Each Lisp reports its own allocation
counters. These probes leave the benchmark and chart data unchanged.

## Update the published chart

```sh
python3 bench/apps/run.py --build-head
cp build/bench-apps/results.tsv bench/apps/comparison.tsv
python3 bench/apps/chart.py bench/apps/comparison.tsv
```

`chart.py` reads only the TSV. The same TSV always gives the same SVG.

## Method

Each sample is a fresh process. The runner starts the Lisp's REPL with
its standard input on a pipe. It sends forms and waits for marker lines
on standard output. Both implementations use the same external
wall clock.

1. **Setup (untimed).** Load ASDF for SBCL, point ASDF at the pinned
   libraries only, then load the workload's `setup.lisp` and `run.lisp`.
   Loading compiles the workload.
2. **Execution (timed).** Call `BENCH-APP::RUN` in a `HANDLER-CASE`. The
   time runs from sending the form to reading `BENCH-DONE`. `RUN` checks
   its own answer and signals an error if it is wrong.

`idle` measures only the time from launch to the REPL's first response.
All three `compile-*` rows time `ASDF:LOAD-SYSTEM` with an
empty compiled-file cache for each sample. Ironclad's dependency, Bordeaux
Threads, compiles untimed during setup. The other workloads share a warm cache for each
Lisp, so their untimed setup stays short. The table reports medians of
three samples (`--runs`). Each phase has a time limit of 300 s
(`--timeout`).

The default runner takes three samples in a fixed order with no CPU
pinning. Individual reports describe any changes to that protocol.
Use it to see broad trends between commits. To decide about a compiler
change, use a paired protocol.

### Warm throughput

Throughput comparisons use only warmed execution. By default both Lisps run
12 untimed checked requests (100 for gzip), wait 250 ms and cross a REPL boundary
before timing. The TSV records the count in `warmups`. Startup and
cold compilation retain their original definitions. Historical
TSVs retain their original labels and measurements.

The Babel runner also checks the EGCL code map before and after
measurement. Missing or changing T2 converter entries invalidate
the sample. Gzip requires T2 compression and decompression and a
stable Chipz and Salza2 map. Other workloads are labelled warm. Verify their hot
functions separately before attributing a result to T2.

The pixel and audio kernels use identical array declarations and
`(optimize (speed 3) (safety 1))` on both implementations. They use
synthetic inputs prepared during setup. They isolate operations used
in image and audio processing and exclude file decoding. The float
recurrence follows Miser's `tools/benchmark.lisp`. Its application
suite uses Imago and Bordeaux-FFT for different workloads, so these
numbers cannot be compared directly with Miser's chart.

## Workloads

| Workload | What it does |
|---|---|
| `brightness` | Sum 64 passes over a 2048 × 2048 grayscale image, checking each total |
| `mix` | Mix 16,384 pairs of 4,096-sample double-float blocks, changing the first sample and checking the final output |
| `floats` | Iterate `x = (x + 0.25) × 0.5` a million times from 1.0d0 and check for 0.25d0 |
| `compile-ppcre` | Compile and load CL-PPCRE, then check the start and end of a regex match |
| `idle` | Start the REPL and answer once |
| `fib` | `(fib 32)` with no declarations |
| `tak` | `(tak 18 12 6)` 200 times |
| `sort` | `SORT` a 10⁶-element simple vector with `#'<`, then check it |
| `hash` | 200,000 string keys in an `EQUAL` table: insert, look up, remove half |
| `babel` | Encode and decode 1 MB of mixed-script text as UTF-8 and UTF-16LE, ten times |
| `compile-alexandria` | Compile and load Alexandria from source through ASDF |
| `compile-ironclad` | Compile and load Ironclad (about 41,000 lines) from source, then check a SHA-256 digest |
| `ppcre` | Parse 100,000 Apache log lines with CL-PPCRE and count clients and statuses |
| `json` | Encode and decode 20,000 records with CL-JSON, five times |
| `log` | Read a 40,000-line Apache access log file with READ-LINE, match each line with CL-PPCRE and count clients and statuses (Miser's `log`) |
| `compression` | gzip 2.1 MB of generated text and binary data with Salza2 and inflate it with Chipz (Miser's `compression`) |

`log` and `compression` are Miser's application workloads
(tests/bench/benchmarks in Miser). Miser reads the Elastic Apache log
sample and the Canterbury corpus; these generate comparable inputs
during setup instead, so they need no download beyond the pinned
libraries. Miser's `sudoku`, `fft`, `imago`, `maxima` and Coalton
workloads are not ported. The next section says what `sudoku` and `fft`
need. On one shared x86-64 host, a single timed run of `log` took 0.79 s on EGCL against
0.16 s on SBCL 2.6.11, and `compression` took 1.70 s against 0.07 s.

### What `sudoku` and `fft` need

On 2026-12-18 neither library was available offline. A Miser checkout
holds only pin files for them in `tests/bench/deps/`. Its
`tests/bench/prepare.py` fetches the sources into `build/bench/`, which
had not been run. Neither library was in the ocicl directory
(`~/.local/share/ocicl`), in a local Git checkout or in Quicklisp.

To port a workload, add its pins to `ocicl.csv` as `git+https` entries,
as the Alexandria and Babel rows do. Copy Miser's
`tests/bench/benchmarks/NAME/setup.lisp` and `run.lisp` into
`workloads/NAME/`. Replace their `MISER-BENCH/NAME` packages with
`(in-package :bench-app)`, keep `RUN`, and register the name as
described below.

| Workload | Library pin | Data | Miser port |
|---|---|---|---|
| `sudoku` | Screamer, `https://github.com/nikodemus/screamer.git` at `ce50614024de090b376107668da5e53232540ec7` | None. It solves the three puzzles in Screamer's `doc/examples/sudoku.lisp`. | `deps/screamer/clisp+miser.patch` turns the example's `VAR-INTEGER-LIST`, `CHUNK` and `RUN` into `CL:DEFUN`, because Screamer's code walker rejects the `MACROLET` in Miser's `LOOP` expansion. Check EGCL's `LOOP` expansion the same way. |
| `fft` | Bordeaux-FFT, `https://github.com/ahefner/bordeaux-fft.git` at `4a1f5600cae59bdabcb32de4ee2d7d73a9450d6e` | `test/data/librivox/sense_and_sensibility_01_austen_64kb-0880.wav` from PocketSphinx, `https://github.com/cmusphinx/pocketsphinx.git` at `1f146934e0735ca1e65143f959f670c67c5ac303` (a 16 kHz mono WAV, read sparsely) | None. The setup loads the system. The run computes a power spectrogram with 512-sample Hann windows and 50% overlap. It checks the dimensions `(185 257)`, the total `18398.11814717338d0` and bin `(150 5)`, `39.19938354717512d0`. |

`sudoku` loads `screamer` with ASDF, then compiles and loads the
example file. `fft` reads the WAV during setup, outside the timed part.
Without the WAV, generate a fixed signal in setup instead, as `log`
and `compression` do, and record new check values from SBCL.

To add a workload, make `workloads/NAME/run.lisp`. Begin it with
`(in-package :bench-app)` and define `RUN`. Put untimed `ASDF:LOAD-SYSTEM`
calls in `workloads/NAME/setup.lisp`. Then add the name to `SUITE` in
`run.py` and a title to `TITLES` in `chart.py`. Pin any new library in
`ocicl.csv`.
