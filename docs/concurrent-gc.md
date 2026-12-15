# Concurrent old-generation marking

Proposal tracked by eg2-kkgs. EGCL currently traces and evacuates at
a stop. This proposal targets long full collections while retaining
the moving nursery, one native stack per execution and precise maps.

[HotSpot G1](https://docs.oracle.com/en/java/javase/26/gctuning/garbage-first-g1-garbage-collector1.html)
does marking concurrently and evacuates selected regions during pauses.
It spends CPU and heap headroom to reduce pause time. The first EGCL
milestone is a concurrent marker with paused reclamation. Selective old
evacuation needs an additional incoming-reference index and live-byte
accounting. The existing [card index](representation.md#native-card-scanning)
locates sources whose fields changed. It cannot enumerate all incoming
edges to a chosen region, and unrelated addresses can share a card byte.

## Why a second barrier is necessary

Suppose the application executes `(setf (svref v 0) 42)` while marking.

```text
initial snapshot        root --> V[0] --> A --> B
after the store         root --> V[0] --> 42
marker work queue                       A --> B
```

If the marker has not reached V, marking its card after the store cannot
recover A. Snapshot-at-the-beginning (SATB) preserves the overwritten
reference. Even a fixnum store can remove a reference. Keep the
generational barrier for the new edge independent of SATB.

## Safety gates

1. **Stable storage (eg2-kkgs.1).** Publish a read-only directory for
   the marking epoch keyed by full old addresses, including mapped objects,
   old cons cells and promoted buffers. Retain each underlying allocation
   through marker shutdown. Freeze bounds, layout and allocation state.
   The worker cannot borrow the mutator's Rust maps, owner ordinals or
   mutable slices. Use aligned atomic access to concurrently visible
   tagged fields with an explicit shared-storage representation. Audit
   native and Rust loads, stores and bulk copies together. Do not make
   mutable Rust references to storage being read by a marker. A single
   Lisp mutator can still race a collector thread.
2. **Deletion logging (eg2-kkgs.2).** At the initial rendezvous publish
   the epoch and arm every writer before resuming Lisp. After all type and
   bounds checks, capture the previous reference and enqueue it before
   the store. No safepoint or deoptimization can split this operation.
   Cover T1, T2, runtime helpers, conses, structures, displaced arrays,
   symbols, weak slots according to their semantics and foreign mutation.
   An atomic update must protect the displaced value even under retries.
   Buffer per execution, including parked fibers. Publish full buffers
   with release/acquire ordering. On overflow retain the pending edge
   and force a rendezvous or cancel the epoch. Never drop an edge and
   continue to reclaim. Disable concurrent mode for uninstrumented paths.
3. **Shadow marking (eg2-kkgs.3).** At a safepoint capture all roots,
   including suspended stacks, registers, recovery records, bindings,
   code literals and foreign handles. Seed the epoch with references to
   pre-existing old objects. Conservatively seed old targets of all live
   nursery slots as well. Queue only stable old identities. Treat newer
   allocations and promotions as live until the next epoch. The marker
   may inspect tagged bits but must never dereference a young address.
   Park the marker for nursery evacuation. Drain published buffers and
   protect outgoing old edges before resuming. Keep a separate mark bitmap.
   In debug runs compare it with a paused full trace before any reclamation.
   Every currently reachable old object must be marked or explicitly
   exempt as new. Extra marks are expected. Force last-edge deletion,
   queue overflow, worker handoff and nursery movement in deterministic tests.
4. **Remark and reclamation (eg2-kkgs.4).** Stop mutators, join marker
   work, rescan roots, flush every local buffer, drain to a fixed point
   and process weak edges, ephemerons and finalizers in the defined order.
   Only then may the collector reclaim, rebuild indexes or reuse addresses.
   Cancel on unsupported transitions, failed synchronization, image dump
   or low reserve. Join readers before the existing full collection.
   Trigger cycles from observed allocation rate, marking duration and free
   space. Reserve room for promotions and the fallback pause.

Measure full pause p50/p95/p99, maximum remark time, allocation stalls,
throughput, marker CPU and peak RSS against the same paused collector.
Use the [96 MiB probe](../bench/fasl/heap-index.md), the release image
build and Babel as controls, then add long-running mutating workloads.
Concurrent mode stays opt-in until safety and pause improvements hold
under sustained allocation. Delay concurrent refinement until measurements
justify its extra synchronization and another mark table.
