# Grove collector review

> This review describes the original collector. See the [follow-up results](grove-results.md) for the implementation, measurements and updated recommendation.

Review of EGCL at `ce4a93ae1`, December 2026. This is an engineering assessment. The
[collector guide](concurrent-gc.md) describes the modes and earlier experiments.

**Keep Timber as the default. Keep Grove as an opt-in latency experiment.**
Grove buys a clean concurrency boundary by making a second representation of
the old heap. The question for the next iteration is how much work that
boundary saves the Lisp thread. A worker that finishes before the next minor
can still leave most GC work on the critical path. For the project's
[shared-heap threading goal](../../MTGOAL.md), the first priority is the
paused path that parallel Lisp programs actually use.

## What runs where

| Phase | Work and consequence |
| --- | --- |
| Minor and start | Both modes copy young survivors and promote older survivors. Grove starts after a minor, captures roots and nursery edges, and catalogs sealed regions. These initial walks are outside the slice budget. |
| Incremental capture | The heap owner scans old cons positions and old object descriptors, including unreachable data. It copies candidate edges into arrays, filters immediates and repeated slot references, and records incoming sources. A poll budgets 262,144 work units. A large vector can span polls. Allocation, table growth and card processing make the time per unit variable. |
| Publication and mark | Until publication, a snapshot-at-the-beginning (SATB) barrier saves displaced references. The worker receives immutable nodes, edges and extra roots. It builds an address lookup table and traverses reachable nodes. Only this stage overlaps Lisp execution on another CPU. |
| Closing pause | Join, revisit current roots, changes and promotions, finish tracing, sweep, repair indexes and rank regions. The closing minor forwards young objects and can add incoming sources. Grove can then move one sealed 1 MiB region with less than half its bytes live. Only eligible simple vectors and instances up to 512 KiB use that arena. |
| Parallel Lisp | Entering parallel mode drops Grove on that heap, joining any marker and disarming the log. Returning to one mutator restores fast helpers but does not reinstall Grove. The setting in the environment alone cannot tell a benchmark which collector ran. |

