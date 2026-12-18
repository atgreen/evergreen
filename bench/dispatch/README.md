# Generic function dispatch

Run the checked mixed-receiver probe from the repository root.

```sh
target/release/egcl <bench/dispatch/primitive.lisp
sbcl --noinform --no-sysinit --no-userinit --script bench/dispatch/primitive.lisp
```

Each timed sample contains 120,000 calls after 600,000 warmup calls.
Compare allocation counts and elapsed time. Short SBCL samples have
limited clock resolution.

## Transfer to YASON

This separate workload encodes a vector of 20,000 records three times.
Each record contains an integer ID, a status string and a byte value.
Setup constructs a reference using FORMAT. The timed region includes
building each output string and checking all 380,269 characters.
The workload deliberately exercises YASON's own generic methods and
EQL specializers. It stays separate from the published application suite.

These are the sources used on Linux x86-64. Use clean checkouts of
the same revisions for both implementations.

| Source | Revision |
| --- | --- |
| [YASON](https://github.com/phmarek/yason) | `0c84b29a32c284f6b4be6f8587ff89b5702a6fda` |
| [trivial-gray-streams](https://github.com/atgreen/trivial-gray-streams) | `e3c675548a9d935fc40860349ed984687c75abe0` |
| [Alexandria](https://github.com/atgreen/alexandria) | `ec09d2346f2314fe799cd76002e465b88623417d` |

Set the three source directories to your checkouts. The example uses
the Alexandria install from bench/apps. Give each build a private
compiled-file cache, and run once to populate it before comparing
fresh processes in alternating order.

```sh
alexandria="$PWD/build/bench-apps/deps/ocicl/alexandria-ec09d23"
gray="$HOME/git/trivial-gray-streams"
yason="$HOME/git/yason"
registry="(asdf:initialize-source-registry '(:source-registry
  (:tree \"$alexandria/\") (:tree \"$gray/\") (:tree \"$yason/\")
  :ignore-inherited-configuration))"
{ echo "$registry"; cat bench/dispatch/yason.lisp; } |
  XDG_CACHE_HOME="$PWD/build/yason-egcl" target/release/egcl
{ echo '(require :asdf)'; echo "$registry"; cat bench/dispatch/yason.lisp; } |
  XDG_CACHE_HOME="$PWD/build/yason-sbcl" sbcl --noinform --no-sysinit --no-userinit --disable-debugger
```

Require a line containing only `YASON-PASSED` and check for errors.

## Linux x86-64 observations

These are preliminary seconds on a shared host with other tests running.
The two EGCL builds used automatic promotion. Before was 0249e94a.
After was 004f9e02. The latter includes primitive classification,
class-history lookup and elimination of unused next-method closures.
Each pair used fresh processes. The execution order alternated.
The CL-JSON column measures the unchanged five-round application
benchmark on CPUs 0 and 1. The YASON columns measure the separate
three-encode workload above on CPUs 8 and 9. Compare within a workload.

| Pair | CL-JSON before | CL-JSON after | YASON before | YASON after | YASON SBCL 2.6.10 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1 | 14.174 | 13.159 | 3.135 | 2.530 | 0.066 |
| 2 | 14.418 | 12.991 | 2.823 | 2.616 | 0.066 |
| 3 | 14.696 | 13.518 | 3.007 | 2.455 | 0.062 |
| 4 | 14.795 | 13.527 | 2.974 | 2.428 | 0.062 |

The medians fell by 8.4% for CL-JSON and 16.7% for YASON.
YASON allocation fell from 492,247,536 to 400,087,008 bytes.
SBCL allocated about 13.4 MB. The remaining YASON time ratio is
roughly 39 to 1. The small sample and concurrent load limit precision.
CL-PPCRE showed no clear improvement in a separate test of the first
change alone. These observations do not establish release performance.

## Guarding EQL specializers

YASON has methods for particular values. Previously one such method
disabled class history for every input to that generic function. In
337d1935 the history records which values must go through full method
selection. An integer that misses all those values can reuse a class
entry. Methods with no EQL specializers skip the scan.

The first prototype scanned inline. In one four-pair run the YASON
median fell from 2.681 to 2.309 seconds, but a repeat of the mixed
receiver probe without EQL methods rose from 58.9 to 63.6 ms.
CL-JSON moved from 13.14 to 13.34 seconds with mixed results across
pairs. The committed version moved the scan to a conditional helper.
The mixed probe then rose from 59.4 to 60.3 ms with unchanged allocation
(9,920,000 bytes per sample). These comparisons used separate runs.

The following fresh comparison isolates the committed change on YASON.
The left column uses 004f9e02, the right EGCL column uses 337d1935.
The order reversed on alternate runs, including SBCL.

| Run | YASON before | YASON after | YASON SBCL |
| --- | ---: | ---: | ---: |
| 1 | 2.5226 | 2.2869 | 0.062 |
| 2 | 2.5229 | 2.3253 | 0.054 |
| 3 | 2.4101 | 2.3391 | 0.067 |
| 4 | 2.4403 | 2.6155 | 0.064 |

The median fell 6.0% from 2.481 to 2.332 seconds, closing 6.2% of
the gap to SBCL. Allocation fell to 395,287,504 bytes. The last pair
regressed and EGCL still took 37 times as long as SBCL at the median.

## Cumulative CL-JSON comparison

This separate run compares the original eeef5066 code with 337d1935.
It includes the [character and library changes](../characters/README.md)
and all the dispatch changes above. These numbers cannot isolate the
effect of the EQL check. The unchanged bench/apps JSON workload ran
in fresh processes on CPUs 0 and 1 with automatic promotion and the
same dependencies. Each row reverses the previous execution order,
starting with the baseline, SBCL and then the candidate. Times are
seconds on a shared Linux x86-64 host during other validation.

| Run | eeef5066 | 337d1935 | SBCL |
| --- | ---: | ---: | ---: |
| 1 | 15.2225 | 13.1320 | 1.2730 |
| 2 | 14.8413 | 12.9289 | 1.2457 |
| 3 | 14.6785 | 12.8200 | 1.2734 |
| 4 | 15.0380 | 12.8832 | 1.3124 |

CL-JSON took less time in every pair. The median fell from 14.940 to
12.906 seconds (13.6%). SBCL took 1.273 seconds. That closes
14.9% of the original time gap, leaving EGCL at 10.1 times SBCL.
Halving the baseline on this host would require 7.470 seconds.
The shared load and four pairs limit the precision of these estimates.
