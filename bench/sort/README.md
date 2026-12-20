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

Counts are `mov [rbp-…]` stores and loads in `(disassemble 'sort)`.
OPTGOAL milestone 2 asks for under 3 KB. The remaining size is mostly
the 800-byte prologue clear, the inline write barriers, keyword parsing
and the generic copy back into a non-simple input. The prologue clear
needs sparse root maps wider than 64 slots (bliss-dxpnq.7).