Source paths include [capture and worker](https://github.com/atgreen/evergreen/blob/ce4a93ae1cdd3834e399d86db1006f86873abd1d/runtime/src/heap/grove.rs#L247),
[remark and completion](https://github.com/atgreen/evergreen/blob/ce4a93ae1cdd3834e399d86db1006f86873abd1d/runtime/src/heap/grove.rs#L532),
[minor collection](https://github.com/atgreen/evergreen/blob/ce4a93ae1cdd3834e399d86db1006f86873abd1d/runtime/src/heap.rs#L740),
[evacuation](https://github.com/atgreen/evergreen/blob/ce4a93ae1cdd3834e399d86db1006f86873abd1d/runtime/src/heap/grove.rs#L783),
[polls](https://github.com/atgreen/evergreen/blob/ce4a93ae1cdd3834e399d86db1006f86873abd1d/runtime/src/code.rs#L2005) and
[parallel entry and exit](https://github.com/atgreen/evergreen/blob/ce4a93ae1cdd3834e399d86db1006f86873abd1d/runtime/src/code/team.rs#L2457).
The selector supports Linux x86-64 and AArch64. Compiler and program heaps
have [different trigger policies](https://github.com/atgreen/evergreen/blob/ce4a93ae1cdd3834e399d86db1006f86873abd1d/runtime/src/heap/objects.rs#L1995).
Only compiler heaps predict a lead from previous worker timing. The estimate
starts at publication, so it misses the time spent getting there.

### Correctness properties worth preserving

* The worker never follows pointers into changing Lisp storage. Old owner
  ordinals stay stable through capture and mark. Newly promoted conses need
  explicit keys because they can reuse free positions.
* Deletion logging protects the beginning of the snapshot. Card tracking
  protects subsequent rescans and repair. For example, replacing a reference
  with a fixnum still requires saving the old value during capture. Replacing
  it with a different old pointer after publication can require fixing that
  slot if the target moves. Restricting every barrier to old-to-young stores
  would be unsafe. See [native stores](https://github.com/atgreen/evergreen/blob/ce4a93ae1cdd3834e399d86db1006f86873abd1d/compiler/template.lisp#L2390)
  and [runtime stores and CAS](https://github.com/atgreen/evergreen/blob/ce4a93ae1cdd3834e399d86db1006f86873abd1d/runtime/src/heap/objects.rs#L2321).
* A bad snapshot falls back to exact paused tracing. Incomplete incoming
  information vetoes movement while allowing a valid mark to be used.
  Copies are staged before rewriting roots. The [evacuator](https://github.com/atgreen/evergreen/blob/ce4a93ae1cdd3834e399d86db1006f86873abd1d/runtime/src/heap/grove.rs#L860)
  updates weak handles, assigned identity hashes and remembered keys.
  This matters for EQ tables, mapped images and cyclic CLOS data.
* `grove-verify` checks that the paused trace's live old set is a subset
  of Grove's marks. Extra marks may retain garbage for an epoch. It also
  searches for unpatched references while the source mapping still exists.
  These checks share root enumeration and some layout machinery with the
  implementation. They cannot detect every missing root, a wrong hash,
  excessive retention or a fallback that silently bypasses verification.

## Findings

**Snapshot admission depends on heap history.** [Capture::begin](https://github.com/atgreen/evergreen/blob/ce4a93ae1cdd3834e399d86db1006f86873abd1d/runtime/src/heap/grove.rs#L248)
charges 128 bytes for each old cons position and old owner, plus 16 bytes
per retained edge on 64-bit builds, against 256 MiB. At 2,097,152 positions
and owners there is no edge budget left. Just 32 MiB of 16-byte old conses
can reach that limit before counting any other object. [Sweep](https://github.com/atgreen/evergreen/blob/ce4a93ae1cdd3834e399d86db1006f86873abd1d/runtime/src/heap.rs#L686)
puts holes on a free list without shrinking the position array. Two heaps with
the same live Lisp graph can therefore get different collectors indefinitely.
When admission fails, [after_minor](https://github.com/atgreen/evergreen/blob/ce4a93ae1cdd3834e399d86db1006f86873abd1d/runtime/src/heap/grove.rs#L970) calls
the exact sweep without emitting `snapshot_cancelled`. A zero cancellation
count cannot establish coverage. Increasing the cap would also increase
memory risk. It is an estimate, separate from the 32 MiB incoming-entry
allowance, membership maps, spare capacity, card sets and deletion log.

**The public pause counter misses work.** [collect](https://github.com/atgreen/evergreen/blob/ce4a93ae1cdd3834e399d86db1006f86873abd1d/runtime/src/heap.rs#L889)
updates `gc_pause`. [capture_poll](https://github.com/atgreen/evergreen/blob/ce4a93ae1cdd3834e399d86db1006f86873abd1d/runtime/src/heap/grove.rs#L654) times
standalone slices but only prints them. [memory-snapshot](https://github.com/atgreen/evergreen/blob/ce4a93ae1cdd3834e399d86db1006f86873abd1d/lisp/packages.lisp#L28)
therefore underreports cumulative pause time. Count standalone slices once,
including when tracing is off. Slices inside a collection are already timed.
Neither measure includes all safepoint entry, root marshalling or resumption.

**One region bounds copying but leaves repair time open.** Remark walks the cons
bitmap, reclaim revisits conses and owners, and ranking walks surviving
owners. Repair can scan many source cards, sort duplicates, fix young
survivors and rebuild an index suffix. A nearly empty region containing one
popular object may cost more to repair than a denser region. A moved-object
count says little about memory returned to the OS.

**The barrier contract is currently single-writer.** A single shared cursor
works even when fibers switch serially. Simply making its increment atomic
would leave races between reading a displaced value, publishing the log
entry, another writer changing the same slot, and closing the epoch. Even a
per-thread log alone would leave those races. Keep the current safe fallback
while the shared-heap protocol is designed.

## Evidence from this checkout

Linux x86-64, Intel Core Ultra 7 255H, release image, 1 GiB EGCL limit,
CPU affinity 6 and 7. Medians of six alternating process pairs per workload
from [bench/g1.py](../../bench/g1.py). Each workload also passed a separate
verification run. Wall time includes startup. RSS is process peak resident
memory. The last column sums every timed GC pause, including standalone
slices, within a process before taking the median.

| Payload | Mode | Wall s | RSS MiB | Worst pause ms | Total paused ms |
| --- | --- | ---: | ---: | ---: | ---: |
| Integers and self-links | Timber | 1.980 | 263.1 | 111.1 | 1,424 |
| Integers and self-links | Grove | 1.935 | 323.3 | 51.8 | 1,337 |
| Repeated references | Timber | 1.282 | 194.0 | 75.1 | 798 |
| Repeated references | Grove | 1.465 | 221.3 | 61.6 | 987 |

Grove cut the median process maximum by 53% and 18% respectively. On
repeated references that came with 24% more paused time and 14% more
wall time. A small wall-time difference on integers is weak evidence.
These short synthetic runs on a shared host do not establish production
latency. The ordinary collections number only 63 and 25 per Timber process.
Their nearest-rank p99 equals their maximum. Adding hundreds of short slices
changes the population, which can make even p95 look dramatically better.

| Grove medians per process | Integers | Repeated references |
| --- | ---: | ---: |
| Standalone slices | 401 | 104 |
| Longest slice, ms | 3.02 | 2.87 |
| Cumulative snapshot time, ms | 299.25 | 157.06 |
| Join wait, ms | 0.164 | 0.025 |
| Remark, ms | 49.58 | 31.24 |
| Sweep excluding reindex, ms | 80.54 | 50.53 |
| Old evacuation, ms | 25.67 | 17.85 |

The join wait measures how long Lisp waited for the worker. It says nothing
about worker CPU cost. Capture is the largest individually reported Grove
phase here. Ordinary nursery work still accounts for much of elapsed pause
time. Snapshot timers overlap pause timers and omit unpublished work.
Do not add them together.

```sh
make release
cargo test --release --locked --offline --lib heap:: -- --include-ignored
python3 tests/asdf/grove.py
EGCL_HEAP_MAX=1G taskset -c 6,7 python3 bench/g1.py --runs 6
EGCL_HEAP_MAX=1G taskset -c 6,7 python3 bench/g1.py --runs 6 --aliases
```

All 66 heap tests passed, including 11 Grove tests. The native
[CLOS writer test](../../tests/asdf/grove.py) observed 212 deletions in
each mode and 1,352 moves in verification versus 1,351 in normal Grove.
The measurements here exclude AArch64, other operating systems, the full
project suite and production applications.

### Probes beyond the stock benchmark

These are diagnostic observations, with no timing claims across probes.
Use fresh release processes, the same affinity and heap limit, and
`EGCL_GC_TRACE=1`. The Lisp input called `PROGRAM` below is the string
in [bench/g1.py](../../bench/g1.py). All integer pressure calls returned
`(T 7999)`.

**High-water history, one run per size.** Under `EGCL_GC=grove`, run this
prefix, then `PROGRAM`, then `(see-gc)`. Repeat with 2,200,000 instead
of 10,000. Count trace events after the marker.

```lisp
(defparameter *bulk* (make-list 10000 :initial-element 1))
(egcl-ext:gc :full t)
(egcl-ext:gc :full t)
(length *bulk*)
(setf *bulk* nil)
(egcl-ext:gc :full t)
(egcl-ext:gc :full t)
(defun see-gc ()
  (let ((s (egcl-ext:memory-snapshot :histogram t)))
    (list (getf s :old-cons-bytes) (getf s :major-collections)
          (getf s :gc-pause-us))))
(see-gc)
(write-line "PRESSURE" *error-output*)
```

| Prior list length | Live old cons bytes before pressure | Majors during pressure | Completed Grove marks | Reported cancellations |
| ---: | ---: | ---: | ---: | ---: |
| 10,000 | 1,874,000 | 7 | 7 | 0 |
| 2,200,000 | 1,874,000 | 8 | 0 | 0 |

In the control, the public pause counter increased by 1,092,134 µs.
Ordinary traces summed to 1,092,115 µs. Standalone slices added another
257,381 µs, about 19% of the full traced pause time. The difference of
19 µs between the first two numbers is consistent with separate timer reads.

**Worker transition, one run.** Under `grove-verify`, run `PROGRAM`, evaluate
`(egcl-thread:join-thread (egcl-thread:make-thread (lambda () 42)))`,
then repeat `(pressure 8000)`. There were six completed Grove marks before
the worker and no snapshot publications or marks in 63 subsequent pauses.
This is consistent with the permanent fallback in
[abandon_concurrent_marking](https://github.com/atgreen/evergreen/blob/ce4a93ae1cdd3834e399d86db1006f86873abd1d/runtime/src/heap/grove.rs#L595).

**Two targets, different order.** Under `grove-verify`, run this function
once per process with `n = 8000` and run lengths 4096, 1, 1, 4096 in that
order. The arrays have the same size, the same two targets and the same
number of explicit stores. All four runs returned T.

```lisp
(defun locality (n run)
  (let ((keep (make-array 1024 :initial-element nil))
        (a (list 42)) (b (list 43)))
    (dotimes (i n)
      (let ((v (make-array 8192 :initial-element a)))
        (loop for j from run below 8192 by (* 2 run) do
          (dotimes (k run) (setf (svref v (+ j k)) b)))
        (setf (svref keep (mod i 1024)) v)))
    (every (lambda (v) (and (eq (svref v 0) a) (eq (svref v 8191) b)))
           keep)))
```

| Layout | Peak published graph MiB | Completed marks | Cancellations |
| --- | ---: | ---: | ---: |
| Two contiguous runs | 5.93 in both runs | 7 each | 0 each |
| Alternating | 129.92 in both runs | 5 each | 3 each |

[Capture::step](https://github.com/atgreen/evergreen/blob/ce4a93ae1cdd3834e399d86db1006f86873abd1d/runtime/src/heap/grove.rs#L335) remembers only the
previous target for marking. The graph can thus grow about 22-fold here
without adding any distinct targets. Graph bytes count allocated node and
edge capacity only. The loop counts, card distribution and time available
for capture differ. The trace does not identify the cause of cancellation,
so inferring a specific overflow from this experiment would be unjustified.

## What other runtimes suggest

The unit of comparison is an implementation. A language can run on several
VMs, and collectors differ by release and configuration. The survey groups
major language families by runtime and highlights the decision each informs.
It does not compare vendors' pause numbers.

### The closest architectural comparisons

| Runtime | Relevant mechanism | Lesson for EGCL |
| --- | --- | --- |
| Common Lisp, [SBCL mark-region design](https://github.com/sbcl/sbcl/blob/master/doc/internals-notes/mark-region) and [ECL](https://ecl.common-lisp.dev/static/manual/Memory-Management.html) | SBCL's mark-region work tracks reclaimable lines within pages. ECL integrates a conservative Boehm collector. | Study SBCL's line metadata and page reuse for headerless conses. EGCL already has precise moving roots, so giving up precision would surrender an advantage. |
| [Chez Scheme](https://www.scheme.com/csug6/smgmt.html) and [Racket](https://docs.racket-lang.org/reference/garbagecollection.html) | Generation policies separate long-lived data. Racket exposes incremental requests and collection events including code size. | Profile restored images separately. Distinguish genuinely immutable data from writable mapped symbols, literals and caches. Expose heap and native-code changes together. |
| [GHC Haskell](https://well-typed.com/blog/2019/10/nonmoving-gc-merge/) and [OCaml multicore](https://arxiv.org/abs/2004.11663) | GHC offers concurrent nonmoving old collection with copying young collection. Multicore OCaml couples local young allocation with synchronized minor collection and shared major work. | Establish the cost of old marking with evacuation disabled. Use EGCL's existing allocation grants and rendezvous when testing parallel GC work. |
| [Julia](https://docs.julialang.org/en/v1/devdocs/gc/) | Nonmoving generational tracing, sticky marks, per-page metadata and background reclamation of empty pages. | Measure page occupancy and distinguish logical reclamation from releasing physical memory. Sticky marks would need a new invariant for changing edges. |
| [Erlang and Elixir on BEAM](https://www.erlang.org/doc/apps/erts/garbagecollection.html) | Process-local generational copying limits the scope of a pause. Large shared binaries have separate lifetime handling. | Localize allocation and scratch storage where ownership is real. Sharing mutable conses and CLOS instances prevents simply treating EGCL fibers as isolated heaps. |
| [Dart VM](https://github.com/dart-lang/sdk/blob/main/runtime/docs/gc.md) | Precise parallel young scavenging with concurrent old marking and a choice of sweep or compaction. | A particularly close model for separating old marking, movement policy and young parallelism in a native dynamic runtime. |

### Throughput, latency and parallel mutation

| Runtime | Relevant mechanism | Lesson for EGCL |
| --- | --- | --- |
| Java, Kotlin/JVM, Scala and Clojure on [HotSpot G1](https://docs.oracle.com/en/java/javase/26/gctuning/garbage-first-g1-garbage-collector1.html) | SATB, concurrent marking and paused evacuation. Region selection considers connectivity and historical cost. [JDK 26](https://inside.java/2026/06/09/jdk-26-performance-improvements/) separates active and refinement card tables. | Estimate repair time as well as live bytes. Separate writer and scanner ownership before considering concurrent card processing. Grove's worker traces a materialized graph, unlike G1. |
| [OpenJ9 Balanced](https://blog.openj9.org/2021/12/17/copyforwardmark-hybrid-collector/) | Partial collections select subsets of regions and combine copying with marking. | Test whether leaving a costly region in place is preferable under pressure. |
| [Generational ZGC](https://dev.java/learn/jvm/tool/garbage-collection/zgc-deepdive/), [Shenandoah](https://developers.redhat.com/blog/2020/03/09/shenandoah-gc-in-jdk-14-part-2-concurrent-roots-and-class-unloading) and [Android ART](https://source.android.com/docs/core/runtime/improvements) | Different barrier and forwarding protocols let relocation overlap execution. ZGC uses colored pointers and load/store barriers. ART's concurrent copying uses read barriers. | Concurrent movement would affect pointer tags, EQ, CAS, raw addresses at foreign boundaries, both native tiers and image restore. Treat that as a separate architecture decision. |
| C#, F# and Visual Basic on [.NET](https://learn.microsoft.com/en-us/dotnet/standard/garbage-collection/background-gc) | Young collections continue during background generation 2 collection. [Large objects](https://learn.microsoft.com/en-us/dotnet/standard/garbage-collection/large-object-heap) have different compaction economics. | Measure interference with minors and count large-object fragmentation separately from the small region arena. |
| [Go](https://go.dev/doc/gc-guide) | Concurrent nonmoving mark-sweep, a [hybrid write barrier](https://go.dev/src/runtime/mbarrier.go), pacing and a soft memory limit. [Green Tea](https://go.dev/blog/greenteagc), enabled by default in [Go 1.26](https://go.dev/blog/go1.26), groups scan work by page. | Batch cons work by address range and compare locality with hashed pointer chasing. Couple pacing to allocation rate, scan cost and remaining memory. Go's barrier relies on its own stack invariants. |
| [Kotlin/Native](https://kotlinlang.org/docs/native-memory-manager.html) | Concurrent mark-sweep with parallel mark participation on a shared heap. | Measure pause work parallelism separately from concurrency with the mutator. |

### Dynamic languages and ownership boundaries

| Runtime | Relevant mechanism | Lesson for EGCL |
| --- | --- | --- |
| JavaScript and TypeScript on [V8](https://v8.dev/blog/concurrent-marking), [SpiderMonkey](https://github.com/mozilla-firefox/firefox/blob/main/js/src/doc/gc.md) and [JavaScriptCore](https://webkit.org/blog/7122/) | V8 documents memory ordering and layout changes during concurrent marking. SpiderMonkey documents incremental barriers and the cost of compaction. WebKit's Riptide moved tracing off the application thread. | Audit every generated store and layout transition. A direct concurrent reader needs a proof for changing headers and storage lifetime as well as pointer stores. |
| [CPython](https://docs.python.org/3/library/gc.html), [free-threaded CPython](https://peps.python.org/pep-0703/) and [PyPy](https://doc.pypy.org/gc_info.html) | Reference counts plus cyclic tracing, with biased and deferred counts in the free-threading design. PyPy's incremental major collector exposes step behavior. | Root publication, synchronization and residual long pauses still matter under different lifetime strategies. Measure both normal steps and emergency completion. |
| [CRuby](https://docs.ruby-lang.org/en/master/GC.html) and [Lua 5.4](https://www.lua.org/manual/5.4/manual.html#2.5) | Ruby exposes forced incremental finishes, major causes and compaction statistics. Lua offers incremental and generational modes with pacing controls. | Publish the reason a cycle finished synchronously. Give tuning knobs meaning in work, memory and time before exposing them. |
| [R](https://cran.r-project.org/doc/manuals/r-devel/R-ints.html) | Generational collection and strict write-barrier checking around native access. | Add diagnostic checks at native and foreign mutation boundaries, where a skipped barrier is hard to reproduce. |
| [PHP](https://www.php.net/gc.collecting-cycles), [Perl](https://perldoc.perl.org/perlref), [Swift](https://docs.swift.org/latest/documentation/the-swift-programming-language/automaticreferencecounting/) and [Objective-C](https://developer.apple.com/library/archive/documentation/General/Conceptual/DevPedia-CocoaCore/ObjectOwnership.html) | PHP supplements reference counts with cycle finding. Perl and ARC systems use weak or non-owning edges to break cycles. | Useful comparisons for foreign handles and resource lifetimes. Ordinary Lisp programs expect transparent collection of arbitrary cycles. Preserve that property. |
| [D](https://dlang.org/library/core/memory.html) and [Unity's managed runtime](https://docs.unity3d.com/2023.1/Documentation/Manual/performance-incremental-garbage-collection.html) | D documents conservative collection and thread registration. Unity describes incremental collection and the cost of repeated changes. | Keep foreign threads registered, bound rescanning debt and test write-heavy workloads that can defeat incremental progress. |

## Papers that change the design decision

| Work | How to use it here |
| --- | --- |
| Yuasa, [Real-time garbage collection on general-purpose machines](https://www.sciencedirect.com/science/article/pii/016412129090084Y) (1990), and Detlefs et al., [Garbage-First Garbage Collection](https://www.cs.williams.edu/~dbarowy/cs334s18/assets/p37-detlefs.pdf) (2004) | Separate the SATB liveness argument from the pause scheduling policy. Grove has a deletion log and selective evacuation. A time model for deciding how much work fits in a pause is still missing. |
| Cheng and Blelloch, [A Parallel, Real-Time Garbage Collector](https://www.cs.purdue.edu/homes/hosking/690M/p125-cheng.pdf) (2001) | Measure minimum mutator utilization over sliding windows. A series of small polls can consume most of a user's response budget even if each poll is fast. |
| Blackburn and McKinley, [Immix](https://www.mmtk.io/assets/pubs/immix-pldi-2008.pdf) (2008) | Reclaim at a finer granularity than a block and copy selectively. Compare an occupancy bitmap per group of conses with the current full traversal of vacant positions. |
| [Retrofitting Parallelism onto OCaml](https://arxiv.org/abs/2004.11663) (2020) | Study the trade between minor-collection synchronization and barriers on ordinary execution. Include single-thread regression tests for every change to EGCL's native fast paths. |
| [Distilling the Real Cost of Production Garbage Collectors](https://arxiv.org/abs/2112.07880) (2022) and [Optimal Heap Limits for Reducing Browser Memory Use](https://dl.acm.org/doi/10.1145/3563323) (2022) | Measure CPU, wall time and space together. Vary memory headroom and use allocation and collection rates in pacing. The [ISMM 2026 evaluation talk](https://conf.researchr.org/details/ismm-2026/ismm-2026-papers/11/How-should-we-evaluate-garbage-collectors-) also cautions against drawing conclusions from one fixed heap size. |
| [LXR](https://arxiv.org/abs/2210.17175) (2022) and [Mark–Scavenge](https://uu.diva-portal.org/smash/get/diva2%3A1927897/FULLTEXT01.pdf) (2024) | LXR combines reference counting with tracing and selective movement. Mark–Scavenge defers relocation to avoid copying objects that die soon. For Grove, measure how many moved bytes survive the next epoch before increasing evacuation volume. |
| [Reconsidering Garbage Collection in Julia](https://www.steveblackburn.org/pubs/papers/julia-ismm-2025.pdf) and [Reworking Memory Management in CRuby](https://conf.researchr.org/details/ismm-2025/ismm-2025-papers/8/Reworking-Memory-Management-in-CRuby-A-Practitioner-Report) (ISMM 2025) | The integration work covers generated barriers, object representation, movement and runtime interfaces. Use those as review criteria for an EGCL experiment, especially for permanent image objects and native extensions. |

## Recommended development sequence

### 1. Make the measurements trustworthy

Give each heap and epoch an identifier. Record requested and effective mode,
admission outcome, bytes by metadata category, slots visited, distinct
targets sampled, log high-water mark, dirty sources, promotion debt,
worker CPU and elapsed time. Distinguish graph refusal, log saturation,
deferral limit, forced collection, worker failure, evacuation veto and
parallel entry. Reconcile starts with completions, in-flight work and
fallbacks. Make `:gc-pause-us` agree with ordinary plus standalone timing
within timer noise, including with tracing off. Track collection counts
separately from slice counts.

Combine [existing safepoint synchronization timing](https://github.com/atgreen/evergreen/blob/ce4a93ae1cdd3834e399d86db1006f86873abd1d/runtime/src/code/team.rs#L636)
with root capture, collector work and return to Lisp. Record timestamps so
that the least fraction of time available to Lisp in any 10, 50 and 100 ms
window can be computed. Report this alongside latency percentiles, maximum,
process CPU, throughput, RSS, bytes released and fallback frequency.

### 2. Run two small experiments before changing the architecture

**Conses.** Track nonempty chunks and enumerate occupied bits. Store compact
snapshot nodes for occupied conses only. Retain a mapping to the original
ordinal for result bits, including mapped conses. Test a promotion reusing
a hole before and after the scan cursor passes it. Keep the promotion list
and a valid mark bit for every position. A first prototype can keep the
existing full-size result bitmap. Re-run the two list histories until the
sparse heap admits an epoch under the same cap and passes verification.

**Slot owners.** Compare the current previous-target filter with a tiny
recent-target cache local to each owner and slice. Suppress only an exact
match. A collision may trigger extra work but must never hide an edge.
Record incoming source cards independently, even for a target already
queued for marking. Require the alternating case to approach the grouped
graph size. Test a vector of distinct pointers, a cross-card cycle and a
dead owner followed by a live owner pointing to the same target. Reject
the optimization if lookup overhead dominates realistic workloads.

### 3. Decide whether the snapshot pays for itself

Compare Timber, current Grove, Grove without incoming indexing or old
evacuation, and an experimental **incremental live trace on the heap owner**.
For the latter, drain an explicit worklist at polls, retain the deletion
barrier through marking, and defer old movement. Use stable old keys, seed
from roots and nursery edges, account for promotions and intervening minors,
and finish with a verified remark. Never carry a borrow into movable storage
across a poll. Start without evacuation because a live-only trace changes
how incoming sources are discovered. Include an exact fallback on overflow.

This control asks whether avoiding a second graph and visits to dead owners
is worth giving up overlap. If the worker still wins, try dense identifiers
and locality-aware work queues. If closing sweep dominates, test chunked or
parallel paused sweep with explicit ownership of free lists, cards and
identity shards. If movement dominates, rank candidates by predicted net
bytes released per microsecond of copying, source repair and reindexing.
Allow zero moves when the pause has no room. Estimate lead from promotion
rate times observed capture-through-worker duration, with hard headroom for
survivors and metadata. Validate the prediction against actual fallback
rates before making it adaptive.

### 4. Treat shared-heap support as a separate correctness milestone

Start with the existing paused collector and measure synchronization,
root scanning, copying, marking and sweep at 1, 2, 4 and 8 mutators. A
parallel paused marker is a useful first experiment if tracing dominates.
It can share read-only heap access while the world is stopped. Use
partitioned or atomic discovery bits and a termination protocol. Keep
forwarding serial until duplicate-copy publication is proven safe.

For a future concurrent Grove, specify the epoch transition at a rendezvous,
mutator-local deletion buffers, publication ordering, card ownership,
successful and failed CAS, thread exit, parked fiber roots, foreign calls
and overflow. Capturing graph slices while other threads mutate ordinary
slots would violate today's ownership assumptions. Either stop all writers
for each slice and measure that cost, or design a synchronized read and
lifetime protocol. Test worker entry during both capture and marking, and
exercise T1, T2, mapped data, weak handles, identity, forced GC and saved
images on x86-64 and real AArch64. Retain the paused oracle throughout.

**Decision rule.** Run long enough to observe repeated old cycles on a
compiler or ASDF rebuild, restored-image service with request latency,
cons-heavy symbolic workload, mutable CLOS or hash-table workload and a
parallel allocation workload. Sweep heap limits and repeat with tracing
disabled. Count a workload with no completed Grove epochs as a coverage
result. Advance a mode only when it meets an agreed application latency
target within explicit CPU and memory budgets, with correct results and
visible fallback behavior. Until then, Timber remains the release baseline.

The review is tracked in `eg2-i5ae`. Related work is recorded in
`eg2-wab9` (pause accounting), `eg2-eugu` (admission), `eg2-d7ow` (duplicate
edges), `eg2-uh7m` (experiments) and `eg2-o1be` (parallel transitions).
