# Does Grove need a second graph?

**On the five workloads below, incremental live tracing preserved or
improved Grove's worst-pause result without building the graph.** The
strongest case was a compile-and-load run retaining sparse strings.
The weakest was CLOS mutation, where the comparison against graph-only
marking was close. Keep Timber as the default and prioritize live tracing
for longer application trials. Keep graph capture as the control and
for experiments that need indexed old-region evacuation.

This is a follow-up to the [original review and research survey](grove-review.md).
The [collector guide](concurrent-gc.md) describes the implementation,
switches, trace fields and correctness checks. The [multi-mutator
protocol](grove-parallel.md) describes future work.

## Isolating the cost

Ordinary Grove builds a graph and an incoming-reference index, marks
on a worker and may evacuate an old region. **Compare `grove-mark` to
`grove-live` first.** Both use the same allocation arena, copying nursery,
deletion barrier, remark and sweep. Neither builds the incoming index or
moves old objects. The former materializes a graph and starts a worker.
The latter visits reachable old objects at polls with a stack of ordinals
and a partial-object cursor. This comparison includes the loss of worker
overlap and any change to the number of cycles. It cannot isolate the
cost of a single edge copy.

Median of the maximum collector pause in each process, in milliseconds.
Smaller is better. Each row has four timed processes per plan.

| Workload | Heap limit | Timber | Grove | Graph only | Live | Adaptive Grove |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Integer vectors with self-links | 1 GiB | 112.7 | 54.1 | 45.9 | 39.8 | 54.1 |
| Repeated aliases and cycles | 1 GiB | 76.6 | 61.7 | 53.8 | 49.8 | 61.8 |
| Rotating lists | 1 GiB | 64.6 | 65.1* | 63.3* | 52.2 | 63.5* |
| CLOS slot mutation | 1 GiB | 126.0 | 134.5 | 106.2 | 103.3 | 135.4 |
| Compile, load and retain sparse strings | 256 MiB | 92.4 | 182.2 | 177.1 | 75.2 | 169.3 |

\* Every graph attempt on the list workload exceeded the node budget.
Those three columns measure the exact paused fallback, with three
refusals and zero completed snapshot marks per process. Live tracing
completed three marks with no fallback. These runs test coverage under
pressure. They cannot establish how fast a published list graph would be.

The [traced data](../../bench/grove-results.csv) include total pauses,
CPU and peak resident memory. The pairs below give **graph only → live**.

| Workload | Wall s | CPU s | Peak MiB | Total paused ms |
| --- | ---: | ---: | ---: | ---: |
| Integer vectors | 2.01 → 1.84 | 2.11 → 1.82 | 325 → 282 | 1,431 → 1,274 |
| Aliases | 1.40 → 1.32 | 1.50 → 1.31 | 218 → 198 | 907 → 844 |
| Lists, fallback comparison | 1.61 → 1.62 | 1.59 → 1.59 | 357 → 357 | 752 → 759 |
| CLOS | 3.80 → 3.51 | 3.60 → 3.33 | 354 → 337 | 2,747 → 2,498 |
| Strings | 1.93 → 1.77 | 1.81 → 1.67 | 362 → 353 | 921 → 746 |

The string workload compiles and loads [leaf-sparse.lisp](../../bench/apps/leaf-sparse.lisp)
in the restored REPL, then promotes 60 batches and verifies the retained
strings. Graph-only marking spent a median **174 ms per process waiting
for its worker** over two marks. On aliases the wait was about 0.03 ms,
yet building the graph took 125 ms against 79 ms for live slices. Worker
join time alone would miss this cost. Peak process RSS includes native
memory, compiler and mapped data outside the managed heap limit.

Shorter maxima do not guarantee responsiveness. The median minimum
fraction of a 100 ms window available outside collector pauses was only
3.9% on integer vectors with live tracing, compared with 4.2% for graph
only. All modes exhausted at least one 50 ms window on CLOS. Timber
also spent less total time paused than live tracing on four workloads.
A [repeat with tracing off](../../bench/grove-untraced.csv) used two
processes per mode. Live tracing retained the CPU and memory advantages
on vectors and CLOS, but CLOS wall time changed order at 3.87 s live
versus 3.77 s graph only. A service latency target needs real request
measurements and repeatable machine conditions.

## Admission, accounting and scheduling

