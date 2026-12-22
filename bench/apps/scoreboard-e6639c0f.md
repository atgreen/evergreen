# Application scoreboard for the T2 allocator

22 December 2026 · [PR #1628](https://github.com/atgreen/evergreen/pull/1628) · [Method](scoreboard.md)

![EGCL and SBCL elapsed times for 15 warmed programs, startup and three cold builds](scoreboard-e6639c0f.svg)

[Speed data](scoreboard-e6639c0f.tsv) · [228 trials](scoreboard-e6639c0f-trials.csv) · [Counters and sampled estimates](scoreboard-e6639c0f.csv) · [Allocator pairs](scoreboard-e6639c0f-pairs.csv)

**Audio mix ran faster on both cores in the direct comparison.**
Its median paired time fell 0.95% on CPU 2 and 2.59% on CPU 4.
On CPU 2, 13 of 15 warmed workloads had timing intervals that included
zero. The apparent CL-JSON slowdown did not repeat.

EGCL beat SBCL on **6 of 15 warmed programs**, the same count as
[the last scoreboard](scoreboard-3e091f1d.md). CL-JSON took 2.23 s
against 1.25 s and retired 20.41 billion instructions against 8.84 billion.
The sample attributes about 6.80 billion of the 11.57 billion extra
instructions to runtime helpers and libraries.

## What changed with the allocator

The two EGCL builds use the same default `make` configuration.
The parent is [#1627](https://github.com/atgreen/evergreen/commit/2b4f17ecd57f1a40311f2688316bc3f509b6b1ae).
The candidate is [e6639c0f](https://github.com/atgreen/evergreen/pull/1628/commits/e6639c0f5a2be4623f497652338342fc05e4a9be).
The two time columns give medians in milliseconds. The paired change
uses the median of the 12 allocator-to-parent time ratios. Negative
changes mean less time or work. Ratios of the two medians can differ
from the paired result.

| Warm program | Parent ms | Allocator ms | Paired change | 95% interval | Instructions | Branches |
|---|---:|---:|---:|---:|---:|---:|
| fib | 17.56 | 17.71 | +3.85% | -3.34% to +6.50% | +0.06% | +0.05% |
| tak | 32.00 | 31.90 | -1.05% | -4.17% to +1.49% | 0.00% | 0.00% |
| sort | 351.86 | 361.94 | +0.20% | -2.02% to +3.97% | 0.00% | 0.00% |
| hash | 128.01 | 123.47 | -0.52% | -1.86% to +2.21% | +0.03% | +0.03% |
| babel | 136.11 | 133.29 | -3.62% | -10.92% to +1.97% | -0.88% | -2.93% |
| ppcre | 617.32 | 586.95 | -4.38% | -14.56% to +6.85% | +0.04% | +0.06% |
| json | 2,232.58 | 2,275.70 | +2.24% | +1.08% to +3.07% | -1.38% | -2.39% |
| brightness | 13.84 | 13.90 | +0.37% | -3.35% to +3.73% | -0.05% | -0.07% |
| mix | 29.83 | 29.53 | -0.95% | -1.38% to -0.08% | +0.01% | +0.01% |
| floats | 5.85 | 5.82 | +2.01% | -10.59% to +9.70% | +0.49% | +0.60% |
| log | 208.22 | 209.20 | -0.83% | -5.64% to +2.14% | 0.00% | -0.95% |
| compression | 302.57 | 303.40 | +0.14% | -6.50% to +7.27% | -0.30% | -0.33% |
| filter | 3.98 | 3.81 | -4.74% | -12.66% to +9.96% | +2.42% | +2.20% |
| restarts | 5.16 | 5.11 | +0.26% | -3.91% to +6.98% | +0.11% | +0.09% |
| package-search | 128.42 | 126.94 | +1.07% | -3.33% to +2.98% | -1.33% | -1.78% |

### Fresh processes on CPU 4

The repeat covers the two workloads whose CPU 2 intervals excluded
zero, plus package search and restarts. The builds started in reverse
order. All four comparisons used fresh processes.

| Warm program | Parent ms | Allocator ms | Paired change | 95% interval | Instructions | Branches |
|---|---:|---:|---:|---:|---:|---:|
| json | 2,169.78 | 2,182.58 | -0.29% | -1.03% to +1.15% | -2.01% | -3.02% |
| mix | 30.24 | 29.38 | -2.59% | -3.04% to -1.57% | +0.04% | +0.06% |
| package-search | 139.72 | 135.86 | +0.99% | -2.46% to +3.12% | -0.46% | -0.74% |
| restarts | 5.44 | 5.50 | +1.60% | -11.74% to +15.01% | +0.31% | +0.16% |

CL-JSON retired fewer instructions and branches on both cores. Its
paired time rose 2.24% on CPU 2 and fell 0.29% on CPU 4. The timing
evidence does not establish a regression. Audio mix ran faster on
both cores with little change in the hardware counts. The measurements
do not identify the cause.

### Why SORT looks different

The [separate SORT experiment](../sort/README.md) uses `make release`
to compile all linked functions with T2. Its 1.55% median time reduction
covers sorting a prebuilt vector. The application test uses automatic
promotion and includes input generation and the final order and endpoint checks.

## EGCL and SBCL

Each time is the median of three runs. The ratio divides EGCL time by
SBCL time. A ratio below one favors EGCL. Instructions and calls are
millions per request. The instruction change here compares EGCL with
the [previous report](scoreboard-3e091f1d.md) and spans multiple PRs.
The [counter CSV](scoreboard-e6639c0f.csv) reports absolute changes
against that same baseline.

| Program | EGCL ms | SBCL ms | Ratio | EGCL instructions | SBCL instructions | Instruction change | EGCL calls | SBCL calls |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| idle | 208.44 | 4.98 | 41.85× | 889.6 | 7.4 | +1.18% | 8.35 | 0.13 |
| fib | 16.43 | 33.75 | 0.49× | 211.0 | 311.5 | -9.06% | 7.11 | 24.74 |
| tak | 30.72 | 45.05 | 0.68× | 439.1 | 494.6 | -9.75% | 9.60 | 31.87 |
| sort | 366.46 | 322.75 | 1.14× | 4,348.6 | 2,584.5 | -0.39% | 20.78 | 42.86 |
| hash | 144.70 | 95.93 | 1.51× | 1,532.3 | 857.5 | -0.66% | 16.95 | 12.12 |
| babel | 120.16 | 52.02 | 2.31× | 2,074.8 | 712.3 | -3.70% | 0.19 | 0.28 |
| compile-alexandria | 645.02 | 573.55 | 1.12× | 4,586.0 | 2,498.2 | -0.86% | 49.06 | 40.42 |
| compile-ironclad | 15,389.17 | 55,436.16 | 0.28× | 151,262.4 | 316,026.3 | -0.10% | 2,378.62 | 4,945.23 |
| ppcre | 602.55 | 169.51 | 3.55× | 6,489.0 | 2,162.1 | -0.17% | 69.01 | 29.64 |
| json | 2,225.89 | 1,245.96 | 1.79× | 20,409.6 | 8,841.5 | -3.31% | 253.94 | 146.57 |
| brightness | 11.44 | 328.24 | 0.03× | 168.2 | 6,179.0 | +1.28% | 0.07 | 268.52 |
| mix | 29.55 | 69.45 | 0.43× | 284.4 | 881.8 | +0.04% | 0.58 | 0.18 |
| floats | 4.50 | 12.81 | 0.35× | 13.6 | 33.7 | -0.77% | 0.07 | 2.07 |
| compile-ppcre | 1,266.35 | 1,463.83 | 0.87× | 7,302.9 | 6,408.6 | +0.46% | 77.86 | 105.65 |
| log | 202.47 | 58.03 | 3.49× | 2,445.8 | 618.2 | -0.69% | 18.41 | 7.76 |
| compression | 348.77 | 81.54 | 4.28× | 4,942.8 | 805.7 | -3.21% | 54.02 | 5.31 |
| filter | 3.13 | 10.51 | 0.30× | 10.0 | 79.6 | -0.26% | 0.06 | 2.07 |
| restarts | 4.12 | 2.49 | 1.65× | 28.1 | 9.1 | -0.45% | 0.42 | 0.16 |
| package-search | 130.34 | 10.75 | 12.12× | 1,569.0 | 110.3 | +0.17% | 21.13 | 0.93 |

## Where the instruction counts differ

These are sampled estimates in millions of instructions, EGCL minus
SBCL. Native code includes runtime helpers and their stack traffic.
Stack counts only generated moves. Small samples give uncertain
estimates, especially for short programs. The counter CSV includes
sample sizes for both engines.

| Program | Native | Stack | Tests | Frames | Other | Unknown |
|---|---:|---:|---:|---:|---:|---:|
| idle | 759.2 | 36.4 | 46.8 | 10.4 | 31.2 | -1.8 |
| fib | -78.1 | -6.1 | 57.3 | -109.2 | 35.6 | 0.0 |
| tak | -40.2 | 89.6 | 94.0 | -175.4 | -23.5 | 0.0 |
| sort | 35.4 | 718.3 | 971.6 | -327.6 | 366.5 | 0.0 |
| hash | 502.0 | 174.2 | 79.7 | 33.8 | -112.8 | -2.1 |
| babel | 14.9 | 136.3 | 279.0 | -0.9 | 933.2 | 0.0 |
| compile-alexandria | 781.0 | 738.5 | 382.3 | -92.4 | 283.8 | -5.3 |
| compile-ironclad | 49,841.1 | -7,692.2 | -58,471.0 | -39,351.3 | -109,250.2 | 159.5 |
| ppcre | 1,925.2 | 851.5 | 776.4 | 166.6 | 607.2 | 0.0 |
| json | 6,797.2 | 1,745.7 | 1,607.8 | 254.4 | 1,116.9 | 46.0 |
| brightness | -1,434.7 | -1,290.8 | -344.3 | -1,616.9 | -1,324.0 | 0.0 |
| mix | 16.6 | 3.2 | -546.2 | 1.0 | -72.1 | 0.0 |
| floats | -4.8 | -4.9 | 1.5 | -9.5 | -2.4 | 0.0 |
| compile-ppcre | 847.1 | 990.2 | 219.8 | -484.6 | -672.9 | -5.3 |
| log | 626.5 | 292.9 | 411.9 | 74.2 | 423.2 | -1.1 |
| compression | 225.0 | 778.6 | 964.2 | 598.1 | 1,575.0 | -3.9 |
| filter | -10.9 | -2.0 | -19.6 | -15.4 | -21.7 | 0.0 |
| restarts | 15.2 | 1.0 | 0.6 | 0.7 | 1.6 | 0.0 |
| package-search | 779.7 | 148.0 | 206.8 | 114.7 | 210.5 | -1.0 |

## Measurement details

The [scoreboard](scoreboard.py) ran on a shared Linux x86-64 Core
Ultra 7 255H. Each pair ran on the same core, CPU 3 unless specified
in the trials. Each engine ran three timing trials and three separate
hardware counter trials in alternating order. A separate profile
sampled instructions and calls. Warm programs reused a REPL. Each
cold compilation started a fresh process with an empty cache.

The direct allocator comparison ran on CPU 2 alongside the scoreboard.
It used the same workloads, pinned dependencies, T2 checks
and timing boundaries. Each program used one warmed process per build.
The builds alternated going first over 12 timing pairs and three separate
counter pairs. Counter changes compare medians. The 95% intervals
resample the 12 time ratios with replacement 10,000 times using seed
5066. They describe variation within one process pair. They do not
cover differences across hosts or adjust for testing 15 programs.

The log scan and cold Ironclad build ran on CPU 1. After late
promotions, the run used 160 warmups for the log scan, 64 for restarts and
80 for package search in the scoreboard. The runner discarded pairs
when the T2 map changed and retried Babel, compression, the log scan
and restarts. The trials file lists requested warmups before retries.
Each retry added three warmups after the discarded requests.

The direct EGCL comparisons exclude an overlapping run of restarts
and package search that shared CPU 2. Both programs ran
again separately on CPUs 2 and 4. The paired CSV identifies each core
and records the initial warmups plus any three-request extensions.
Compression used 320 initial warmups for the paired comparison.
The paired log scan stabilized with the default 128 warmups.

No accepted warmed diagnostic recorded a deoptimization. The startup
test has no in-Lisp probe. The Ironclad diagnostic dropped 5,975
event records but retained its independent exit count. Perf reported
one out-of-order event while profiling that EGCL build. Timings and
hardware totals came from separate runs.

Both builds used SBCL 2.6.11-2.fc44 as the bootstrap host and
perf version 7.3.9-200.fc44.x86_64 for counters and sampling.

| Build | Executable SHA-256 |
|---|---|
| Parent | `63340530836950df02056894598370216e98d44c59bcbfe8e1377a9a50281599` |
| Allocator | `c3b6b22ddc941a7ff111b667da0c372f0e36465e7ed2bb59fe61508702e03f52` |
