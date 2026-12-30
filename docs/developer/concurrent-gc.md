# Timber and Grove garbage collection

Timber is the default. It pauses Lisp for old-generation tracing.
Grove is experimental on Linux x86-64 and AArch64.
Build with `make release` and select a mode at process startup.

```sh
EGCL_GC=timber target/release/egcl
EGCL_GC=grove target/release/egcl
EGCL_GC=grove-verify EGCL_GC_TRACE=1 target/release/egcl
python3 tests/asdf/grove.py
python3 bench/g1.py
```

The legacy selectors `g1` and `g1-verify` remain aliases for `grove` and
`grove-verify`. Concurrent trace lines now start with `grove`.

The two selectors above run an old-generation marker on a separate OS
thread while Lisp executes. The verify mode also traces the current roots
with the paused collector and asserts that no reachable old object is missing
before sweeping. It also checks every live slot for stale forwarding keys
before releasing an evacuated region. Expect extra pauses in this mode.
Other platforms use Timber.

### Experimental controls

| Environment | Behavior |
| --- | --- |
| `EGCL_GC=grove-mark` | Capture and trace the graph on the usual worker, omitting the incoming index and old evacuation. |
| `EGCL_GC=grove-live` | Incrementally trace reachable old objects directly at polls on the Lisp thread. No graph, marker thread, incoming index or old evacuation. |
| `EGCL_GROVE_POLICY=adaptive` | Use observed promotion rate, capture and worker duration, heap headroom and measured evacuation costs. The original policy remains the control. |
| `EGCL_GROVE_PAUSE_US=50000` | Under adaptive scheduling, skip an optional move if it is expected to take the collection to 50 ms or more. The first move has no cost sample. Mandatory work can exceed this soft target. |
| `EGCL_GC_WORKERS=4` | Use up to four participants including the caller for large exact paused marks and eligible sweep phases. The default is one and the maximum is 16. |
| `EGCL_GC_VERIFY_PARALLEL=1` | Compare each parallel mark and required survivor reserve against the serial traversal before reclaiming. |

Append `-verify` to either experimental selector for the same paused
liveness check. All variants use the ordinary copying nursery and precise
root machinery. Running parallel Lisp mutators permanently switches the
affected heap to paused collection. GC workers are separate from Lisp
mutators. Selection happens at heap construction or restore.

### How one image supports both collectors

The runtime selects a collector when creating or restoring a heap.
Changing the environment later does not convert an active heap. T1 and
T2 use the same tagged stores for either collector. Native x86-64 stores
load the deletion log through `[R15 + 424]`. On AArch64 the promoted
CLOS writer loads it through `[X28 + 424]`. General tagged vector and
structure writes on AArch64 use the runtime barrier. Direct fixnum
structure stores check that the displaced value is also a fixnum.
Timber leaves the log cursor at zero, which skips logging.
Grove enables logging during graph capture or direct live tracing. Both collectors
still mark cards for new old-to-young references. The execution context
supplies the log address, so native FASLs and saved images do not need
collector-specific machine code.