* After allocating and releasing 2.2 million conses the original collector
  completed zero snapshot marks in the next vector workload. The compact
  graph completed six to seven in repeated pressure runs. Vacant positions still
  take scan time and mark space. Only occupied cells need graph nodes.
* Alternating two targets used to require 129.92 MiB of published graph
  capacity. Grouped and alternating layouts both used 7,034,176 bytes
  in the new probe. Those bytes include the node, ordinal and edge array
  capacities. They exclude the worker index, mark set and incoming cards.
  The two-target filter has bounded memory and makes no guarantee about
  a longer repeating pattern.
* The public pause counter matched the sum of nanosecond trace durations
  to within one microsecond. Collection counts exclude standalone slices.
  Root preparation, time to park other mutators and the enclosing poll
  are separate measurements. Adding them all would double count work.
* Adaptive scheduling changed the number of moves and sometimes improved
  the maximum. It showed no consistent latency win. With two processes
  at 128 MiB on aliases, the median maximum was 67.3 ms fixed, 71.6 ms
  adaptive and 54.2 ms live. Neither graph plan needed emergency fallback.
  A 1 µs soft target vetoed every optional move in the pressure test.
  Mandatory work can exceed the target. Keep the policy opt-in.

## Parallel paused work

The [worker probe](../../bench/grove-workers.py) on the final release
image keeps 16,384 independent lists of 128 cells each. One Lisp
mutator forces two warm-up collections followed by ten measured full
collections. Each entry is a median pause in ms. The second series
reverses worker order. The caller counts as one worker.

| GC workers | Ascending run | Descending run |
| ---: | ---: | ---: |
| 1 | 54.6 | 54.5 |
| 2 | 62.1 | 63.3 |
| 4 | 43.3 | 42.7 |
| 8 | 34.9 | 34.5 |

Eight workers reduced the median pause about 36% on this wide heap.
Two workers were slower than serial in both runs. Atomic discovery,
queue operations, thread creation and serial cleanup all cost time.
The probe does not isolate these costs. Use the single-worker default
unless the application's own profiles justify parallelism. A single
long pointer chain exposes much less parallel work.

This measures collector workers during a stop. The first parallel Lisp
transition still disables Grove for that heap. Concurrent marking with
multiple writers would require the publication and rendezvous guarantees
in the [protocol](grove-parallel.md).

## Methods and reproduction

Linux x86-64, Intel Core Ultra 7 255H, release image on a shared host.
The [comparison driver](../../bench/grove.py) checks Lisp results and
runs separate paused-oracle processes before timing. Plans run in
alternating forward and reverse order. The heap cap is a logical limit.
The main comparison used one paused GC worker. Grove's background
marker can use the other CPU. Time includes process startup. The CSVs
contain per-column medians, so fractional cycle counts are possible.
Some trials overlapped builds on this host. Treat small differences as
inconclusive. The comparison predates the final parallel index repair,
shutdown timestamp and standalone program pacing change. These runs use
a single Lisp thread on the restored compiler heap with serial sweep.

From the repository root with GNU time on the path and CPUs adjusted
for the machine, the commands are

```sh
make release
python3 tests/asdf/grove-pressure.py
python3 tests/asdf/grove.py
taskset -c 6,7 python3 bench/grove.py --runs 4 --workloads integers aliases lists clos
taskset -c 6,7 python3 bench/grove.py --runs 4 --heap 256M --workloads strings
taskset -c 6,7 python3 bench/grove.py --runs 2 --heap 128M --workloads aliases
taskset -c 6,7 python3 bench/grove.py --runs 2 --no-trace --plans grove grove-mark grove-live --workloads integers aliases lists clos
taskset -c 0-7 python3 bench/grove-workers.py
EGCL_GC_WORKERS=4 EGCL_GC_VERIFY_PARALLEL=1 cargo test --release --locked --offline --lib heap:: -- --include-ignored
```

The [pressure checks](../../tests/asdf/grove-pressure.py) cover sparse
history, alias order, timing, evacuation veto and the transition to
parallel Lisp. The [native writer test](../../tests/asdf/grove.py) checks
the installed tier in the JIT dump and requires nonzero deletion counts.
The AArch64 heap suite ran under QEMU. Native generated code on physical
AArch64 remains a separate validation step (`eg2-ghh7`). Longer application
and request-latency measurements are tracked in `eg2-mez8`.
