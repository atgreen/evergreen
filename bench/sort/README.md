# SORT and T2 spill traffic (OPTGOAL.md)

Results for the OPTGOAL.md series: #1591, #1595, #1601, #1602, #1603.
All runs were on one shared Linux x86-64 host. Micro benchmarks were
pinned to CPU 3. Other platforms were not measured.

## Application workloads

`bench/apps/run.py --lisp egcl --egcl IMAGE --runs 5 WORKLOAD`.
These are medians of five fresh processes each. The baseline image is
the release build of c4fcb0cb, before this series. The current image is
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
| allocator changes (eg2-xl8b, eg2-p9ik) | 4,813 | 95 | 123 |

Counts are scalar `mov` stores and loads relative to RBP in
`(disassemble 'sort)`, including cold paths. The last two rows use
x86-64 release images with a 288-byte frame. The 3 KB goal remains open.

### Allocator comparison against #1609

On an iteration with both runs active, no key, a fixnum winner and
SATB logging inactive, the merge loop went from 10 frame stores and
18 loads to 5 stores and 15 loads. Following the branches from one
poll to the next gives 111 to 102 instructions when taking the right
element and 108 to 99 when taking the left. These counts exclude
the body of the predicate.

For the million-fixnum input from `bench/apps/workloads/sort`, warm
both images, copy the same input before each timed sort, alternate
the order on CPU 3 and check results after timing. Across 50 pairs,
the median ratio of new time to old time was 1.010. In four separate
`perf stat` runs per image, each covering three warmed sorts, median
retired instructions fell 6.2%, branches rose 2.2% and cycles rose
0.6%. The reduction in stack traffic did not speed up this case.

### Inline jump moves (eg2-zyrl)

Both x86-64 release images include #1610 and the allocator changes
above. Emitting two saves inline and threading the adjacent branch
cut unconditional jumps from five to three per two-run comparison.
The right and left paths fell from 95 and 93 instructions to 93 and
91, respectively. Both still execute five frame stores and twelve
loads. The full function shrank from 4,687 to 4,678 bytes.

Using the same million-fixnum input and timing procedure, the new
image won 49 of 50 pairs. Median times were 149.69 and 145.68 ms,
with a median paired reduction of 2.65%. Ten additional groups of
four pairs, each starting fresh processes, all had lower median
paired times (1.38–3.32%). Six separate counter runs per image,
each covering three warmed sorts, measured 4.86% fewer branches,
1.29% fewer instructions and 2.75% fewer cycles at the median.
