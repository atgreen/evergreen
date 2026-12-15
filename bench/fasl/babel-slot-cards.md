# Inline reference stores on Linux x86-64

Compare a release built at 0bdde7189 with the same tree plus native card
marks. Both builds include the previous direct character stores. The
machine was an Intel Core Ultra 7 255H. Pin both processes to CPUs 6–7.

```sh
taskset -c 6,7 python3 bench/fasl/loader_pair.py --babel --pairs 25 \
    "$before" "$after" > pairs.csv
python3 bench/fasl/loader_report.py pairs.csv
```

[Raw pairs](babel-slot-cards-pairs.csv) include one cache build per
binary. Treat those two cold observations as setup only. The 25 pairs
use fresh processes, randomized order, 51 unchanged FASLs per cache
and a UTF-8 round trip after each LOAD-SYSTEM.

For an isolated store loop, start one REPL per binary and define

```lisp
(defun card-test (v x n)
  (dotimes (i n) (setf (svref v 1) x))
  (svref v 1))
```

Warm each process with 10,000 iterations. Time the complete request
`(card-test (vector nil nil) (list 7) 1000000)` through its printed
result `(7)` in 15 randomized pairs using alexandria.py's request
helper. This stresses repeated reference writes to one cache-hot slot.
It includes loop and REPL overhead and does not measure scanning a
large old generation.

The store loop median fell from 18.003 ms to 3.884 ms. The paired
median time ratio was 0.2133. Cached Babel load medians were 296.798
and 283.226 ms. The paired median load ratio was 0.9487 with bootstrap
95% interval [0.9204, 0.9643]. Including the UTF-8 check gave 0.9492
[0.9194, 0.9653].

Four additional cached LOAD-SYSTEM requests per build sampled main
thread user cycles every 500,003 events with the cpu_atom PMU.
Objects::write dropped from 389/8649 to zero of 8368 exclusive samples.
The SlotCards routines accounted for 35 samples in the new build.
Symbol-level counts can change with inlining. Use the paired measurements
for elapsed time. The helper still handles mixed-layout tagged fields.

## Building the release image

The initial 64 KiB table with hash lookups and owner removal at collection
time made image creation expensive. A pinned profiled run took 180 s
versus 95 s for the baseline. Its first 30 seconds showed heavy hash
table removal. The revised table covers 1 GiB before wrapping, uses
dense owner indexes and scans marked slots in place. This trades extra
metadata for less work on each write. Large heaps can still alias.

With the Rust executable already compiled in each checkout, one matched
pair of concurrent `make release` runs pinned to performance cores 2
and 4 took 102.85 s before and 101.77 s after. Peak RSS reported by
GNU time increased from 741,376 to 797,648 KiB. One pair cannot establish
a build speedup. This measurement includes the bootstrap, image dump
and release checks. It excludes compilation of Rust dependencies.
