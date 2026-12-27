# SORT and T2 spill traffic (OPTGOAL.md)

## Million-fixnum SORT, 22 December 2026

EGCL won all [ten fresh-process pairs](fixnum-sort.tsv) on a shared
Intel Core Ultra 7 255H running Linux x86-64. Median times were
**75.14 ms for EGCL and 356.62 ms for SBCL 2.6.11**. The median of
the paired speedups was 4.74× (95% percentile bootstrap interval
4.57–4.80×, 20,000 resamples of whole pairs).

Each pair used the default EGCL bundle with automatic T2 and the
standard SBCL settings from [run.py](../apps/run.py), pinned to CPU 3.
Alternate which implementation runs first. Warm each fresh process
with 12 requests, then time one complete [request](../apps/workloads/sort/run.lisp).
It generates a million fixnums, sorts the simple vector with `#'<`,
checks every adjacent pair and verifies the two endpoints.

The original merge and numeric predicate both ran in T1. The new
library path validates the vector before writing, then scatters four
varying bytes in four stable passes on this input. It reuses the input
as one buffer. The compiler retains bounded bitwise vector loops for
automatic promotion. Both radix helpers reached T2, with no measured
deoptimizations. In 56 alternating pairs across four process groups,
promotion saved a further 7% over the radix change alone.

Separate [scoreboard](../apps/scoreboard.py) runs on CPU 3 used seven
timing trials and seven main-thread counter trials per implementation.
Times vary with load. One out-of-order perf event occurred in the
separate EGCL instruction profile.

| Build | Median ms | Instructions | Branch misses | Allocated bytes |
|---|---:|---:|---:|---:|
| EGCL `aed811c2` | 341.85 | 4,321,920,440 | 9,493,266 | 24,000,064 |
| EGCL with radix and automatic T2 | 59.91 | 972,416,447 | 18,915 | 16,002,096 |
| SBCL paired with the new build | 337.59 | 2,584,504,187 | 10,623,368 | 8,000,016 |

At 100,000 elements, the mixed microbenchmark initially showed slower
list and keyed cases. Isolating each operation on CPU 4 for 26 alternating
pairs gave new/old median time ratios of 0.99 for random lists, 0.98 for
sorted lists and 0.99 for keyed vectors. Those paths still use the merge.
The random fixnum vector ratio was 0.15.

## Earlier results

Results for the OPTGOAL.md series: #1591, #1595, #1601, #1602, #1603.
All runs were on one shared Linux x86-64 host. Micro benchmarks were
pinned to CPU 3. Other platforms were not measured.

## Application workloads

`bench/apps/run.py --lisp egcl --egcl IMAGE --runs 5 WORKLOAD`.
These are medians of five fresh processes each. The baseline image is
the release build of c4fcb0cb, before this series. The comparison image is
the release build of #1603. The comparison also includes the upstream
commits merged in between (#1585 to #1600). Only SORT runs code that
these changes target directly.

| Workload | c4fcb0cb | after #1603 | Change | SBCL |
|---|---:|---:|---:|---:|
| sort (1,000,000 fixnums, `#'<`) | 0.236 s | 0.205 s | −13% | 0.215 s |
| hash (EQUAL table, 200,000 keys) | 0.127 s | 0.125 s | −2% | 0.109 s |
| ppcre | 0.371 s | 0.354 s | −4.5% | |
| json (CL-JSON round trip) | 2.160 s | 2.146 s | −0.6% | |
| babel | 0.120 s | 0.120 s | 0% | |

## Micro benchmarks

`target/release/egcl < bench/sort/sort.lisp` reports the best of five
runs per case. Each comparison alternates images over three rounds.

- **#1591** (release edge-store elision), against c4fcb0cb: the median
  time ratio at n=100000 was 0.888.
- **#1595** (SVREF scratch vectors and register call results), against
  #1591: n=1000 cases were 19–22% faster, n=100000 cases 5–19% faster.
- **#1602** (LOOP hash snapshots), with `bench/sort/maphash-equalp.lisp`:
  MAPHASH over 100,000 entries went from 7.66 ms to 5.41 ms. The EQUALP
  case went from 1.01 ms to 0.86 ms. SBCL takes 0.40 ms and 0.085 ms.

## SORT object

| | Bytes | Frame stores | Frame loads |
|---|---:|---:|---:|
| c4fcb0cb | 8,823 | 162 | 190 |
| after #1603 | 5,430 | 108 | 138 |
| after #1609 | 4,942 | 103 | 134 |
| after #1627 (`2b4f17ec`) | 4,768 | 93 | 128 |
| allocator and inline jump moves (`e229216a`) | 4,753 | 93 | 128 |

Counts are scalar `mov` stores and loads relative to RBP in
`(disassemble 'sort)`, including cold paths. The last two rows use
x86-64 release images with a 304-byte frame. The 3 KB goal remains open.

### Allocator and inline jump moves against #1627 (eg2-7sst)

This comparison measures eg2-xl8b and eg2-zyrl together after the
rebase. Both builds include the [vector store selection and colored
spill slots](../../docs/developer/register-allocation.md) from #1611 and #1613.

With both runs active, no key, a fixnum winner and SATB logging
inactive, both builds execute seven frame stores and sixteen loads
per comparison. Following the branches between polls and excluding
the predicate body gives 96 instructions (four unconditional jumps)
for a right winner and 93 (three jumps) for a left winner in either
build. The 15-byte reduction leaves these paths unchanged.

For the million-fixnum input from `bench/apps/workloads/sort` (seed
12345), pin both release images to CPU 3 on a shared Linux x86-64
host (Core Ultra 7 255H). Check that SORT and `<` run at T2, warm
each image with one sort and verify order and endpoints. Alternate
which image runs first, copy the input before timing each REPL call
to SORT and compare the result with the warmup vector afterwards.

In the [paired timings](allocator-1627.tsv), group 0 uses the same
two processes for 50 pairs. Median wall times were 258.978 ms on
#1627 and 253.940 ms with the allocator changes. The median of the
50 paired time ratios was 0.98445 (1.55% less time). Groups 1–10 each
start two fresh processes for four pairs. Nine groups had a median
ratio below one. The median of the ten group medians was 0.98652
(1.35% less time). The 95% percentile bootstrap intervals were
0.9820–0.9851 for pairs in group 0 and 0.9806–0.9915 for group
medians, using 10,000 resamples of the respective units.

Six separate `perf stat` batches per image each covered three warmed
sorts. Median user-mode counts fell 0.66% for retired instructions,
0.33% for branches and 1.96% for cycles. The small timing improvement
is specific to this workload and host. The counts give no evidence
of fewer frame accesses on the two merge paths above.
