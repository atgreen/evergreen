# Application scoreboard for `3e091f1d`

20 December 2026 · [Speed data](scoreboard-3e091f1d.tsv) · [228 trials](scoreboard-3e091f1d-trials.csv) · [Counters and sampled estimates](scoreboard-3e091f1d.csv) · [Method](scoreboard.md)

![Warmed programs, startup and library compilation](scoreboard-3e091f1d.svg)

This is the source in [PR #1598](https://github.com/atgreen/evergreen/pull/1598),
merged as [bc4762e4](https://github.com/atgreen/evergreen/commit/bc4762e4d3d3cb73e0ffef5aef2fa319ea626fec).
It includes the [checked multiplication](frame-error.md) and
[index increment](index-increments.md) changes. The later
[filter retry](response.md) is a separate experiment.

EGCL led on 6 of 15 warmed workloads. CL-JSON took **2.46 s against
1.46 s**. EGCL retired 21.11 billion instructions against 8.84 billion,
a gap of 12.27 billion. The largest sampled difference was 7.01 billion
in runtime helpers and libraries. Estimated native-to-native calls were
60.0 million against 16.8 million. Generated code entered native code
an estimated 61.3 million times against 5.4 million.

Compared with [805fd48b](scoreboard-805fd48b.md), CL-JSON retired
0.26% more instructions. The timing ratio fell from 1.77× to 1.69×
largely because SBCL took longer. In the new run EGCL ranged from
2.19 to 2.62 s and SBCL from 1.00 to 2.04 s. Babel used 36 million
fewer instructions and took 159 ms against 65 ms. The log scan and
sort retired 1.89% and 1.77% fewer instructions. The CL-PPCRE workload
retired 1.78% more. These changes span multiple commits and include
run-to-run variation.

## Work per request

Counts are millions of retired user instructions and near calls on the
application thread. Changes compare EGCL with the previous milestone.
The time ratio divides EGCL by
SBCL. A value below one favors EGCL.

| Program | EGCL instructions | SBCL instructions | Change | EGCL calls | SBCL calls | Time ratio |
|---|---:|---:|---:|---:|---:|---:|
| idle | 879.2 | 7.4 | +0.24% | 8.19 | 0.13 | 33.48× |
| fib | 232.0 | 311.3 | 0.00% | 7.11 | 24.74 | 0.52× |
| tak | 486.6 | 494.4 | -0.01% | 9.60 | 31.87 | 0.89× |
| sort | 4,365.5 | 2,584.5 | -1.77% | 20.78 | 42.86 | 1.16× |
| hash | 1,542.5 | 854.4 | 0.00% | 16.95 | 12.06 | 1.01× |
| babel | 2,154.5 | 712.4 | -1.65% | 0.19 | 0.29 | 2.45× |
| compile-alexandria | 4,625.6 | 2,536.9 | -0.15% | 49.39 | 40.97 | 1.08× |
| compile-ironclad | 151,420.1 | 314,460.3 | -0.04% | 2,375.90 | 4,928.75 | 0.29× |
| ppcre | 6,500.1 | 2,162.4 | +1.78% | 68.43 | 29.64 | 3.23× |
| json | 21,109.2 | 8,839.0 | +0.26% | 260.54 | 146.50 | 1.69× |
| brightness | 166.1 | 6,179.0 | +0.06% | 0.07 | 268.52 | 0.05× |
| mix | 284.2 | 881.8 | 0.00% | 0.58 | 0.18 | 0.43× |
| floats | 13.7 | 33.6 | +0.48% | 0.07 | 2.07 | 0.45× |
| compile-ppcre | 7,269.4 | 6,461.1 | -0.13% | 77.66 | 106.64 | 0.90× |
| log | 2,462.8 | 618.3 | -1.89% | 18.28 | 7.76 | 3.56× |
| compression | 5,106.7 | 805.6 | 0.00% | 52.86 | 5.31 | 4.49× |
| filter | 10.0 | 79.6 | -0.02% | 0.06 | 2.07 | 0.42× |
| restarts | 28.2 | 9.1 | +0.12% | 0.42 | 0.16 | 1.38× |
| package-search | 1,566.4 | 110.7 | -0.36% | 20.76 | 0.93 | 12.17× |

## Where EGCL spends extra instructions

Estimates in millions, EGCL minus SBCL. Negative entries favor EGCL.
Native includes helpers and their stack traffic. Stack refers only to
generated moves. The CSV contains the integer partitions and sample counts.
Small samples give uncertain estimates.

| Program | Native | Stack | Tests | Frames | Other | Unknown |
|---|---:|---:|---:|---:|---:|---:|
| idle | 746.6 | 49.6 | 42.5 | 0.0 | 35.5 | -2.5 |
| fib | -77.6 | -2.6 | 77.5 | -114.6 | 38.1 | 0.0 |
| tak | -47.5 | 161.0 | 93.7 | -135.4 | -79.7 | 0.0 |
| sort | 23.5 | 931.3 | 996.5 | -346.3 | 176.1 | 0.0 |
| hash | 536.7 | 186.5 | 94.8 | -9.6 | -117.2 | -3.1 |
| babel | 8.7 | 216.4 | 335.5 | 1.2 | 880.3 | 0.0 |
| compile-alexandria | 794.1 | 986.2 | 224.0 | -55.2 | 143.7 | -4.2 |
| compile-ironclad | 49,676.2 | -5,052.8 | -55,635.1 | -42,937.2 | -109,192.3 | 101.1 |
| ppcre | 2,071.2 | 656.9 | 777.7 | 156.8 | 680.0 | -4.9 |
| json | 7,013.0 | 1,673.1 | 1,632.7 | 564.8 | 1,334.5 | 52.1 |
| brightness | -1,524.4 | -725.5 | -1,236.4 | -1,374.0 | -1,152.6 | 0.0 |
| mix | 16.3 | 6.7 | -598.7 | 3.5 | -25.4 | 0.0 |
| floats | -1.8 | -3.4 | 3.1 | -5.2 | -12.6 | 0.0 |
| compile-ppcre | 790.7 | 811.8 | 330.5 | -636.2 | -483.9 | -4.6 |
| log | 657.1 | 294.7 | 391.6 | 57.9 | 444.9 | -1.9 |
| compression | 246.0 | 883.9 | 1,040.8 | 489.5 | 1,644.3 | -3.5 |
| filter | -10.5 | -3.7 | -19.4 | -17.7 | -18.4 | 0.0 |
| restarts | 12.7 | 3.7 | 2.3 | 0.4 | 0.1 | 0.0 |
| package-search | 786.5 | 157.2 | 204.5 | 118.2 | 191.0 | -1.7 |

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
The CSV reports installed T2 bodies. Some functions still run in T1. The eight
Babel converters were verified. Cold Ironclad lost 5,977 event
records. The independent exit total survived. Other missing event counts
are unknown.

Late promotions required extra pairs for babel, log, compression, package-search.

The restarts workload ran on CPU 3. CPU 2 ran CL-JSON, Babel, CL-PPCRE,
pixel sum, the log scan and compression. CPU 1 ran the remaining programs.
Perf reported 39 out-of-order events in the EGCL Alexandria build and
90 in the EGCL Ironclad build. Treat the sampled locations in those
two cold builds with caution. The independent counters and unprofiled
timings used separate requests.

EGCL revision `3e091f1d1803f059f22c008eff97dcafd2d468d5`

Executable SHA-256 `133ed95299740e65ae3d894b7b86744ba35b77dcbe538063ea88df35d63ddc5d`

SBCL 2.6.11-2.fc44 · perf version 7.3.9-200.fc44.x86_64
