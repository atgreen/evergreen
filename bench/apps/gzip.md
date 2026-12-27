# Gzip round trips on Linux x86-64

EGCL took **38.06 ms** against **42.66 ms** for SBCL 2.6.11 in the
latest comparison. EGCL used 11.2% less time in paired measurements
(95% bootstrap interval 10.0% to 12.7%). Switching from eight table
lookups to carry-less multiplication saved a further 5.3% within
EGCL (3.8% to 6.6%). All four groups favored the new path.

![Median times for the two checksum paths and SBCL](gzip-fold.svg)

[Paired times](gzip-fold-times.csv) · [Separate counter and allocation trials](gzip-fold-counters.csv)

## Folding four blocks in parallel

On x86-64 with PCLMULQDQ, the runtime checks that the table implements
a reflected CRC. It derives multipliers from the entries, processes
four 16-byte blocks in parallel, then combines the partial results
in order. Other XOR-linear tables and machines without the instruction
keep the eight-lookup path. Both versions use the same T2 guards,
bounded chunks and poll points.

| CPU | Group | Eight lookups (ms) | Folding (ms) | SBCL (ms) | Folding / SBCL |
|---:|---:|---:|---:|---:|---:|
| 2 | 1 | 40.186 | 37.712 | 43.410 | 0.874 |
| 2 | 2 | 39.508 | 37.826 | 42.688 | 0.884 |
| 3 | 1 | 40.068 | 38.372 | 42.641 | 0.894 |
| 3 | 2 | 39.389 | 38.299 | 42.193 | 0.891 |

| Per round trip | Eight lookups | Folding | SBCL |
|---|---:|---:|---:|
| Main thread CPU (ms) | 38.874 | 36.905 | 41.415 |
| Bytes allocated | 10,379,664 | 10,379,664 | 10,187,376 |
| Instructions (millions) | 988.2 | 974.1 | 805.5 |
| Branches (millions) | 232.5 | 231.8 | 131.0 |

This comparison repeated the 280-warmup, 31-round method below with
fresh processes on the same two cores. All T2 maps remained stable.
The eight-lookup build took 39.79 ms in this run. Compare builds
within the same experiment because CPU frequency and scheduling vary.

## Earlier comparison with scalar loops

EGCL took **40.28 ms** per [round trip](workloads/compression/run.lisp)
against **43.53 ms** for SBCL 2.6.11 on 22 December 2026. With scalar
checksum loops EGCL took **46.89 ms**. Batching both loops cut **6.61 ms**
from the EGCL time. EGCL led in all four groups with stable T2 code.

![Median times for scalar EGCL, batched EGCL and SBCL](gzip.svg)

[Elapsed and main thread CPU times](gzip-times.csv) · [Separate allocation and counter trials](gzip-counters.csv)

## Why this worked

One request compresses and decompresses [eight files](workloads/compression/setup.lisp).
Salza2 2.1 and Chipz 20260821-4ce0bc5 each checksum 2,104,611 bytes.
The request requires 449,590 compressed bytes and compares every
decoded file with its original. All three builds ran the same workload
with the same dependencies and their usual implementation features.

In an exploratory profile, the two EGCL checksum loops together accounted
for 11,689 of 59,375 sampled cycles (19.7%). Looking only for functions
where EGCL lost to SBCL would have missed them. Chipz selects a single
32-bit state on SBCL. Both libraries use two 16-bit halves on EGCL.

T2 recognizes the operations on the two halves and checks the array
layouts and bounds. The runtime verifies that the actual table distributes
over XOR. That lets it process eight bytes with independent table lookups
instead of waiting on the result of every preceding byte. It uses 8 KiB
of stack storage and retains no table between chunks. A table that fails
the check runs the original loop. No package names, function names or
polynomials enter the decision. See [T2](../../docs/developer/tiering.md) and
[primitive version 84](../../docs/developer/abi.md).

## Paired measurements

| CPU | Group | EGCL scalar | EGCL batched | SBCL | Batched / SBCL |
|---:|---:|---:|---:|---:|---:|
| 2 | 1 | 48.261 | 41.624 | 43.614 | 0.948 |
| 2 | 2 | 46.908 | 40.015 | 43.948 | 0.941 |
| 3 | 1 | 46.875 | 40.542 | 42.458 | 0.950 |
| 3 | 2 | 46.843 | 39.955 | 43.445 | 0.932 |

Each time is the median elapsed milliseconds in a fresh process.
The headline times and CPU times are medians of the four group medians.
The last column is the median of the 31 within-round ratios. The median
of those group ratios was **0.945** (95% bootstrap interval 0.927 to
0.955). The interval resamples groups and then rounds within groups,
with 5,000 draws. Four groups on one Intel Core Ultra 7 255H give a
local estimate. Other CPUs and workloads may behave differently.

| Per round trip | EGCL scalar | EGCL batched | SBCL |
|---|---:|---:|---:|
| Main thread CPU (ms) | 45.718 | 39.172 | 41.821 |
| Bytes allocated | 10,379,664 | 10,379,664 | 10,187,376 |
| Instructions (millions) | 1,131.5 | 988.1 | 805.5 |
| Branches (millions) | 246.6 | 232.5 | 131.0 |

The main thread CPU times also favor batching. EGCL still retires more
instructions than SBCL and allocates slightly more. Counters and allocations
come from separate sets of five requests per process outside the timed
rounds. Allocation uses each implementation's own counter.

## Method

Both EGCL builds came from the local gzip work on top of `b4ac3d60`.
The scalar build includes the preceding compiler changes. It predates
the batched loop and its runtime helper. The SBCL package was
`2.6.11-2.fc44`. Each CPU ran its own group of three processes. The
second group on each CPU reversed launch order. The harness used the
[scoreboard](scoreboard.py) session and request protocol and shuffled
the order of the three implementations each round.

The scalar comparison CSV files include six additional groups of 51 rounds marked
`stable_t2=False`. At 230 warmups a class lookup promoted during
measurement. At 340 warmups two hash helpers promoted. Those runs
also favored EGCL, but are excluded from the table and interval.
The four reported groups used 280 warmups and 31 rounds each, with
the complete T2 map checked before and after measurement. This is a
focused comparison and leaves the historical full-suite results intact.
