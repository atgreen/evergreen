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
