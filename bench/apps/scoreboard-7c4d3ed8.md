# Application scoreboard for `7c4d3ed8`

20 December 2026 · [Speed data](scoreboard-7c4d3ed8.tsv) · [228 trials](scoreboard-7c4d3ed8-trials.csv) · [Counters and sampled estimates](scoreboard-7c4d3ed8.csv) · [Method](scoreboard.md)

![Warmed programs, startup and library compilation](scoreboard-7c4d3ed8.svg)

The [scalar loop changes](README.md#all-19-programs-with-scalar-t2-loops--20-december-2026--7c4d3ed8)
cut instructions by 98.8% on the recurrence and 98.1% on the filter
against the [previous build](scoreboard-d376c8da.md). Both took about
39% of SBCL’s time. Package search went the other way, retiring 2.14%
more instructions and taking 13.08 times as long as SBCL.

CL-JSON still took 2.26 s against 1.27 s. Its instruction count fell
0.33% and branch misses rose 1.11%. Neither establishes a speedup.
Of the 12.05 billion extra instructions, sampling puts 6.58 billion in
native code, 2.27 billion in generated tests and branches, and 1.86
billion in generated stack moves. Estimated calls from generated code
into native code were 62.5 million against 6.4 million. Calls within
native code were 64.4 million against 16.9 million. These estimates
use sampled edges and can vary substantially between runs.

The executable was built at `7c4d3ed8`. The later merge of
[PR #1586](https://github.com/atgreen/evergreen/pull/1586) also includes
platform build fixes from PR #1584.

## Work per request

Counts are millions of retired user instructions and near calls on the
application thread. Changes compare EGCL with the previous milestone.
Blank changes indicate a new workload. The time ratio divides EGCL by
SBCL. A value below one favors EGCL.

| Program | EGCL instructions | SBCL instructions | Change | EGCL calls | SBCL calls | Time ratio |
|---|---:|---:|---:|---:|---:|---:|
| idle | 876.3 | 7.4 | -0.01% | 8.15 | 0.13 | 37.19× |
| fib | 232.0 | 311.3 | +0.00% | 7.11 | 24.74 | 0.48× |
| tak | 486.6 | 494.4 | +0.00% | 9.60 | 31.87 | 0.87× |
| sort | 4,445.8 | 2,584.5 | -0.00% | 20.78 | 42.86 | 1.17× |
| hash | 1,543.3 | 854.4 | -0.00% | 16.95 | 12.06 | 1.25× |
| babel | 2,190.5 | 712.3 | -0.00% | 0.19 | 0.28 | 2.46× |
| compile-alexandria | 4,623.1 | 2,539.1 | +0.05% | 49.34 | 41.00 | 1.25× |
| compile-ironclad | 151,349.0 | 314,777.6 | -0.18% | 2,374.27 | 4,928.98 | 0.26× |
| ppcre | 6,422.0 | 2,162.4 | -2.52% | 66.78 | 29.64 | 3.16× |
| json | 20,889.3 | 8,839.0 | -0.33% | 255.43 | 146.50 | 1.79× |
| brightness | 166.3 | 6,179.0 | +0.14% | 0.07 | 268.52 | 0.04× |
| mix | 284.2 | 881.8 | -1.43% | 0.58 | 0.18 | 0.44× |
| floats | 13.7 | 33.6 | -98.76% | 0.07 | 2.07 | 0.39× |
| compile-ppcre | 7,264.3 | 6,461.8 | +0.05% | 77.53 | 106.66 | 0.79× |
| log | 2,535.3 | 617.5 | +0.05% | 18.28 | 7.74 | 3.56× |
| compression | 5,104.7 | 805.6 | +0.01% | 52.86 | 5.31 | 4.51× |
| filter | 9.9 | 79.6 | -98.06% | 0.06 | 2.08 | 0.39× |
| restarts | 28.5 | 9.1 | +0.20% | 0.42 | 0.16 | 1.82× |
| package-search | 1,595.7 | 110.3 | +2.14% | 21.43 | 0.93 | 13.08× |

## Where EGCL spends extra instructions

Estimates in millions, EGCL minus SBCL. Negative entries favor EGCL.
Native includes helpers and their stack traffic. Stack refers only to
generated moves. The CSV contains the integer partitions and sample counts.
Small samples give uncertain estimates.

| Program | Native | Stack | Tests | Frames | Other | Unknown |
|---|---:|---:|---:|---:|---:|---:|
| idle | 732.0 | 32.9 | 41.1 | 16.5 | 45.3 | 1.1 |
| fib | -84.4 | -8.7 | 71.9 | -97.7 | 39.6 | 0.0 |
| tak | -46.2 | 150.1 | 90.9 | -143.7 | -59.0 | 0.0 |
| sort | 41.4 | 719.2 | 1,049.8 | -368.1 | 419.0 | 0.0 |
| hash | 501.6 | 209.5 | 128.5 | -4.0 | -144.5 | -2.0 |
| babel | 7.3 | 225.3 | 326.7 | -0.0 | 918.8 | 0.0 |
| compile-alexandria | 887.7 | 833.1 | 474.6 | -129.4 | 28.3 | -10.3 |
| compile-ironclad | 50,230.5 | -5,349.8 | -54,010.4 | -45,265.2 | -109,248.8 | 215.1 |
| ppcre | 1,867.4 | 902.8 | 726.5 | 182.0 | 587.1 | -6.2 |
| json | 6,584.2 | 1,864.7 | 2,269.2 | 281.2 | 1,058.0 | -7.1 |
| brightness | -1,287.3 | -1,150.2 | -994.1 | -1,680.7 | -900.6 | 0.0 |
| mix | 14.5 | 6.5 | -561.8 | 1.2 | -58.1 | 0.0 |
| floats | -4.1 | -1.8 | 3.4 | -3.5 | -14.0 | 0.0 |
| compile-ppcre | 573.6 | 1,005.9 | 211.4 | -568.8 | -409.4 | -10.1 |
| log | 659.2 | 393.0 | 435.3 | 83.3 | 348.9 | -1.8 |
| compression | 230.8 | 967.8 | 1,130.0 | 466.4 | 1,505.5 | -1.5 |
| filter | -11.6 | -3.0 | -17.8 | -19.1 | -18.3 | 0.0 |
| restarts | 14.1 | 3.5 | 1.8 | 1.0 | -0.9 | 0.0 |
| package-search | 770.3 | 172.3 | 225.5 | 134.5 | 183.6 | -0.8 |

## Runs and tier activity

These are medians of three alternating pairs per engine for each of
timing and counting. Warm pairs reuse a REPL after both engines warm up.
Each cold build has a fresh process and cache. All runs used Linux x86-64
on a shared Core Ultra 7 255H with no SMT sibling on the measured core.
The trial CSV records affinity and requested warmups. Both engines used
the same core within a pair. Core assignments differ across milestones.
The timing range for each engine is in the counters CSV.

There were zero recorded exits on the recording thread during setup,
warmup and measured requests, including cold compilation where applicable.
Startup has no in-Lisp probe. No timed warm interval changed T2 maps.
The CSV counts installed T2 bodies. Some code remained in T1. The eight
Babel converters were verified. Cold Ironclad lost 5,979 event
records. The independent exit total survived. Other missing event counts
are unknown.

Late promotions required extra pairs for Babel, log processing,
compression, row validation and package search. The first log diagnostic
changed tiers after 128 warmups. Both engines ran again with 192 warmups
on CPU 1. The filter, row validation and package search also used CPU 1.
All other programs used CPU 2.

During cold Ironclad profiling, perf reported five lost chunks among
93,031 processed events for SBCL and 49 out-of-order events for EGCL.
Treat the location estimates for that build with caution. Timing and
hardware totals came from separate runs.

EGCL revision `7c4d3ed8fa4c0846aedd3ea0336400de38d90ffb`

Executable SHA-256 `6a6c2131ad3ec8cc516481cfb40110e39087a80b71d29526a117db368da43c02`

SBCL 2.6.11-2.fc44 · perf version 7.3.9-200.fc44.x86_64
