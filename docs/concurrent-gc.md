# Experimental G1-style collection on Linux x86-64

The default collector still pauses Lisp for old-generation tracing.
Build with `make release` and select a mode at process startup.

```sh
EGCL_GC=g1 target/release/egcl
EGCL_GC=g1-verify EGCL_GC_TRACE=1 target/release/egcl
python3 bench/g1.py
```

Both experimental modes run an old-generation marker on a separate OS
thread while Lisp executes. The verify mode also traces the current roots
with the paused collector and asserts that no reachable old object is missing
before sweeping. Expect extra pauses in this mode. Other platforms use the
default collector. The modes share the native ABI and saved image format.

Like [HotSpot G1](https://docs.oracle.com/en/java/javase/26/gctuning/garbage-first-g1-garbage-collector1.html),
EGCL uses snapshot-at-the-beginning marking and moves selected old objects
during pauses. EGCL currently pays for an eager snapshot and scans the heap
to repair references. It has no pause target. The existing restriction to
one executing Lisp mutator per heap still applies.

## What happens during a cycle

```text
Lisp      -- pause -- run -- nursery pause -- run -- pause -------- run
             |                                       |
             copy graph                              remark + sweep
             |                                       minor + optional move
worker       +------ trace immutable graph ---------> join
```

**Initial pause.** After a minor collection the live nursery consists of
survivors. Capture the precise root words and all survivor references as
seeds. For every occupied old cons and old object, including mapped data,
copy potential references into a flat adjacency table. Scan only the tagged
part of mixed objects. The worker treats addresses as opaque integer keys.
It owns its graph and cannot race Lisp or Rust by reading mutable slots.

For example, suppose Lisp executes `(setf (svref v 0) 42)` before the
worker reaches V.

```text
frozen graph        root --> V[0] --> A --> B
live heap           root --> V[0] --> 42
```

The worker can still reach A and B. They may survive one extra cycle.
This covers even stores of immediates without a deletion barrier. Capturing
every edge up front costs time proportional to the heap during a pause.
The snapshot budget estimates 128 bytes per node including worker tables
and twice the edge payload for vector capacity, with a 256 MiB limit.
This estimate is not a process memory limit.

**While marking.** The compiler heap estimates how many bytes it can
allocate during the previous mark duration and starts up to half a
promotion budget early. It can defer joining a busy worker for up to four
nursery pauses while below budget. Ordinary program heaps join at the next
collection. Old addresses and owner ordinals remain stable. Preserve
dirty card identities across intervening minors, remember new cons keys
including reused slots, and retain all appended old owners. The existing
[card index](representation.md#native-card-scanning) translates physical
marks from generated code. Helpers remember old writes during the epoch.

**Final pause.** Join the worker, revisit roots, promotions and changed
fields, then drain the mark worklist. Check the optional oracle. Sweep
dead old objects, maintain identity hashes and rebuild the card index.
Forced full collections and cons reserve pressure discard the worker result
and use the exact paused trace. Snapshot budget, reservation, thread startup
or worker failure also select paused tracing. An outstanding worker joins
on heap destruction. Saved images contain no thread or graph state.
The prototype follows the existing collector's strong-slot semantics.
It introduces no weak-reference or finalizer processing.

**Mixed evacuation.** Promoted simple vectors and ordinary instances up to
512 KiB share 1 MiB anonymous mappings. A full mapping seals when the next
object will not fit. Empty sealed mappings disappear when their last owner
drops. Choose at most one sealed region below half occupancy, preferring the
fewest live bytes. Mapped image objects, large objects, old conses and other
layouts remain outside this evacuation policy.

After the minor collection, reserve and copy all destinations before
changing any source. Abandon the move if staging fails. Forward aliases in
roots, conses, traced slots, remembered owners and the hash side table.
Rebuild owner and card indexes before releasing source storage. This
whole-heap repair can dominate a pause even when very few objects move.

## Measurement

Defining `EGCL_GC_TRACE` prints collector pause durations in microseconds
to stderr in every mode. These exclude entry to the safepoint and root
marshalling. G1 also reports graph capacity, worker elapsed time, join
wait, remark and sweep, and evacuation. Worker elapsed time overlaps Lisp.

The [pressure probe](../bench/g1.py) rotates 8,000 self-referencing vectors
through 1,024 live slots, checks the final cycle and payload, and requires
actual evacuation. It uses GNU time for process peak RSS, runs verification
once, then alternates the collectors and reports medians of four runs.

Two runs of `taskset -c 6,7 python3 bench/g1.py` on Linux x86-64 produced
the following within-run medians. Each process recorded 63 pauses, so the
nearest-rank p99 is also the maximum.

| Mode | Seconds | Peak MiB | p50 ms | p95 ms | Max ms |
|---|---:|---:|---:|---:|---:|
| Default | 1.170 | 212.8 | 5.77 | 69.57 | 72.38 |
| G1 | 1.106 | 248.7 | 8.12 | 48.08 | 50.07 |
| Default repeat | 1.165 | 212.9 | 5.54 | 69.19 | 71.15 |
| G1 repeat | 1.109 | 248.9 | 8.17 | 48.02 | 49.18 |

G1 completed seven epochs and moved 999 old objects per process. The
largest snapshot graph used 5.16 MiB excluding worker tables. Limiting
forwarding lookups to addresses inside the selected region matters for
this fixnum-heavy payload. This is a narrow workload. Both runs show
higher median pauses and RSS despite lower maximum pauses. Building and
loading Babel passed the UTF-8 round trip but triggered no old cycle.
