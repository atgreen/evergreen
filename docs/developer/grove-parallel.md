# Grove with multiple Lisp mutators

This is the proposed synchronization contract for a future concurrent
mode. The implemented [parallel collector](concurrent-gc.md#parallel-work-during-a-stop)
does parallel work while Lisp is stopped. The first transition to parallel
Lisp still joins any Grove worker and disables incremental marking for the
lifetime of that heap. Keeping the fallback protects generated stores that
currently assume a single deletion-log writer.

## Ownership and publication

A coordinator owns each heap epoch and its transitions under the team
rendezvous. Marking workers can consume only immutable published data.
Every mutator must be stopped or in a registered state with stable,
published roots and no permission to touch managed slots. Use the same
thread registry for Lisp execution, managed callbacks, foreign transitions,
parking and retirement. A thread must join the current epoch before
entering Lisp. A parked fiber owns roots, never a shared log cursor.

1. **Begin at a stop.** Seal allocation grants, adopt private allocations,
   publish active and parked frames, foreign handles, binding cells and
   pending callback packets. Finish a minor, capture roots and young
   outgoing edges, freeze old ordinals and initialize one bounded deletion
   buffer per executing carrier. Publish the epoch and armed buffers before
   releasing the world. Resume through an acquire of that publication.
2. **Mutate between stops.** For each store to an old traced slot, reserve
   space before modification. Use an atomic exchange returning the displaced
   word, or a lock shared by every writer of that slot. A separate load
   followed by a plain store loses intermediate values when two threads
   race. Successful CAS logs its observed old word. A failed CAS changes
   no edge. Record the exact displaced candidate and dirty the source
   card before any poll, suspension, exit or call into Lisp. Card stores
   shared by multiple writers must be atomic, even when they store the
   same byte. Cover Rust helpers, both native tiers, bulk fills, symbols,
   conses, structure writers and foreign callbacks. A fixnum replacement
   can still destroy a live pointer.
3. **Publish without gaps.** Release-publish filled buffers and the final
   cursor before parking, detaching or transferring a carrier. Retain the
   backing storage until the coordinator acknowledges its epoch. If a
   reservation fails, release-publish an irreversible failure flag and
   request a rendezvous. The mutator may complete a store only under that
   fallback guarantee. Never wait for GC while holding a lock needed to
   reach the stop.
4. **Scan slices at a rendezvous.** Stop every writer, acquire all buffer
   publications and the failure flag, drain deletions, and scan a bounded
   batch. Continue with fresh buffers. This keeps Rust heap views exclusive
   during capture. Scanning concurrently with writers would additionally
   require atomic slot reads, synchronized layout transitions and a storage
   lifetime protocol. A log alone cannot provide those guarantees.
5. **Close at a stop.** Recheck thread membership, flush partial buffers
   and adopt all allocations before testing termination. For a snapshot,
   publish the completed graph and disarm deletion logging at the same
   stop. For a live trace, disarm only when there are no pending deletions,
   partial owners or queued objects. Continue recording changed cards and
   promotions, including reused cons positions, until final remark. Keep
   cards consumed by intervening minors in the epoch's remembered set.
6. **Reclaim after joining.** Join the marker, reacquire the failure state,
   remark from current roots, new objects and changed sources, and verify
   against a fresh exact trace. Failed epochs use a complete paused trace.
   Missing incoming information vetoes movement. Reclaim and repair roots,
   weak handles, identity mappings, cards and indexes before releasing
   storage. Publish repaired roots and replacement grants before waking
   threads. Reject stale buffers by epoch number.

## Evidence required to enable the mode

Use contention on one slot and disjoint slots, forced buffer rollover,
intervening minors, thread entry and exit during each phase, parked and
migrating fibers, callbacks returning from native code, failed and successful
CAS, weak references and image restore. Inject stops around the exchange
and log publication to prove that a stop cannot observe an incomplete
barrier. Check old liveness against the serial oracle and check hashes and
all forwarding keys before releasing sources. Measure slowest rendezvous,
actual pause, CPU, throughput and resident memory at one, two, four and
eight mutators on x86-64 and physical AArch64 before changing the fallback.
