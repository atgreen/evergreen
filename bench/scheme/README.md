# Scheme benchmark protocol v1

Run in a clean Linux checkout with Python 3, Git, GNU time, the native
build prerequisites and the reference implementations on PATH. Run
`make test-lisps` first to build the pinned Chibi. The first benchmark
run fetches [r7rs-benchmarks](https://github.com/ecraven/r7rs-benchmarks/tree/85f6acdc4cc4e2b857f307ba56bd0ba931dcccd1)
under build/. Keep the checkout clean.

```sh
make egscm
python3 bench/scheme/run.py --samples 1 --out survey.jsonl
python3 bench/scheme/run.py --engines t1 t2 auto --cases sum sumfp --out focus.jsonl
python3 bench/scheme/run.py --out session.jsonl
python3 bench/scheme/report.py session.jsonl
target/release/egscm bench/scheme/tier.scm
```

The default executables are target/release/egscm, chezscheme, guile,
racket and build/chibi-scheme/chibi-scheme. Override with EGSCM, CHEZ,
GUILE, RACKET or CHIBI_SCHEME (the last is a directory). Run from the
repository root. A failed case is recorded and the driver exits nonzero
after trying every combination. Use a fresh output name for each run.

## What is measured

[v1.json](v1.json) fixes the 20 programs, source revision and input
sizes. A string replaces the complete input. An integer replaces just
the upstream repetition count, retaining the upstream data and answer.
`--scale 2` doubles the repetition count. All engines use the same input
and work per batch. Preserve the upstream algorithm, hide procedure and
correctness predicate. Replace its driver with [measure.scm](measure.scm).
Chez uses its native Scheme environment. Racket CS uses its R5RS language
for mutable pairs, plus timing and compatibility bindings. Guile runs in
R7RS mode. Optimizer settings are the defaults. Record these dialects
when interpreting results.

Each trial shuffles engine/program pairs using the seed, then launches
a new process per pair. Double the calibration batch until it takes at
least 50 ms. Validate each calibration and the measured batch using the
upstream predicate on the final result. The reported time divides one
further timed run by its batch size. This includes GC during execution.
`process_ms` includes startup, compilation, calibration and validation,
so it cannot be compared as fixed-work startup latency. GNU time records
peak RSS in KiB. See the separate deployment checks for startup.

The report shows medians and median absolute deviations. Its intervals
resample processes independently within each case and engine, keeping
the case list fixed. It refuses an aggregate for incomplete cases or
fewer than ten samples. Values above one favor Evergreen automatic mode.
Repeat in a second session on a different day. Run on an otherwise idle
machine with fixed power settings for claims. Keep diagnostics separate.

## Source files and first versus repeat launch

All seven commands receive source. The harness does no separate compilation
of the benchmark. It uses `egscm --tier MODE file.scm`,
`chezscheme --script file.scm`, `guile --r7rs file.scm`, `racket file.scm`
with `#lang r5rs`, and `chibi-scheme file.scm`. In the calibrated protocol
above, each engine gets the same pathname again for subsequent trials of
that case. Guile can reuse its compiled .go file. Source loading and
calibration precede the timed batch. Any compilation or garbage collection
that occurs during that batch counts.

To measure the cost of running a script from the shell, use the separate
[script driver](scripts.py). Each launch does exactly one v1 batch,
including its specified repetition count and result check.

```sh
python3 -B bench/scheme/scripts.py --samples 10 --out launches.jsonl
python3 -B bench/scheme/report.py --launch first --by-case launches.jsonl
python3 -B bench/scheme/report.py --launch repeat --by-case launches.jsonl
```

Randomize the pairs. Within each pair start two separate processes in
order on the same source file. Give each pair a new directory and empty
XDG cache. Enable Guile auto-compilation and require a nonempty .go file
after the first run with unchanged inode, size and modification time after
the second. System libraries may be precompiled and the OS file cache can
be warm throughout. The wall clock wraps GNU time and includes startup,
input, loading, compilation, execution, verification and process exit.
Record peak RSS in KiB. This measures script latency, not a reboot or
the startup of a saved executable.

### First and repeat measurements

The raw records and case report
use the same hardware, versions and conditions as the vector experiment.
The driver at 49d79c3c4 used the f8d13022b executable. The intervening
changes only touched tests and benchmark tooling. Run the commands above
with seed 816. All 2,800 launches checked their answers. One engine's
library installation changed during the run, invalidating its timings.

| Rival | Auto time / rival on first launch | Auto wins | Auto time / rival on repeat | Auto wins |
| --- | ---: | ---: | ---: | ---: |
| Chibi | 1.048 | 4/20 | 1.053 | 3/20 |
| Chez | 3.255 | 0/20 | 3.246 | 0/20 |
| Guile | 1.424 | 2/20 | 5.982 | 0/20 |

The ratios are geometric means over programs. For example, the sum
script took 352.93 ms in automatic mode, then 353.79 ms. With Guile
it took 198.30 ms then 65.33 ms. Median first-launch peak RSS was
156,774 KiB for Evergreen and 41,666 KiB for Guile. The latter fell
to 19,138 KiB on repeat. Guile's [compiled file cache](https://www.gnu.org/software/guile/manual/guile.pdf#page=81)
is an important advantage for repeated scripts. [Chez](https://cisco.github.io/ChezScheme/csug/use.html)
can also accept precompiled files. Our command always passed source.

Prepare dependencies before a run and keep the installation fixed
throughout.

## Check the Fourier transform on nonzero inputs

The fixed FFT workload uses zero-filled data. Keep that workload
unchanged for comparisons. Run `python3 -B bench/scheme/check-fft.py`
to check the same pinned transform separately with signed complex
inputs of lengths 2, 4, 8, 32 and 128. Python computes each frequency
directly by summing the weighted samples. Require all 348 real and
imaginary components to be finite and within 1e-9 of the reference.
At f8d13022b the largest absolute difference was 8.26e-12 in each
of the three native modes.

## Baseline before tuning

Raw survey and [focused samples](baseline-sum.jsonl)
used revision 7a43d96a8, Linux x86-64 on an Intel Core Ultra 7 255H
with the powersave governor, 16 logical CPUs available, no affinity or
extra memory cap. Other builds were running. The survey has one sample
per combination and is exploratory. Reference versions were Chez 10.0.0,
Guile 3.0.9, Racket CS 9.2 and Chibi 0.12.0 at 56295fae015e25f790f6a71b8ae64643ec663df0.

* The four references passed 20/20. Evergreen passed 17/20 in each
  mode. The ctak, parsing and scheme scripts refer to later definitions.
  Keep these failures in the baseline.
* The ten-process integer sum medians were 63.533 ms in T1, 62.758 ms
  in forced T2 and 63.115 ms in auto. Doubling work gave 127.454 ms in
  auto (median of three). The floating-point medians were 66.927,
  66.788 and 67.498 ms respectively. These are five sums to 10,000.
* The separate [tier probe](tier.scm) printed 1, 500000500000 and 2.
  This proves promotion for that procedure. The anonymous loops in
  other programs need their own evidence. Run
  `perf record -e cycles:u -- target/release/egscm bench/scheme/tier.scm`
  then `perf report --stdio`. Samples included packet assembly, capture
  and extension. Inspect `application`, `save-next` and `dispatch` in
  languages/scheme/compiler.lisp. Even a nested binary operation can
  allocate a callback and return through the dispatch loop.
* A clean build ran examples/scheme/escape.scm through the native REPL,
  as a script, twice as a saved application, and under Node 26.15.
  Chrome 159 and Firefox 162 also evaluated its forms at the browser
  prompt. Each returned (42 100). See the [build instructions](../../docs/user/scheme.md).

## Immutable arithmetic bindings

[Ten fresh processes per combination](direct.jsonl) at ca5c27eea
on the same machine gave these median times for five sums to 10,000.
Reproduce with the focused command above. Automatic mode ran 2.44
times as fast for integers and 2.29 times as fast for floating point.

| Program | T1 ms | Forced T2 ms | Automatic ms |
| --- | ---: | ---: | ---: |
| sum | 25.876 | 25.769 | 25.873 |
| sumfp | 29.730 | 29.535 | 29.511 |

The compiler recognizes the specific immutable numeric procedure
imported from (scheme base). Its arguments can still save a continuation.
The primitive itself cannot, so the caller uses its answer directly.
All modes benefit. These exploratory results do not establish a T2 win.

## 🌲 Integer sums at 3ed46b2b4

Raw samples from ten processes per cell on the same
Intel Core Ultra 7 255H. Reproduce with the command below. Times are
median milliseconds for five sums from zero through 10,000. Each
calibration and timed batch passed the upstream check for 50,005,000
or its floating-point equivalent.

```sh
python3 bench/scheme/run.py --cases sum sumfp --samples 10 --out loop.jsonl
python3 bench/scheme/report.py loop.jsonl
```

| Program | T1 | T2 | Auto | Chibi | Chez | Guile |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| sum | 0.4190 | 0.1198 | 0.4531 | 1.7675 | 0.0696 | 0.0794 |
| sumfp | 20.382 | 20.094 | 20.387 | 7.6324 | 0.3218 | 4.3752 |

The compiler turns eligible named lets into a loop in shared Core.
Assignments snapshot all new arguments before replacing the old values.
Small integers use a checked machine operation. Other values use Scheme
arithmetic. Automatic mode beat Chibi on the integer case in this local
run. It trailed T1 by 8% and lost every other comparison with another
Scheme. These measurements overlapped regression testing on an
uncontrolled host. The suite gate remains open.

The new [diagnostic probe](loops.scm) checks the inner procedure across
one long call or a batch of shorter calls. It runs separately from the
timing harness. On Linux x86-64 use

```sh
echo '100000000 1' | EGCL_TRACE_ENTRY_COST=1 target/release/egscm bench/scheme/loops.scm
echo '10000 12000' | EGCL_TRACE_ENTRY_COST=1 target/release/egscm bench/scheme/loops.scm
```

The long call with loop checkpoints returned 5000000050000000. The
runtime reported a 290381 microsecond worker restore, promotion at
323.76 ms and entry into optimized code at 323.78 ms. Across 12000
short calls the procedure stayed at tier 1. Each input still returned
50005000. Changing the tier during a call requires an OSR checkpoint
where the new code can import the current values of the loop variables.

The runtime now counts sustained loop samples across calls within one
input. With this change the second probe switched to T2 after 318 ms,
including 284 ms restoring the background compiler. The result stayed
50005000. The short calibration window in v1 can end before this happens.
Keep that window fixed for the original comparison. Run
`python3 tests/languages/scheme-loop-tier.py` to verify short, long and
repeated loops and to bound their allocation separately from timing.
(That test went with the trampolined build.)

## Internal recursion

Run `target/release/egscm bench/scheme/internal.scm` in a fresh process
for each sample. The output gives the sum, elapsed ticks and ticks per
second. Three automatic-mode runs at 4fc789c77 took 521280, 523591 and
511473 microseconds. After lowering unmodified local tail-recursive
procedures they took 9782, 9755 and 9730 microseconds. All six results
were 500000500000. The [adversarial test](../../tests/languages/scheme-arithmetic.py)
replaces a local procedure through a nested closure and calls the old
procedure. Its recursive call must still use the new binding.

## Full 20-program run at af6f2204c

All 1,400 samples and medians, dispersion, wins,
losses and confidence intervals. Use the benchmarked
revision for the binary and the current reporting script.

```sh
python3 bench/scheme/run.py --samples 10 --out full.jsonl
python3 bench/scheme/report.py --by-case full.jsonl
```

The upstream checks passed in every process. This is a single exploratory
session on the same Intel Core Ultra 7 255H with CPUs 0–15 and the powersave
governor. Regression tests, builds and some other measurements overlapped.
No dedicated runner or second day was used. The ratios below give Evergreen
time divided by the rival's time, so **smaller is better**. The detailed
report uses the inverse ratio for the goal's performance gate.

| Rival | Auto time / rival time | Auto wins | Forced T2 time / rival time | Forced T2 wins |
| --- | ---: | ---: | ---: | ---: |
| Chibi | 4.12 | 4/20 | 3.60 | 5/20 |
| Guile | 21.04 | 1/20 | 18.40 | 1/20 |
| Chez | 139.24 | 0/20 | 121.80 | 0/20 |

Auto beat Chibi on sum, ctak, parsing and read1, and Guile on ctak.
Forced T2 beat T1 on 15 programs, with a T1/T2 geometric mean of 1.131
(95% bootstrap interval 1.124–1.136). T1/auto was 0.989 (0.984–0.994).
Short runs can end while the optimizer is still starting. The aggregate
does not establish which tier ran individual procedures.

## 🌲 Nested numeric calls at 5b12d1f97

All 210 measurements use the same Intel Core Ultra 7
255H under Linux, default power policy, ten processes per cell. This
exploratory session overlapped the earlier full run and regression checks.
These are median milliseconds. Reproduce after `make egscm` with

```sh
python3 bench/scheme/run.py --cases fib fibfp tak --samples 10 --out recursion.jsonl
python3 bench/scheme/report.py --by-case recursion.jsonl
echo 28 | target/release/egscm bench/scheme/branching.scm
echo 36 | EGCL_TRACE_ENTRY_COST=1 target/release/egscm bench/scheme/branching.scm
```

| Program | T1 | T2 | Auto | Chibi | Chez | Guile |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| fib | 0.4371 | 0.2951 | 0.4560 | 0.7659 | 0.05079 | 0.1791 |
| fibfp | 9.484 | 9.449 | 9.682 | 2.818 | 0.2043 | 1.856 |
| tak | 0.4490 | 0.3642 | 0.4717 | 0.9542 | 0.03502 | 0.1526 |

Compared with af6f2204c the automatic medians went from 14.487 to
0.456 ms for fib, 17.9995 to 0.472 ms for tak and 15.548 to 9.682 ms
for fibfp. These factors of 31.8, 38.2 and 1.61 apply only to these
three programs. The full 20-program table above remains unchanged.

Each Fibonacci input of 20 returned 6765. The four Takeuchi calls on
14, 8 and 4 returned 5. The Chibi/auto median ratios for integer
Fibonacci and Takeuchi were 1.68 and 2.02. Forced T2 improved over T1
by factors of 1.48 and 1.23. Automatic mode trailed T1 on both, and
floating-point Fibonacci lost against all four references. No other
program has been substituted into this session.

The profile of input 28 before this change included
`packets::combine`, `capture` and `extend_values`. The compiler now
saves pending return points and operands in a growing vector. See
[the implementation notes](../../docs/user/scheme.md#inspect-recursive-arithmetic).
In separate probes the same answer 317811 took 246831920 allocated
bytes before and 2912 after. These counters cover the call and
instrumentation inside a single form. For input 36 the observed tier
went from 1 to 2, the answer was 14930352 and restoring the optimizer
took 274 ms of the 793 ms measurement. Input 28 finished in T1.

## 🌲 Floating-point sum beats all four references locally

The guarded results at 3dc98a0a5 and the
register loop results at 9d247e857 use the baseline
Linux x86-64 laptop, governor, reference versions and inputs. Each cell
has ten fresh processes. Builds and tests ran concurrently throughout
these exploratory sessions. Rebuild the named revision with `make egscm`
and use the corresponding command from the repository root.

```sh
python3 bench/scheme/run.py --cases sum sumfp fib fibfp tak --samples 10 --out guarded.jsonl
python3 bench/scheme/run.py --samples 10 --cases sumfp --seed 943 --out unboxed-sum.jsonl
python3 bench/scheme/run.py --samples 3 --scale 2 --cases sumfp --engines auto t1 t2 --out double.jsonl
python3 bench/scheme/run.py --samples 10 --out unboxed-full.jsonl
python3 bench/scheme/report.py --by-case unboxed-full.jsonl
```

The first change checks the operands and uses shared Core arithmetic
for two doubles. At 3dc98a0a5 automatic sumfp went from 20.719 ms at
af6f2204c to 2.872 ms. Automatic fibfp went from 9.682 ms at 5b12d1f97
to 1.395 ms. Integer fib, tak and sum took 0.456, 0.472 and 0.456 ms.

The second change keeps eligible loops in registers for up to 256
iterations between runtime checks. This cuts the number of temporary
heap objects. In separate automatic probes of one million steps,
allocated bytes fell from 128,002,672 to 32,002,496 with the first
change and 127,488 with the second. To examine the probe, run
`echo 1000000.0 | target/release/egscm bench/scheme/floating.scm`.
A billion steps promoted from T1 to T2 and matched the descending
scalar reference, including rounding. The rounding test,
tests/languages/scheme-floating.py, went with the trampolined build.

| Five sums to 10,000 | T1 | T2 | Auto | Chibi | Chez | Guile |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| sumfp median ms | 0.07705 | 0.07784 | 0.07922 | 7.919 | 0.3342 | 4.552 |

Every process verified 50,005,000.0. The Chez/auto ratio was 4.22
(95% bootstrap interval 4.17–4.25).
[Twice the work](unboxed-double-work.jsonl) took 0.159 ms in auto.
Both Evergreen tiers use the same operation here. Forced T2 was slightly
slower than T1, with a T1/T2 interval of 0.982–1.007.

### All 20 programs at 9d247e857

Raw samples and full report
include every case, the median absolute deviations and bootstrap
intervals. This run predates the list changes below.

All 1,400 trials returned the expected answers. Times below divide
Evergreen's time by the rival's for each case, then take the geometric
mean. A smaller number is better. The linked report gives the inverse
ratio used for the victory criterion.

| Rival | Auto time / rival | Auto wins | T2 time / rival | T2 wins |
| --- | ---: | ---: | ---: | ---: |
| Chibi | 1.94 | 9/20 | 1.64 | 9/20 |
| Guile | 9.77 | 3/20 | 8.27 | 3/20 |
| Chez | 65.86 | 1/20 | 55.74 | 1/20 |

Forced T2 won 11 of 20 against T1. T1/T2 was 1.156 (1.151–1.163).
Auto took 2.2% longer than T1 and 18.2% longer than forced T2.
The automatic mode won against all four only on sumfp. None of the
four overall victory intervals clears 1.0. This run also lacks a
second day and a dedicated runner.

## 🌲 List traversal at e868e1333

[Reversal samples](reversals.jsonl) compare cd9aa9024 (saved as
`/tmp/eg-pair-base`) with e868e1333 on the same laptop. For each
binary and mode, ten fresh processes reversed a list of 100,000
items. The input was built before the clock started. Every process
compared the entire output against `reverse` after stopping the clock.
The timer includes allocation and any GC pauses. Builds ran concurrently.

| Median ms | T1 | T2 | Auto |
| --- | ---: | ---: | ---: |
| cd9aa9024 | 128.681 | 124.927 | 131.007 |
| e868e1333 | 1.695 | 1.307 | 1.802 |

The optimized loop builds the result directly. It checks for a pair
before each selector and preserves the Scheme exception path. Automatic
mode allocated 1,602,464 bytes instead of 76,802,928 and finished in
T1. Forced T2 was 1.30 times as fast as forced T1. The allocation
counts include instrumentation. Use the new tree with both binaries
available and run

```sh
python3 bench/scheme/reverse.py /tmp/eg-pair-base target/release/egscm --out reversal.jsonl
python3 bench/scheme/run.py --samples 10 --cases diviter divrec --seed 734 --out lists.jsonl
python3 bench/scheme/report.py --by-case lists.jsonl
```

All 140 focused trials ran the fixed v1 list
programs in fresh processes. Each takes every other element of a list.
Median times in milliseconds follow.

| Program | T1 | T2 | Auto | Chibi | Chez | Guile |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| diviter | 0.535 | 0.416 | 0.551 | 2.620 | 0.107 | 0.686 |
| divrec | 2.948 | 2.752 | 2.929 | 2.196 | 0.128 | 0.836 |

The earlier automatic times were 33.704 and 30.497 ms. On diviter,
Chibi/auto was 4.75 (4.59–4.88) and Guile/auto was 1.24 (1.16–1.40).
Chez remained faster. On divrec Evergreen still lost to every
reference implementation. It saves pending work for the recursive calls. These focused
trials do not change the 20-program aggregate.

## When does automatic T2 start helping?

[Diagnostic traces](tiers.jsonl) at c091834bb use one fresh process
per program and tier. Each process runs the original calibrated driver
four times, verifying every pass. This isolates repeated execution in
one process. Keep these observations separate from independent samples
and scores. From the root of a built checkout run

```sh
python3 -B bench/scheme/trace.py --tiers auto t1 t2 --out tiers.jsonl
```

Each sample records the number of input batches, timer ticks, timer
frequency, allocated bytes, collection count and pause microseconds.
Divide ticks by frequency and by units for seconds per input batch.
The memory interval includes the driver's validation and snapshot
overhead. Events include calibration. Event clocks restart per pass.
Loop locations refer to the generated script or its macro source.
`loops` covers only the procedures recorded by the loop compiler.
Other procedures can also promote. See [runtime events](../../docs/user/runtime-tools.md).
The linked code compiler reports selected compile costs on stderr.
Worker restoration overlaps execution. Its wall time is separate
from time spent waiting synchronously.

| Automatic ms per input | Pass 1 | Pass 2 | Pass 3 | Pass 4 |
| --- | ---: | ---: | ---: | ---: |
| sum | 0.455 | 0.263 | 0.121 | 0.121 |
| sumfp | 0.079 | 0.078 | 0.078 | 0.078 |
| diviter | 0.556 | 0.413 | 0.150 | 0.149 |
| divrec | 3.206 | 2.813 | 1.823 | 1.754 |
| parsing | 250.613 | 228.515 | 210.365 | 162.824 |

On the same Intel laptop, 19 automatic processes reported a worker
restore, with a median of 283 ms. No automatic process reported a
promotion during the first pass. There were 87 promotions and seven
switches inside running loops over the next three passes. No recorded
events were dropped. Both sum and diviter switched during pass two.
The parsing loop stayed in T1 while other code promoted. Parsing
still allocated about 106 MB per input. These observations explain
why a fast forced T2 time can be hard to reproduce on a short run.
They do not establish how much time any single promotion saved.

## 🌲 Checked vector loops at f8d13022b

Before uses 0281f8d8c. The new samples
and full report cover all 20 programs. The new compiler
keeps captures, intermediate values, early exits and checked vector
operations inside native loops. It preserves cell identity and the order of
side effects. The adversarial tests, tests/languages/scheme-vector-loops.py,
went with the trampolined build. See the [nonzero FFT check](check-fft.py).

| Median ms | Old auto | New auto | New forced T2 | Chez |
| --- | ---: | ---: | ---: | ---: |
| array1 | 48.788 | 0.813 | 0.545 | 0.129 |
| pnpoly | 10.454 | 0.510 | 0.459 | 0.043 |
| fft | 18.798 | 4.770 | 4.377 | 0.141 |

All 1,400 processes in the full run verified their results. Geometric
means below divide the Evergreen median by the rival median in each case.
The full report gives the inverse ratios and bootstrap intervals.

| Rival | Auto time / rival | Auto wins | T2 time / rival | T2 wins |
| --- | ---: | ---: | ---: | ---: |
| Chibi | 0.861 | 14/20 | 0.696 | 14/20 |
| Guile | 4.18 | 4/20 | 3.38 | 5/20 |
| Chez | 29.24 | 1/20 | 23.63 | 1/20 |

Chibi/auto reached 1.161 (95% interval 1.157–1.170). Auto also took
2.4% longer than T1 and 23.7% longer than forced T2. Only sumfp beat
all four rivals. This is an exploratory session on the baseline Intel
Core Ultra 7 255H, Fedora 44 x86-64, powersave, 16 logical CPUs, no
affinity or additional memory limit. Builds, tests and script measurements
overlapped. The two dedicated sessions on different days remain open.

Rebuild with `make egscm` at each indicated revision using the reference
versions listed above. Run from the root with fresh output paths.

```sh
# 0281f8d8c
python3 -B bench/scheme/run.py --cases array1 fft pnpoly --samples 10 --out before.jsonl
# f8d13022b
python3 -B bench/scheme/run.py --samples 10 --seed 805 --out full.jsonl
python3 -B bench/scheme/report.py --by-case full.jsonl
```

## Measuring native applications

The [deployment harness](deploy.py) uses Linux x86-64 automatic mode.
With the [package test prerequisites](../../tests/languages/README.md),
run from the repository root after building egscm and Chibi.

```sh
python3 tests/languages/scheme-packages.py --benchmark deployment.jsonl
```

This installs all dependencies before measurement. To reuse installed
packages or double the inputs, run the driver directly.

```sh
python3 bench/scheme/deploy.py --snow "$PREFIX" --akku "$PROJECT" --scale 2 --out double.jsonl
```

Each trial shuffles the three programs, builds each application in a
temporary directory, then randomly orders its two independent launches
as source and as an executable. Clocks include process creation, GNU
time, initialization, compilation where applicable, I/O and termination.
The file cache may be warm. Each launch requires the entire expected
output, no diagnostics and a successful exit. The first failure is
recorded and stops measurement. Separate package tests exercise a saved
executable after removal of all installed sources.

* [egcase](../../examples/scheme/egcase.scm) loads three external libraries
  to convert two names to snake case.
* [ledger](ledger.scm) reads 750 transactions, adds exact amounts including
  fractions and prints both account balances.
* [histogram](histogram.scm) opens a binary file, counts its 4,105 bytes
  and writes all 256 counts. Python independently computes the answer.

These are additional deployment results. Keep them separate from the
warmed 20-program comparison. Each scale increment adds another copy
of all the input records. The double-size smoke run passed all three
builds and six launches.

[Clean install results](deployment.jsonl) at 5b12d1f97 on the same
Intel laptop. Medians from ten processes per cell. Each time in
milliseconds is followed by peak RSS in KiB. The egscm executable
itself was 62,024,480 bytes. Tests and other benchmarks were running.

| Program | Script ms / KiB | Build ms / KiB | Saved ms / KiB | Saved bytes |
| --- | ---: | ---: | ---: | ---: |
| egcase | 841.34 / 230150 | 1356.69 / 283690 | 360.97 / 157634 | 62997504 |
| ledger | 359.26 / 159062 | 758.96 / 190892 | 343.91 / 157878 | 62182608 |
| histogram | 351.89 / 156702 | 750.41 / 191716 | 334.46 / 155810 | 62201008 |

Precompiling the external libraries saved about 480 ms per egcase
invocation. Even the smaller saved workloads took over 330 ms and
used more than 150 MiB of resident memory. This makes program startup
a separate performance priority.

## Local helper calls

[helpers.scm](helpers.scm) walks 100,000 pairs, calling a local procedure
to compute the inclusive width of each interval. The input list is built
before timing. Each process checks the sum 5,000,150,000. In
[60 interleaved runs](helpers.jsonl) with seed 714, the old executable
was 16bdbf1e4 and /tmp/eg-direct was 0f7921c26. Median milliseconds
for ten samples per cell were as follows.

| Mode | Before | Direct calls |
| --- | ---: | ---: |
| T1 | 47.505 | 2.151 |
| T2 | 48.341 | 1.224 |
| Auto | 48.055 | 2.542 |

Measured allocation fell from 28,802,784 to 2,480 bytes in every mode.
The compiler can call the immutable local width procedure directly
because its body cannot capture the caller's continuation.

The seven-engine follow-up at 0f7921c26 checks
three existing programs, ten samples each. Auto medians were 1.2763 ms
for nqueens, 19.850 ms for cpstak and 0.80427 ms for array1. Compared with the
earlier survey, nqueens improved and the other two moved little. These are separate surveys on a shared Fedora 44 x86-64 laptop
(Core Ultra 7 255H, powersave, concurrent build/test activity). Only the
width probe interleaves old and new binaries. Neither run qualifies
for the dedicated performance gate.

```sh
python3 bench/scheme/reverse.py --probe helpers /tmp/eg-16bdbf1e4 /tmp/eg-direct --out widths.jsonl
EGSCM=/tmp/eg-direct python3 bench/scheme/run.py --cases nqueens cpstak array1 --samples 10 --seed 827 --out focus.jsonl
```

## Shared T2 stack clearing

Run `python3 -B bench/scheme/roots.py OLD-EGCL NEW-EGCL` with two
native x86-64 bundles built on either side of the sparse root map
change. This uses the same Scheme frontend for both compilers. It
checks answers and records machine-code bytes. The Common Lisp probe
waits for resident T2 promotion, checks both branches and forces a full
collection. The Scheme probe selects T2 and reads the emitted text size
before installation. A temporary build holds the instrumentation.

| Procedure | Before | With sparse maps for real comparison and rational division |
| --- | ---: | ---: |
| EGCL literal thirds | 206 | 177 |
| EGCL ordinary less-than | 213 | 213 |
| Scheme small? | 1009 | 914 |
| Scheme half | 468 | 431 |
| Scheme boolean loop | 1512 | 1372 |

T2 previously cleared the frame on entry to these arithmetic bodies
even though the helper cannot collect until a later poll. Identifying
the live slots there lets T2 skip the clearing. The ordinary Common Lisp
comparison is a control. These measurements show smaller code for
eligible bodies, without establishing a change in elapsed time.

[Stack frames and list predicates](frames/README.md) compares the next
changes on queens and reversal, including the forced T2 slowdown.

A separate experiment on negation in cpstak, not kept in this
repository, measures
the cost of saving a continuation to negate one comparison.

## 🌲 Native calls at 5b7d95031

Everything above measured a build that returned each Scheme call to a
dispatch loop and kept the rest of the computation in heap closures.
egscm now makes native calls and copies a continuation's frames
instead, and that earlier build is gone. Closed loops, `save-next`,
`dispatch` and the loop and depth diagnostics went with it, so the
commands above that inspect them only work at the revisions they name.

The v1 protocol with ten samples, seed 701, Guile 3.0.9 and Racket CS
9.2 (`#lang r5rs`). "Before" is d28524c37, the last trampolined
release build, from a separate session on the same machine.

| Median ms | Before | Native calls | Guile | Racket CS |
| --- | ---: | ---: | ---: | ---: |
| sum | 0.0509 | 0.0320 | 0.0338 | 0.0287 |
| sumfp | 0.0307 | 0.0243 | 4.2822 | 0.1457 |
| fib | 0.1377 | 0.0243 | 0.0820 | 0.0269 |
| fibfp | 0.3423 | 0.1141 | 1.7817 | 0.0835 |
| tak | 0.1558 | 0.0195 | 0.0696 | 0.0139 |
| ctak | 0.9525 | 0.3362 | 9.4291 | 0.0366 |
| cpstak | 4.2172 | 0.2754 | 1.0507 | 0.0518 |
| deriv | 3.2127 | 0.1622 | 0.9143 | 0.0327 |
| diviter | 0.0881 | 0.0730 | 0.7157 | 0.0606 |
| divrec | 0.7435 | 0.1204 | 0.9532 | 0.0801 |
| array1 | 0.1509 | 0.1247 | 0.5905 | 0.0610 |
| nqueens | 0.3221 | 0.0323 | 0.1260 | 0.0098 |
| primes | 10.6322 | 0.2243 | 1.4951 | 0.1142 |
| pnpoly | 0.1502 | 0.0345 | 0.2284 | 0.0206 |
| fft | 1.3482 | 0.0931 | 0.8183 | 0.0657 |
| mbrot | 0.5422 | 0.0833 | 0.7514 | 0.0493 |
| string | 1.8671 | 1.6185 | 2.2751 | 1.2879 |
| parsing | 74.2800 | 5.4227 | 4.3958 | 1.1913 |
| read1 | 23.9635 | 24.9340 | 5.3235 | 3.7441 |
| scheme | 2.6158 | 0.2162 | 0.2532 | 0.0343 |

By geometric mean over the 20 programs the native-call build takes
0.20 of the time the trampolined one did, 0.21 of Guile's and 2.06
times Racket's. It is faster than Guile on 18 programs and than Racket
on fib and sumfp. read1 did not change and parsing is still behind
Guile, so the reader and ports are next.

The load average was about 6 during this session, from other work on
the machine, and 1.5 to 2.5 during the earlier one. This is one
session. Repeat it on an idle machine before quoting a ratio.