Like [HotSpot G1](https://docs.oracle.com/en/java/javase/26/gctuning/garbage-first-g1-garbage-collector1.html),
EGCL uses snapshot-at-the-beginning marking and moves selected old objects
during pauses. EGCL splits graph capture across safepoints and traces
the published graph on a worker. Only one Lisp mutator runs per heap
while Grove is active.

## What happens during a cycle

```text
Lisp     minor -- run -- slice -- run -- slice -- run -- minor -- run -- remark
           |                               |                               |
         roots + arm log                 disarm + publish             sweep + move
           |------- save deletions --------|                               |
worker                                     +------ trace graph ----------> join
```

**Initial pause.** Capture precise roots and all references in nursery
survivors after a minor collection. Freeze the old cons and owner counts
and catalog sealed regions. Arm the heap's bounded deletion log before
resuming Lisp. Root capture, nursery scanning and the membership catalog
still run during this pause.

**Incremental capture.** The heap owner scans up to 262,144 units of
old data per slice. Each cons position costs two units, each headered object one
plus the number of tagged fields scanned. A vector can span slices.
Only integer cursors and owned data survive a poll. Objects already in
the old generation retain their addresses until the epoch finishes.
Intervening minors can append promotions. Incoming cards are recorded
as the corresponding fields are visited.

An occupied cons contributes one graph node with a separate ordinal
used to set the original mark bit. Empty positions consume no nodes.
A bitmap excludes later promotions into unscanned holes. Remark still
traces those promotions. Two recent targets per slot scan suppress
duplicate edges, including alternating aliases. Card recording precedes
this filter. A cache hit cannot suppress a required incoming card.

**Deletion barrier.** Suppose the scan has yet to reach V when Lisp
executes `(setf (svref v 0) 42)`.

```text
initial heap       root --> V[0] --> A --> B
after the store    root --> V[0] --> 42
deletion log                         A --> B
```

Both native tiers save the displaced reference before writing 42.
Rust helpers protect old conses, symbols and tagged fields the same way.
This includes mapped owners. The card barrier for new edges remains
separate. Raw numbers, characters in strings and padding are untraced.
A heap has one active writer, so fibers and threads sharing that heap
also share the cursor. Parallel mutators would require a different
publication protocol.

At the last slice, disarm logging and append the displaced words as
extra roots. The worker owns this graph and treats addresses as opaque
keys. It never reads mutable Lisp storage. This can retain floating
garbage for one epoch. A saturated 65,536-word log, a failed publication
or an unfinished scan at the nursery deferral limit forces an exact
paused trace before reclamation. A forced full collection also cancels
capture. The graph budget estimates 128 bytes per node and twice the
edge payload for vector capacity, plus the ordinal array, reuse bitmap
and high-water result bits, with a 256 MiB estimate limit. Incoming lists,
the log and other runtime storage are additional.

**While marking.** The compiler heap estimates how many bytes it can
allocate during the previous mark duration and starts up to half a
promotion budget early. It can defer joining a busy worker for up to four
nursery pauses while below budget. The first busy-worker pause permits
up to one nursery of extra promotion debt. Ordinary program heaps join at the next
collection. Old addresses and owner ordinals remain stable. Preserve
dirty card identities across intervening minors, remember new cons keys
including reused slots, and retain all appended old owners. The existing
[card index](representation.md#native-card-scanning) translates physical
marks from generated code. Helpers remember old writes during the epoch.

**Final pause.** Join the worker, revisit roots, promotions and changed
fields, then drain the mark worklist. Check the optional oracle. Sweep
dead old objects and maintain identity hashes. Owner ordinals before
the first deletion are stable. Preserve their card entries and rebuild
the suffix, including every remaining alias of a pending physical mark.
A sweep with no dead owners leaves both indexes intact.
Forced full collections and cons reserve pressure discard the worker result
and use the exact paused trace. Snapshot budget, reservation, thread startup
or worker failure also select paused tracing. An outstanding worker joins
on heap destruction. Saved images contain no thread or graph state.
The prototype follows the existing collector's strong-slot semantics.
Existing weak handles follow moves and are pruned on reclamation. These
modes add no general weak table or finalizer semantics.

**Mixed evacuation.** Promoted simple vectors and ordinary instances up to
512 KiB share 1 MiB anonymous mappings. A full mapping seals when the next
object will not fit. Empty sealed mappings disappear when their last owner
drops. Choose at most one sealed region below half occupancy. The fixed
policy prefers the fewest live bytes. Mapped image objects, large objects, old conses and other
layouts remain outside this evacuation policy.

### Graph-free tracing and adaptive scheduling

[Live tracing](../../runtime/src/heap/grove/live.rs) starts from roots and
outgoing nursery edges at a minor boundary. A discovery claims an old cons
position or indexed owner before pushing its ordinal. The only unfinished
object retained at a poll is an owner ordinal and the next tagged field
index. Old descriptors remain append-only. No borrow into the nursery
survives the poll. Each slice consumes displaced references from the
previous interval and rearms an empty log before resuming Lisp. Overflow
or failed reservation invalidates the entire attempt. Once the stack and
partial scan are empty, the deletion log is disarmed. Dirty cards,
promotions, roots and newly appended owners are still handled at remark.
An explicit full collection supersedes even a finished result.

The [adaptive policy](../../runtime/src/heap/grove/policy.rs) measures
promotions per unit of wall time since the previous sweep. It projects
that rate across the wall time to finish capture plus worker time, or
the duration of the complete live trace. It smooths the lead, caps it at
half the promotion budget and advances the trigger under tight limits to
reserve a nursery. Compiler and program heaps use their own nursery sizes. Logical heap
headroom excludes native metadata and is separate from process RSS.

Rank moves by recoverable capacity divided by expected time. Before
the first sample, charge copied bytes, a card per incoming entry and a
cache line per owner needing reindexing. Then smooth measured time per
byte, per source entry and per owner in the suffix. Refresh the cost
after the closing minor. Veto a move that exceeds the remaining budget
or lacks copy headroom. Neither forecast overrides the exact-trace
fallback or incoming-index checks.

### Parallel work during a stop

[Paused workers](../../runtime/src/heap/paused.rs) share immutable heap
views only after the mutators have stopped. They claim conses and old
owners using atomic flags and share additional roots in packets. Other
objects use sharded discovery sets. An empty queue terminates only when
no worker owns a packet. Thread creation failure leaves the work with the
remaining workers. The running collector joins all workers before sweep.

For at least 32,768 positions, cons sweep partitions on card boundaries
and concatenates free lists in address order. Headered heaps with at
least 32,768 owners compact surviving descriptors within independent
chunks, then merge the chunks in allocation order. Hash cleanup,
destruction, index repair and young forwarding remain serial. The mark
threshold counts old positions, old owners and young conses together.
Small heaps use the serial paths. See the [multi-mutator protocol](grove-parallel.md)
for what would be required to keep Grove enabled during parallel Lisp.

### Incoming references

At the start of each epoch, record the members of every sealed region.
Regions sealed later wait for the next epoch. While incrementally capturing the graph,
record each old source that points to a member. For a cons, keep its
tagged address. For a slot object, keep its tagged address and the
header-relative 512-byte card number. A run of equal pointers can be
one edge for marking but needs an entry for every card it spans.

For example, if the first and last slots of a 1,024-element vector point
into region R, moving R requires checking just the two affected cards
in that vector. A write to a middle slot during the epoch can add a
third card. Physical card collisions can produce extra candidates.

Each intervening nursery collection and the closing minor record pointers
while scanning promoted objects and changed cards. Remark also records
changed conses before sweep resets their card bytes. Old source keys
survive changes to owner ordinals. They are looked up in the heap, never
dereferenced directly. A stale entry can cause extra scanning. A missing
entry could lose a live pointer, so a failed reservation or exhaustion
of the 32 MiB logical entry budget cancels old evacuation for this cycle.
The membership maps and spare vector capacity are additional memory.

Stage all destinations before changing any source. Abandon the move if
staging fails. Forward roots, young survivors and the selected region's
deduplicated incoming sources, including its own internal cycles. The
old address index still locates moved owners until all slots have been
repaired. Update hashes and remembered owner keys, then repair indexes
from the first moved owner before releasing source storage. Only verify
mode walks the entire heap to check the repair. Drop the incoming index
at epoch end. Saved images contain no region addresses from the index.

## Measurement

Defining `EGCL_GC_TRACE` prints collector pause durations in microseconds
to stderr in every mode. These exclude entry to the safepoint and root
marshalling. Grove also reports graph capacity, worker elapsed time, join
wait, remark, verifier, sweep, owner and card reindexing, candidate
ranking and evacuation. The `incoming_cards` count includes exact cons
sources and logical slot cards visited during repair.
Worker elapsed time overlaps Lisp. Standalone capture polls report `satb_slice=1`.
The benchmark counts them in total pause time and all-pause percentiles,
and reports an ordinary-collection p99 without them. Snapshot time is
cumulative across slices. The combined `remark_sweep_us` includes verification when enabled. The separate
`sweep_us` excludes `reindex_us` and includes destruction of dead storage.

The public `:gc-pause-us` counter includes standalone slices, failed
promotion preflights and shutting down Grove on parallel entry. The
`:collections` counter counts completed collections. A slice nested in a
collection is charged once. `start_us` and `duration_ns` describe ordinary
collections, standalone polls and shutdown on a process-relative timeline. The
separate `grove_shutdown=1` line includes joining a discarded worker.
`prepare_us` and `poll_us` measure native root preparation and the enclosing
collection poll respectively. These timings overlap. Use
`EGCL_SAFEPOINT_TRACE=1` to see time waiting for other Lisp threads.

Each Grove event identifies its heap and epoch. Treat a forced major
without an active epoch as a paused collection, even when no snapshot was
cancelled. Read `event=fallback` for the reason. A simultaneous capture
or worker failure is reported as `capture_failure` or `worker_failure`.

| Reasons | Interpretation |
| --- | --- |
| `explicit_full`, `heap_limit`, `cons_reserve` | A full trace was required independently of epoch progress. |
| `node_budget`, `seed_budget`, `edge_budget`, `deletion_budget` | Snapshot admission, seeding, scanning or publication exceeded the estimate. |
| `graph_reserve`, `live_reserve`, `log_full`, `slice_deadline` | Storage was unavailable, the log saturated or the slice deferral limit was reached. |
| `worker_spawn`, `worker_reserve`, `worker_panic` | The marker could not start or failed to return a result. |

`event=no_move` identifies a veto or absent candidate after marking. It
does not imply an exact fallback. `event=disabled` records parallel entry.
`event=discard` records an unfinished epoch when the collector is dropped.
Unsupported platforms and unknown selectors report the effective Timber
mode when tracing is enabled.

Run [the comparison](../../bench/grove.py) to compare the two controls with
Timber, ordinary Grove and adaptive Grove. It verifies each experimental
mode separately, reverses process order on alternating trials and rejects
runs without completed marks except for the pure list admission test.
That test also accepts a graph plan if every start hit `node_budget`.
See the [results and interpretation](grove-results.md). `mmu50` and `mmu100` report the minimum
fraction of a sliding 50 or 100 ms window outside traced collector pauses
on a single Lisp heap. They do not include safepoint rendezvous or the
surrounding poll. Repeat with `--no-trace` for process timing without the
trace stream. The separate verification processes always use tracing.

```sh
taskset -c 6,7 python3 bench/grove.py --runs 4
taskset -c 6,7 python3 bench/grove.py --runs 4 --no-trace
EGCL_GC_WORKERS=4 EGCL_GC_VERIFY_PARALLEL=1 cargo test --release --offline --lib heap::
```

### Earlier two-collector measurements

The [pressure probe](../../bench/g1.py) rotates 8,000 self-referencing vectors
through 1,024 live slots, checks the final cycle and payload, and requires
actual evacuation. It uses GNU time for process peak RSS, runs verification
once, then alternates the collectors and reports medians of four runs.

Two runs of `taskset -c 6,7 python3 bench/g1.py` on Linux x86-64 produced
the following within-run medians. Each process recorded 63 pauses, so the
nearest-rank p99 is also the maximum.

| Mode | Seconds | Peak MiB | p50 ms | p95 ms | Max ms |
|---|---:|---:|---:|---:|---:|
| Timber | 1.170 | 212.8 | 5.77 | 69.57 | 72.38 |
| Grove | 1.106 | 248.7 | 8.12 | 48.08 | 50.07 |
| Timber repeat | 1.165 | 212.9 | 5.54 | 69.19 | 71.15 |
| Grove repeat | 1.109 | 248.9 | 8.17 | 48.02 | 49.18 |

Grove completed seven epochs and moved 999 old objects per process. The
largest snapshot graph used 5.16 MiB excluding worker tables. Limiting
forwarding lookups to addresses inside the selected region matters for
this fixnum-heavy payload. This is a narrow workload. Both runs show
higher median pauses and RSS despite lower maximum pauses. Building and
loading Babel passed the UTF-8 round trip but triggered no old cycle.

### Measuring final remark (eg2-o3ip)

Snapshot capture and final remark both skip immediate values and keep
one copy of consecutive references to the same object within each slot
scan. The filter starts fresh for every owner. A reference from a live
object must survive even if a dead object has the same last field.
For example, a vector created
with `(make-array 4096 :initial-element pair)` has 4,096 edges to the
same pair. Tracing it once reaches every object reachable through those
edges. The verifier still follows every tagged field without these filters.

Use a baseline built with the same phase probes. The benchmark alternates
execution order across pairs and reports the median per-process sum for
each phase. The verification run is separate from timed comparisons.
The aliases variant uses 6,144 vectors of 4,096 elements and checks
the contents and cycles of all 512 retained vectors. Only Grove emits the
phase counters. Missing counters contribute zero to the report.

```sh
taskset -c 6,7 python3 bench/g1.py --baseline "$BASELINE" --runs 6
taskset -c 6,7 python3 bench/g1.py --baseline "$BASELINE" --runs 6 --aliases
```

Linux x86-64 medians over six alternating pairs against b6971025e with
phase instrumentation. Each row sums phase times within one process
before taking medians. Max is the median of per-process maximum pauses.

| Payload | Build | Remark ms | Sweep ms | Reindex ms | Rank ms | p50 ms | Max ms | Wall s | RSS MiB |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Integers | Baseline | 130.8 | 40.3 | 5.7 | 0.18 | 7.0 | 48.2 | 1.023 | 246.7 |
| Integers | Filtered | 24.0 | 35.3 | 5.5 | 0.22 | 7.2 | 32.0 | 0.950 | 248.8 |
| Aliases | Baseline | 50.9 | 25.4 | 2.2 | 0.09 | 14.3 | 72.7 | 0.946 | 198.5 |
| Aliases | Filtered | 34.3 | 19.6 | 1.2 | 0.10 | 14.5 | 42.5 | 0.695 | 151.2 |

The alias graph peaked at 3.16 MiB versus 65.16 MiB and cumulative
marker wait fell from 149 to 49 ms. The builds had equal epoch counts
(seven for integers, five for aliases) but different region occupancy.
Median old objects moved changed from 16 to 999 for integers and 1,925
to 729 for aliases. These are end-to-end comparisons on synthetic
payloads. They do not isolate the contribution of index maintenance.

### Indexed repair (eg2-ryei)

The same commands above compared the released #1153 binary with indexed
repair on Linux x86-64. Two sets of six alternating pairs gave these
medians, with workload order reversed for the second set. Snapshot and
evacuation are cumulative milliseconds per process. Max is the largest
single GC pause in each process, in milliseconds. Wall includes startup.

| Payload | Build | Snapshot ms | Evacuation ms | Max ms | Wall s |
|---|---|---:|---:|---:|---:|
| Integers | #1153 | 84.8 / 107.6 | 68.0 / 72.1 | 30.2 / 37.8 | 0.942 / 1.060 |
| Integers | Indexed | 102.8 / 108.1 | 11.9 / 14.0 | 26.5 / 29.5 | 0.916 / 0.988 |
| Aliases | #1153 | 36.9 / 38.7 | 25.6 / 26.2 | 39.7 / 41.0 | 0.676 / 0.694 |
| Aliases | Indexed | 66.3 / 66.6 | 13.2 / 12.9 | 34.1 / 34.4 | 0.687 / 0.695 |

Both builds had the same median epoch and movement counts within each
workload. The shorter evacuation pauses came at a cost during snapshot
capture, especially on aliases. End-to-end time for aliases was flat to
slightly slower. These are synthetic workloads, with visible run-to-run
variation. The default collector still uses the original paused trace.

### Incremental snapshot publication (eg2-52i7)

Two sets of six alternating pairs on Linux x86-64, CPUs 6 and 7, used
the commands above with the #1154 release as baseline. The second set
reversed workload order. Each value is a median within its set. The
ordinary p99 excludes standalone slices and equals the maximum in these
short processes. All-pause p99 includes the extra slices. Compare both,
since more short pauses can lower the all-pause percentile by themselves.

| Payload | Build | Ordinary p99 ms | All-pause p99 ms | Total paused ms | Wall s | Peak MiB |
|---|---|---:|---:|---:|---:|---:|
| Integers | #1154 | 28.9 / 28.8 | 28.9 / 28.8 | 732 / 710 | 0.995 / 0.966 | 246.6 / 246.7 |
| Integers | Incremental | 24.8 / 24.6 | 21.2 / 20.3 | 709 / 704 | 0.969 / 0.968 | 251.0 / 250.7 |
| Aliases | #1154 | 38.4 / 34.4 | 38.4 / 34.4 | 486 / 478 | 0.696 / 0.680 | 148.5 / 148.4 |
| Aliases | Incremental | 27.9 / 28.0 | 27.3 / 27.2 | 427 / 421 | 0.629 / 0.626 | 167.4 / 168.0 |

Integers had 63 ordinary pauses and 385 additional slices. Aliases had
24 ordinary pauses and 93 additional slices. The median maximum slice
was 0.50–0.53 ms and 0.70–0.73 ms respectively. Neither workload
cancelled an epoch. Alias worker waits fell from 42–44 ms to under
0.1 ms per process. The later join retained more memory. Alias epochs
fell from five to four and old moves from 1,925 to 1,043. Integer epochs
stayed at seven but old moves increased from 16 to 745. These results
combine capture and scheduling changes.

A separate six-pair check with the default collector measured 1.106
versus 1.125 s for integers and 0.562 versus 0.568 s for aliases. Native
stores check the cursor even while disarmed. A single comparison does
not isolate this overhead from code layout or run-to-run variation.
