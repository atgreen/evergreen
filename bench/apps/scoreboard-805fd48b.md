# Application scoreboard for `805fd48b`

20 December 2026 · [Speed data](scoreboard-805fd48b.tsv) · [228 trials](scoreboard-805fd48b-trials.csv) · [Counters and sampled estimates](scoreboard-805fd48b.csv) · [Method](scoreboard.md)

![Warmed programs, startup and library compilation](scoreboard-805fd48b.svg)

This run measures [PR #1594](https://github.com/atgreen/evergreen/pull/1594)
on the performance branch, including the adaptive arithmetic from
[PR #1593](https://github.com/atgreen/evergreen/pull/1593). It predates
the separate allocator changes merged during the run and the later
experiment with checked multiplication.

EGCL led on 6 of 15 warmed programs. Compared with the
[previous scoreboard](scoreboard-c46370a5.md), CL-JSON retired 0.4%
fewer instructions and the Babel count stayed within 0.01%. Package
search fell 1.5%. Cold compilation of Alexandria and CL-PPCRE rose
0.2% each. Changes this small on a shared host need repeated comparisons.

CL-JSON took 2.476 s against 1.395 s for SBCL, a 1.77× gap.
Both elapsed medians rose from the previous run. The lower ratio
does not establish a speedup. The more stable comparison is 21.05
billion instructions against 8.84 billion. Of the excess, sampling
attributed 6.81 billion to native code, 1.92 billion to generated
stack moves and 1.78 billion to generated tests and branches. Native
code made an estimated 59.0 million calls into other native code
against 16.4 million for SBCL. The 15 warmed diagnostic requests
recorded zero exits to T1.

## Work per request

Counts are millions of retired user instructions and near calls on the
application thread. Changes compare EGCL with the previous milestone.
Blank changes indicate a new workload. The time ratio divides EGCL by
SBCL. A value below one favors EGCL.

| Program | EGCL instructions | SBCL instructions | Change | EGCL calls | SBCL calls | Time ratio |
|---|---:|---:|---:|---:|---:|---:|
| idle | 877.1 | 7.4 | +0.04% | 8.16 | 0.13 | 35.41× |
| fib | 232.0 | 311.3 | -0.00% | 7.11 | 24.74 | 0.49× |
| tak | 486.6 | 494.4 | -0.02% | 9.60 | 31.87 | 0.87× |
| sort | 4,443.9 | 2,584.5 | -0.05% | 20.78 | 42.86 | 1.07× |
| hash | 1,542.4 | 854.4 | -0.07% | 16.95 | 12.06 | 1.23× |
| babel | 2,190.5 | 712.4 | -0.00% | 0.19 | 0.29 | 2.39× |
| compile-alexandria | 4,632.4 | 2,536.9 | +0.21% | 49.35 | 40.97 | 1.11× |
| compile-ironclad | 151,478.8 | 314,443.6 | +0.02% | 2,375.51 | 4,924.34 | 0.25× |
| ppcre | 6,386.7 | 2,162.5 | -0.74% | 67.08 | 29.64 | 3.25× |
| json | 21,053.7 | 8,840.2 | -0.40% | 258.44 | 146.52 | 1.77× |
| brightness | 166.0 | 6,179.0 | -0.04% | 0.07 | 268.52 | 0.04× |
| mix | 284.2 | 881.8 | -0.02% | 0.58 | 0.18 | 0.47× |
| floats | 13.7 | 33.6 | -0.32% | 0.07 | 2.07 | 0.44× |
| compile-ppcre | 7,279.1 | 6,461.7 | +0.22% | 77.57 | 106.66 | 0.86× |
| log | 2,510.1 | 618.3 | -0.92% | 18.28 | 7.76 | 3.44× |
| compression | 5,106.5 | 805.6 | -0.02% | 52.87 | 5.31 | 4.43× |
| filter | 10.0 | 79.6 | +0.04% | 0.06 | 2.07 | 0.29× |
| restarts | 28.2 | 9.1 | -0.17% | 0.42 | 0.16 | 1.46× |
| package-search | 1,572.0 | 110.3 | -1.52% | 20.84 | 0.93 | 13.17× |

## Where EGCL spends extra instructions

Estimates in millions, EGCL minus SBCL. Negative entries favor EGCL.
Native includes helpers and their stack traffic. Stack refers only to
generated moves. The CSV contains the integer partitions and sample counts.
Small samples give uncertain estimates.

| Program | Native | Stack | Tests | Frames | Other | Unknown |
|---|---:|---:|---:|---:|---:|---:|
| idle | 730.0 | 38.9 | 56.2 | 17.3 | 30.2 | -3.0 |
| fib | -83.7 | -17.3 | 68.0 | -88.5 | 42.1 | 0.0 |
| tak | -50.1 | 150.1 | 89.0 | -131.0 | -65.6 | -0.3 |
| sort | 38.6 | 709.9 | 1,071.7 | -333.6 | 372.8 | 0.0 |
| hash | 531.7 | 152.7 | 98.3 | 7.8 | -99.4 | -3.0 |
| babel | 9.2 | 187.0 | 321.0 | -0.9 | 961.8 | 0.0 |
| compile-alexandria | 785.2 | 695.1 | 519.7 | -121.3 | 216.8 | 0.0 |
| compile-ironclad | 49,483.9 | -6,591.1 | -55,753.7 | -42,100.1 | -108,189.6 | 185.7 |
| ppcre | 1,818.0 | 766.1 | 779.9 | 116.4 | 750.0 | -6.2 |
| json | 6,809.6 | 1,919.3 | 1,783.0 | 161.8 | 1,527.5 | 12.1 |
| brightness | -992.7 | -1,698.7 | -622.3 | -1,183.6 | -1,515.6 | 0.0 |
| mix | 17.3 | 3.6 | -520.3 | -2.8 | -95.4 | 0.0 |
| floats | 1.1 | -11.1 | 2.9 | -3.4 | -9.5 | 0.0 |
| compile-ppcre | 767.5 | 1,076.4 | 203.2 | -540.6 | -684.3 | -4.8 |
| log | 658.0 | 397.8 | 406.9 | 49.8 | 379.7 | -0.4 |
| compression | 259.9 | 871.2 | 986.9 | 587.6 | 1,597.5 | -2.4 |
| filter | -12.4 | -3.3 | -17.1 | -19.9 | -16.8 | 0.0 |
| restarts | 14.2 | 2.8 | 0.8 | 1.1 | 0.2 | 0.0 |
| package-search | 810.2 | 156.6 | 181.7 | 117.2 | 196.7 | -0.8 |

## Runs and tier activity

These are medians of three alternating pairs per engine for each of
timing and counting. Warm pairs reuse a REPL after both engines warm up.
Each cold build has a fresh process and cache. All runs used Linux x86-64
on a shared Core Ultra 7 255H with no SMT sibling on the measured core.
The trial CSV records affinity and requested warmups. Both engines used
the same core within a pair. This run repeats the preceding milestone’s core assignments and warmup counts.
The timing range for each engine is in the counters CSV.

There were zero recorded exits on the recording thread during setup,
warmup and measured requests, including cold compilation where applicable.
Startup has no in-Lisp probe. No timed warm interval changed T2 maps.
The CSV counts installed T2 bodies. Some functions remain in T1. The eight
Babel converters were verified. Cold Ironclad lost 5,977 event
records. The independent exit total survived. Other missing event counts
are unknown.

Late promotions required extra pairs for babel, log, compression, package-search.

EGCL revision `805fd48b4804b7922ab262a3ae9edc5632428132`

Executable SHA-256 `4aa0b6ed14f082b9ef6e46fdc52f6c195033bca1fa3165946c290546ea73afd7`

SBCL 2.6.11-2.fc44 · perf version 7.3.9-200.fc44.x86_64
