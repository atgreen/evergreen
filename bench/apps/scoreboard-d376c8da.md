# Application scoreboard for `d376c8da`

20 December 2026 · [Speed data](scoreboard-d376c8da.tsv) · [228 trials](scoreboard-d376c8da-trials.csv) · [Counters and sampled estimates](scoreboard-d376c8da.csv) · [Method](scoreboard.md)

![Warmed programs, startup and library compilation](scoreboard-d376c8da.svg)

This is the source tree merged as [4e1e4ee28](https://github.com/atgreen/evergreen/commit/4e1e4ee289345015156f06526ea9ef75ae1ee94f).
Compared with [c4fcb0cb](scoreboard-c4fcb0cb.md), EQUAL hash retired
4.6% fewer instructions and CL-JSON retired 3.4% fewer. CL-PPCRE’s
access log retired 0.45% more. Separate paired launches isolate the
[short copy change](README.md#short-string-copies-on-x86-64) more closely.
Host load changed substantially between milestones.

CL-JSON took 2.28 s against 1.34 s for SBCL. Package search retired
14.2 times as many instructions as SBCL. Its largest sampled call edge
was the scanner closure entering the runtime control dispatcher, an
estimated 1.89 million calls. The scanner establishes nine dynamic
bindings for each candidate string. The same dispatcher dominates the
native instruction samples for CL-JSON.

## Work per request

Counts are millions of retired user instructions and near calls on the
application thread. Changes compare EGCL with the previous milestone.
Blank changes indicate a new workload. The time ratio divides EGCL by
SBCL. A value below one favors EGCL.

| Program | EGCL instructions | SBCL instructions | Change | EGCL calls | SBCL calls | Time ratio |
|---|---:|---:|---:|---:|---:|---:|
| idle | 876.4 | 7.4 | +0.07% | 8.16 | 0.13 | 37.40× |
| fib | 231.9 | 311.3 | +0.04% | 7.11 | 24.74 | 0.51× |
| tak | 486.6 | 494.4 | +0.02% | 9.60 | 31.87 | 0.91× |
| sort | 4,445.9 | 2,584.5 | 0.00% | 20.78 | 42.86 | 1.08× |
| hash | 1,543.4 | 854.4 | -4.57% | 16.95 | 12.06 | 1.31× |
| babel | 2,190.5 | 712.3 | 0.00% | 0.19 | 0.28 | 2.40× |
| compile-alexandria | 4,621.0 | 2,536.9 | +0.13% | 49.35 | 40.97 | 1.09× |
| compile-ironclad | 151,616.8 | 314,181.9 | +0.50% | 2,376.20 | 4,920.64 | 0.25× |
| ppcre | 6,588.3 | 2,162.4 | +0.45% | 69.78 | 29.64 | 3.04× |
| json | 20,958.0 | 8,837.5 | -3.40% | 256.89 | 146.50 | 1.70× |
| brightness | 166.0 | 6,179.0 | -0.01% | 0.07 | 268.52 | 0.04× |
| mix | 288.3 | 881.8 | 0.00% | 0.63 | 0.18 | 0.47× |
| floats | 1,106.4 | 33.6 | -0.01% | 16.06 | 2.07 | 8.02× |
| compile-ppcre | 7,260.4 | 6,461.7 | +0.02% | 77.53 | 106.66 | 0.90× |
| log | 2,534.0 | 617.8 | -0.13% | 18.28 | 7.75 | 3.28× |
| compression | 5,104.5 | 805.6 | 0.00% | 52.86 | 5.31 | 4.55× |
| filter | 507.3 | 79.6 |  | 7.56 | 2.08 | 4.85× |
| restarts | 28.4 | 9.1 |  | 0.42 | 0.16 | 1.67× |
| package-search | 1,562.3 | 110.2 |  | 20.76 | 0.93 | 9.80× |

## Where EGCL spends extra instructions

Estimates in millions, EGCL minus SBCL. Negative entries favor EGCL.
Native includes helpers and their stack traffic. Stack refers only to
generated moves. The CSV contains the integer partitions and sample counts.
Small samples give uncertain estimates.

| Program | Native | Stack | Tests | Frames | Other | Unknown |
|---|---:|---:|---:|---:|---:|---:|
| idle | 741.3 | 37.9 | 46.3 | 8.4 | 37.9 | -3.0 |
| fib | -66.2 | -6.6 | 67.0 | -113.3 | 39.7 | 0.0 |
| tak | -44.6 | 148.5 | 83.3 | -118.1 | -76.8 | 0.0 |
| sort | 26.9 | 593.4 | 1,082.3 | -328.9 | 487.7 | 0.0 |
| hash | 557.8 | 181.4 | 110.4 | 20.9 | -179.0 | -2.6 |
| babel | 7.8 | 206.1 | 334.0 | -0.0 | 930.4 | 0.0 |
| compile-alexandria | 699.8 | 693.4 | 598.4 | -93.5 | 190.7 | -4.7 |
| compile-ironclad | 49,101.1 | -5,195.6 | -55,555.4 | -43,467.5 | -107,682.4 | 234.7 |
| ppcre | 2,037.4 | 874.8 | 661.6 | 170.9 | 689.9 | -8.7 |
| json | 6,185.6 | 2,129.5 | 2,371.1 | 383.3 | 1,051.7 | -0.9 |
| brightness | -462.1 | -961.5 | -822.7 | -2,651.2 | -1,115.6 | 0.0 |
| mix | 25.1 | 5.3 | -507.4 | -0.2 | -116.3 | 0.0 |
| floats | 1,002.4 | 3.9 | 37.6 | 3.2 | 25.6 | 0.0 |
| compile-ppcre | 864.6 | 812.4 | 305.0 | -616.5 | -561.9 | -4.9 |
| log | 616.1 | 405.2 | 432.0 | 65.8 | 397.5 | -0.4 |
| compression | 251.5 | 905.5 | 985.0 | 555.5 | 1,604.3 | -2.9 |
| filter | 464.1 | 5.8 | -12.7 | -13.6 | -15.9 | 0.0 |
| restarts | 11.1 | 5.3 | 0.2 | 1.1 | 1.6 | 0.0 |
| package-search | 791.0 | 161.9 | 209.9 | 105.4 | 185.2 | -1.4 |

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
The CSV reports installed T2 bodies, not universal T2 coverage. The eight
Babel converters were verified. Cold Ironclad lost 5,977 event
records. The independent exit total survived. Other missing event counts
are unknown.

Late promotions required extra pairs for babel, compression, restarts, package-search.

The initial 30-request Babel warmup lost all five attempts to late
promotions. A fresh comparison used 64 warmups on CPU 0. The three
added workloads used CPU 1 and the others used CPU 4. Perf reported
65 out-of-order events in the EGCL Ironclad profile. Treat the location
estimates for that cold build with care.

EGCL revision `d376c8da8d0c4f3e46ee23539073d69a724b5773`

Executable SHA-256 `03e64a26f2fbec014f167743103d4dda6cba4fb2c641f257963edcba6d90e265`

SBCL 2.6.11-2.fc44 · perf version 7.3.9-200.fc44.x86_64
