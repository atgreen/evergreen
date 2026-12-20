# Application scoreboard for `c46370a5`

20 December 2026 · [Speed data](scoreboard-c46370a5.tsv) · [228 trials](scoreboard-c46370a5-trials.csv) · [Counters and sampled estimates](scoreboard-c46370a5.csv) · [Method](scoreboard.md)

![Warmed programs, startup and library compilation](scoreboard-c46370a5.svg)

The [byte-sum change in PR #1588](https://github.com/atgreen/evergreen/pull/1588)
keeps the SIMD loop when the accumulator is declared a fixnum.
The standard suite uses the original undeclared sum. It was already
vectorized. The [separate declared-sum tests](README.md#what-happens-with-a-declared-sum)
show the improvement. The charted tree matches the squash on main
at `c28fa707`.

CL-JSON retired 21.14 billion instructions against 8.84 billion.
Of the 12.30 billion extra instructions, sampling attributes 6.34
billion to native code, 2.18 billion to generated tests and branches,
and 2.05 billion to generated stack moves. Estimated calls within
native code were 58.0 million against 16.9 million. Calls from
generated to native code were 64.3 million against 6.1 million.
The application thread recorded no deoptimizations during any
of the 15 warm diagnostic requests.

CL-JSON took 1.73 s versus 0.807 s, a gap of 2.14× compared with
[1.79× previously](scoreboard-7c4d3ed8.md). The new EGCL range was
1.35–2.46 s and SBCL’s was 0.739–1.21 s. Runs shared a busy machine.
On two more launches against the compiler at `e67d255e`, CL-JSON
elapsed medians rose 19.9% and 7.7%. Instruction changes were −2.6%
and +1.1%. All 74 T2 names and sizes matched. Neither
run recorded time in the scheduler queue. The byte-sum speedup does
not extend to CL-JSON.

The first two restart launches failed to promote VALIDATE-ROWS
after 12 and 36 warmups. The accepted launch used 160 and verified
both required bodies. Each cold Ironclad compiler cache was archived
and verified after the paired processes exited, outside measurement.

## How much of the CL-JSON slowdown was time waiting for a core?

[Two fresh comparisons](json-scheduler-c46370a5.csv) alternated EGCL
builds on CPU 3 and reversed launch order in the second pair. Each
process ran 24 warmups, four counter passes and ten unprofiled timings.
All four installed the same 74 T2 names and code sizes. Instruction
medians fell 0.27% and 1.15%, within earlier process variation.

| Launch | Revision | Elapsed | Application thread on CPU | Waiting for CPU |
|---|---|---:|---:|---:|
| A | e67d255e | 3.239 s | 2.645 s | 585 ms |
| A | c46370a5 | 3.705 s | 2.609 s | 1,075 ms |
| B | e67d255e | 2.692 s | 2.662 s | 4.1 ms |
| B | c46370a5 | 2.631 s | 2.602 s | 4.7 ms |

In A, the new process waited an extra 490 ms for the core. That
accounts for the 466 ms increase in elapsed time even though CPU
time fell slightly. In B, both processes waited less than 5 ms at
the median and the new build finished 2.2% sooner. These runs show
no consistent CPU slowdown. They cannot reconstruct the scheduling
delays in the earlier measurements. See [counter definitions](scoreboard.md#cpu-time-and-scheduling-delays).

## Work per request

Counts are millions of retired user instructions and near calls on the
application thread. Changes compare EGCL with the previous milestone.
Blank changes indicate a new workload. The time ratio divides EGCL by
SBCL. A value below one favors EGCL.

| Program | EGCL instructions | SBCL instructions | Change | EGCL calls | SBCL calls | Time ratio |
|---|---:|---:|---:|---:|---:|---:|
| idle | 876.7 | 7.4 | +0.04% | 8.16 | 0.13 | 31.18× |
| fib | 232.0 | 311.3 | +0.01% | 7.11 | 24.74 | 0.50× |
| tak | 486.7 | 494.4 | +0.02% | 9.60 | 31.87 | 0.87× |
| sort | 4,446.3 | 2,584.5 | +0.01% | 20.78 | 42.86 | 1.00× |
| hash | 1,543.5 | 854.4 | +0.01% | 16.95 | 12.06 | 1.45× |
| babel | 2,190.6 | 712.3 | +0.01% | 0.19 | 0.28 | 2.44× |
| compile-alexandria | 4,622.5 | 2,537.2 | -0.01% | 49.33 | 40.98 | 1.47× |
| compile-ironclad | 151,454.1 | 314,404.8 | +0.07% | 2,375.37 | 4,923.86 | 0.28× |
| ppcre | 6,434.2 | 2,162.4 | +0.19% | 66.78 | 29.64 | 3.11× |
| json | 21,138.8 | 8,839.0 | +1.19% | 260.84 | 146.50 | 2.14× |
| brightness | 166.1 | 6,179.0 | -0.11% | 0.07 | 268.52 | 0.05× |
| mix | 284.3 | 881.8 | +0.04% | 0.58 | 0.18 | 0.43× |
| floats | 13.7 | 33.6 | -0.28% | 0.07 | 2.07 | 0.43× |
| compile-ppcre | 7,263.4 | 6,462.1 | -0.01% | 77.52 | 106.66 | 0.52× |
| log | 2,533.4 | 617.5 | -0.08% | 18.28 | 7.74 | 3.71× |
| compression | 5,107.5 | 805.5 | +0.05% | 52.87 | 5.31 | 4.31× |
| filter | 10.0 | 79.6 | +1.62% | 0.06 | 2.07 | 0.36× |
| restarts | 28.2 | 9.1 | -0.95% | 0.42 | 0.16 | 1.41× |
| package-search | 1,596.3 | 110.6 | +0.04% | 21.35 | 0.93 | 9.57× |

## Where EGCL spends extra instructions

Estimates in millions, EGCL minus SBCL. Negative entries favor EGCL.
Native includes helpers and their stack traffic. Stack refers only to
generated moves. The CSV contains the integer partitions and sample counts.
Small samples give uncertain estimates.

| Program | Native | Stack | Tests | Frames | Other | Unknown |
|---|---:|---:|---:|---:|---:|---:|
| idle | 745.4 | 7.4 | 52.0 | 0.0 | 59.4 | 5.0 |
| fib | -71.0 | -3.0 | 77.2 | -120.3 | 37.7 | 0.0 |
| tak | -51.6 | 138.3 | 96.8 | -125.8 | -65.5 | 0.0 |
| sort | 30.8 | 610.9 | 1,058.5 | -332.4 | 494.0 | 0.0 |
| hash | 482.5 | 192.4 | 133.1 | -9.3 | -106.5 | -3.0 |
| babel | 12.4 | 196.3 | 327.4 | -0.4 | 942.6 | 0.0 |
| compile-alexandria | 778.4 | 748.8 | 487.8 | -11.6 | 81.9 | 0.0 |
| compile-ironclad | 50,221.2 | -7,877.6 | -61,481.2 | -38,610.3 | -105,343.2 | 140.3 |
| ppcre | 1,808.4 | 750.9 | 764.7 | 177.1 | 773.2 | -2.5 |
| json | 6,335.9 | 2,054.7 | 2,179.2 | 356.0 | 1,377.7 | -3.8 |
| brightness | -485.0 | -1,287.0 | -1,932.7 | -1,229.4 | -1,078.8 | 0.0 |
| mix | 20.1 | 3.7 | -593.5 | 2.6 | -30.4 | 0.0 |
| floats | -3.4 | -6.2 | 3.1 | -7.6 | -5.7 | 0.0 |
| compile-ppcre | 822.1 | 762.2 | 207.6 | -519.2 | -471.4 | 0.0 |
| log | 656.4 | 382.3 | 422.5 | 56.5 | 399.0 | -0.7 |
| compression | 239.2 | 917.5 | 1,040.4 | 548.8 | 1,559.7 | -3.7 |
| filter | -11.0 | -1.5 | -19.8 | -19.0 | -18.3 | 0.0 |
| restarts | 14.9 | 2.4 | 1.6 | 0.3 | -0.1 | 0.0 |
| package-search | 774.7 | 165.1 | 217.2 | 111.8 | 219.0 | -2.0 |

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
Babel converters were verified. Cold Ironclad lost 5,975 event
records. The independent exit total survived. Other missing event counts
are unknown.

Late promotions required extra pairs for babel, log, compression, package-search.

EGCL revision `c46370a572925e55f918c1a81cde368e1f9decc7`

Executable SHA-256 `8521e5023759324e29091e06bac562147e25a24b1dc99ec2c82247ea9ba14f96`

SBCL 2.6.11-2.fc44 · perf version 7.3.9-200.fc44.x86_64
