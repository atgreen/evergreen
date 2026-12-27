# Native workers, fibers and GC safepoints

The current collector pauses Lisp execution. See the
[concurrent old-generation marking proposal](concurrent-gc.md)
for the safety requirements and rollout gates.

## Evergreen native thread contract

The public target is the 19 exports in Evergreen's `lib/boot.lisp` at
`c0926876`. Use `EGCL-THREAD` with the compatibility nickname
`EGCL-THREADS`, inheriting COMMON-LISP. Keep `EGCL-FIBER` separate.
The bundled image exposes the lifecycle and synchronization interfaces below.

| Interface | Required behavior |
|---|---|
| `MAKE-THREAD function &key name` | Start a dedicated OS thread. Accept a zero-argument callable or a global function name and an optional string name. Share packages and global definitions. |
| `JOIN-THREAD thread &key timeout` | Return the primary result and T, including NIL and T for a NIL result. Timeout returns NIL and NIL without consuming the result. |
| `CURRENT-THREAD`, `THREAD-NAME`, `THREAD-ALIVE-P`, `ALL-THREADS`, `THREAD-YIELD` | Give each native execution a stable opaque identity. Report live threads as a snapshot. Yield is a scheduling hint. |
| `MUTEX`, `MUTEX-P`, `MAKE-MUTEX &key name recursive` | Default to nonrecursive. Preserve identity, name and recursion policy across image restore, with fresh unlocked native state. |
| `GRAB-MUTEX mutex &key (waitp t) timeout`, `RELEASE-MUTEX mutex &key (if-not-owner :error)` | Nonblocking acquisition may fail. Only the owner can release. Support :ERROR, :WARN and :IGNORE. |
| `WITH-MUTEX (mutex &key (waitp t) timeout) body...` | Evaluate the lock once. Skip the body on failure. Preserve multiple values and release on every exit. |
| `CONDITION-VARIABLE`, `CONDITION-VARIABLE-P`, `MAKE-CONDITION-VARIABLE &key name` | Keep native wait queues out of saved images. |
| `CONDITION-WAIT cv mutex &key timeout`, `CONDITION-NOTIFY cv &optional (count 1)`, `CONDITION-BROADCAST cv` | Atomically release and wait, then reacquire before returning. Notify up to count waiters or broadcast to all. |

Timeouts are nonnegative real seconds or NIL for no deadline. Check
arguments and implement cleanup in Lisp. Retain worker arguments and
completed results in traced storage until ownership transfers. Reap OS
resources independently of whether the caller joins. For [#960](https://github.com/atgreen/evergreen/issues/960),
measure uncontended acquire/release and recursive reentry separately
on the same native thread, excluding construction and thread startup.

`Window::spawn_scoped` transfers exclusive access to an idle window for
a zero-argument call. The worker constructs its own entry frame and
walks its own stack at GC. Rust prevents the parent from using the
window before the scope ends. This tests closure relocation in isolation.
Concurrent Lisp callers require independent execution state and a GC
rendezvous covering every live stack, including blocked joiners.

### Native thread lifecycle

Each MAKE-THREAD starts a scoped OS worker with a private stack, value
packets, dynamic bindings, inline staging buffer and allocation
buffers. The worker and its parent share lexical objects and global
cells. Threads run Lisp in parallel on one heap. See "Parallel
execution" below for how they share it.

An armed callback does not imply that a stack walk is due. Compiler
loops keep the callback armed for allocation. At each mapped poll,
check for a queued handoff, a one-shot or forced poll, a pending
transition, an exhausted cons nursery or a collection due on the
object heap. Any of these enters the full poll handler with the
original frame pointer and return PC. Check for workers only after
successful service, or directly if the poll needed no service.
With no workers, return without entering the scheduler. A worker
still checks its slice and explicit yield requests at every poll.

Before giving up the heap, the current worker flushes its allocation
cursor and publishes its tagged stack slots and dynamic roots. GC traces
these alongside queued closures, names and unconsumed results. The
resuming worker restores the relocated values and reloads its cursor.
A timed join yields and checks a monotonic clock. A successful join
consumes the record, so a second join signals an error.

Thread handles are opaque Lisp objects. Compare them with EQ. The
runtime checks the exact registered object before looking up a thread
by its internal number. The main handle also identifies the session
that created each fiber and scheduler group. Image restore starts a
fresh session even when scheduler numbers repeat. A stale handle
cannot consume a new result or cancel a new fiber.

A window retains quiescent state across compiler calls. Its handle
table participates in GC, including synchronous worker handoffs.
A live stack borrows the poll context of its entry. The resident
REPL defers between-form promotion while workers are live. If the
entry must end with live workers, cancel them at handoff, join all
native stacks and discard the session.

### Mutex and condition state

Lisp mutexes are lightweight locks, as HotSpot's. Each holds a lock
word: a cons whose car is the owner's token (NIL when free) and whose
cdr counts parked waiters. An uncontended grab is one compare-and-swap
of NIL to the token, and re-entry bumps a depth only the owner touches.
Release swaps the token back and signals only if waiters are counted.
The token is the execution's ID with a per-run tag in its high bits,
so a lock held when an image was saved counts as abandoned after
restore and the next grab takes it over. The team mutex guards a FIFO
queue per contended mutex word and a separate list of condition waiters.
The collector updates these Lisp identities when it moves an object.
No native address, owner or waiter is stored in the Lisp structure.
The runtime drops each mutex queue when its last waiter leaves.

The scheduler guard protects registration and release as one operation.
CONDITION-WAIT drops the full recursive depth. A notification removes
the waiter from the queue. A timeout removes it only if still present.
The waiter restores its original lock depth before returning in either
case. A waiter that cannot proceed parks; see "Waiting" below.
WITH-MUTEX uses UNWIND-PROTECT for cleanup.

### Parked caller handoff

The internal `EGCL-PRIM::%CALL-ON-WORKER` takes one zero-argument
function. It stages the callable with process operation 31, emits a
mapped poll and takes the primary result with operation 32. Staging
itself cannot run Lisp because that helper call has no GC map.

At the poll, first validate every frame. Publish the caller's tagged
homes, outside roots, saved packets, control records and dynamic
bindings as external roots of the child. The child has its own stack,
packets, transfer state, dynamic chain and entry cursor. It borrows
the shared global cells and plists. The parent waits until the native
worker exits, then adopts its allocation cursor and writes relocated
roots back even on a failed transfer. The result is a GC root until
consumed. Nested calls extend the outside roots transitively.

The child runs as its caller's thread: CURRENT-THREAD returns the
caller's handle, lent to the child as one more outside root, and
ALL-THREADS lists only it. The compiler wraps the callable in
%WORKER-CALL, which catches an unhandled condition at the child's base.
The caller then signals that same condition again in its own dynamic
environment, so its handlers and toplevel see the original error.

Only one execution mutates this heap at a time. This synchronous
operation tests the ownership transfer needed for parking. The public
`MAKE-THREAD` must let the caller progress independently and must not
be implemented as a wrapper around this operation.

### Stackful dispatch on Linux

The internal scheduler can run several Lisp stacks on one native
carrier. Operation 13 of the thread primitive queues a zero-argument
callable with a stack reservation of 512 KiB through 1 GiB. The
reservation has a low guard page. Only the carrier can resume a stack.
The execution ID owns locks and dynamic bindings. CURRENT-THREAD
reports the carrier ID, and ALL-THREADS excludes fiber stacks.

A mapped handoff first publishes the same roots as a native worker.
The fiber returns to the carrier's dispatch frame on the original
stack. Only there may the scheduler put the saved stack back on the
queue, release a completed mapping, or give another worker access to
the heap. No scheduler mutex guard spans the switch. The carrier
drains its fibers before it exits.

Each carrier has a FIFO of runnable execution IDs and an ordered set
of (deadline, ID) pairs under the team lock. It moves due timers to the
FIFO before choosing the next stack. A wake before the stack returns
clears its deadline so the carrier queues it immediately. A later wake
removes the timer and queues the stack exactly once. Finished fibers
leave these queues immediately. Their descriptors remain indexed until
join, and LIST-ALL-FIBERS reports them in creation order.

On x86-64 the switch saves the SysV preserved registers, MXCSR and
the x87 control word. On AArch64, ppc64le and s390x the glibc build
uses `makecontext` and `swapcontext`. The carrier passes the initial
worker through thread-local storage. The stack allocation and guard
use the kernel's page size.

The native pipeline forces evacuation while two fibers suspend and
checks their separate special bindings and carrier. Migration is
still a design goal.

On Linux x86-64, s390x and ppc64le, running out of stack signals STORAGE-CONDITION in
native threads and fibers as in the main thread
(`runtime/src/code/stack_guard.rs`). Each fiber stack has its own trip
page and guard state, which the carrier swaps in while the fiber runs.
A fiber stack smaller than 2 MiB, such as the 512 KiB default, has no
trip page; a fault on its guard page still makes the innermost Lisp
frame return with the storage error, but a fault there in runtime code
still ends the process. AArch64 and ppc64le end the process.

### Using scheduler groups in the bundled CLI

```lisp
(let* ((a (egcl-fiber:make-fiber
            (lambda () (egcl-fiber:fiber-yield) (values 41 :extra))))
       (b (egcl-fiber:make-fiber (lambda () 42))))
  (list (egcl-fiber:run-fibers (list a b) :carrier-count 1)
        (multiple-value-list (egcl-fiber:fiber-join a))))
;; => ((41 42) (41 :EXTRA))
```

MAKE-FIBER creates an unscheduled entry and accepts :NAME, :ARGUMENTS,
:INITIAL-BINDINGS and :STACK-SIZE. START-FIBERS creates native carriers
and assigns entries round-robin. The default count uses available CPU
parallelism. Each fiber stays on its assigned carrier. SUBMIT-FIBER adds
work until FINISH-FIBERS closes submission. Finish drains the group,
joins the carriers and caches primary results in submission order.
FIBER-JOIN replays all entry values. A timeout returns NIL and NIL.
FIBER-ERROR exposes the failed fiber and the original condition.

In the bootstrap --repl, create and finish a running group in the same
form. An unscheduled fiber or a completed group may cross forms. The
bundled CLI can also keep running groups alive across forms. Idle
carriers wait on their own condition variables until the next deadline,
submission, wakeup or shutdown. With an idle hook and no live fibers,
the carrier checks the hook every millisecond.

FIBER-SLEEP suspends a fiber until a monotonic deadline. FIBER-PARK
checks a Lisp predicate between short sleeps. CANCEL-FIBER records a
sticky request and wakes a sleeping fiber. An entry may inspect
FIBER-CANCELLATION-REQUESTED-P and finish normally. Explicit
CHECK-FIBER-CANCELLATION, sleep, park and join signal FIBER-CANCELLED
at cooperative boundaries, so ordinary handlers and UNWIND-PROTECT
can run. Mutex acquisition, condition waits and blocking foreign calls
do not participate in cancellation.

WITH-FIBER-PINNED balances nested pins across nonlocal exits. Explicit
FIBER-YIELD while pinned signals PROGRAM-ERROR. The pinned blocking
policy defaults to :WARN and supports :ERROR or NIL for sleep and join.
All stacks currently have fixed affinity, including unpinned stacks.

LIST-ALL-FIBERS snapshots the registered descriptors, including entries
awaiting submission. The first successful consumption of a completion
packet removes its descriptor. As in Evergreen, never-submitted fibers
stay registered for the native session. At a mapped handoff the stack
walker saves validated return PCs. PRINT-FIBER-BACKTRACE resolves them
against current code ranges only on request. It reports physical frames
and code offsets, without reconstructing inlined calls. Asking for the
currently executing fiber signals FIBER-STILL-RUNNING.

## Parallel execution

Threads run Lisp at the same time. The design follows OpenJDK HotSpot
where the problems match. MTGOAL.md lists the remaining work.

### Thread states and safepoints

Each thread and fiber record carries a state, as HotSpot's
JavaThreadState: New, InLisp, Native, Parked or Exited. Only InLisp can
hold references that are not published, so a collection waits for
exactly the threads in that state.

A collecting thread sets the team's stop flag and arms every other
registered execution's poll, storing the callback before the flag that
compiled code tests. It then waits until no other thread is InLisp.
A thread reaching a poll with a stop pending parks: it publishes its
stack homes, packets and local bindings as roots and waits. The
collector traces those roots, relocates them, clears the flag and
wakes everyone. EGCL_SAFEPOINT_TRACE prints the time to stop and the
last thread waited for. With 8 allocating threads it was 57 µs at the
median and 889 µs at p99 on a 16-thread x86-64 machine.

Departure from HotSpot: there is no VM thread. The thread that needs
the collection coordinates it.

### Native calls and blocking

A thread blocked inside a Rust helper would hold up every collection,
because helper call sites have no stack maps. Following HotSpot's
_thread_in_native, a blocking operation runs only after the thread has
published its roots. While other threads run:

- A foreign call (EGCL-FFI operations 9 and 12) decodes its arguments
  into raw words, stores the call on the thread's record and returns
  NIL. The Lisp wrapper yields; at that poll the thread parks, makes
  the call in the Native state without holding any lock, then waits
  out any collection. Operation 13 returns the result.
- Reading a line of stdin and waiting for a socket to become readable
  work the same way; repeating the operation after the yield returns
  the result.

A fiber stays mounted on its carrier during such a call, as Loom pins a
virtual thread in native code. Sockets, name lookups, pipes to child
processes and `PROCESS-WAIT` are the exception on Linux: a fiber parks
on the I/O poller or the blocking pool and its carrier runs other fibers
(see [Fibers](../user/sockets.md#fibers) in the sockets guide). Reading a line
of stdin and foreign calls still keep the carrier.

### Waiting

Thread and fiber joins, native locks and condition waits read the team's
event count before testing their condition. They park only if the count
has not changed. Notifications, native releases and exits advance it and
wake registered event waiters to retest.

A contended Lisp mutex grabber counts itself in before retrying. If
the retry fails, the runtime checks the owner under the team lock before
queuing the waiter. This closes the race with a concurrent unlock. Release
wakes one waiter for that word, which competes to acquire it again. A
native thread spins briefly before registering. A fiber parks promptly
because the owner may need the same carrier to make progress.

### Allocation

Each thread conses inline from its own grant of nursery cells, as a
HotSpot TLAB. A grant is at most 1/64 of the nursery, and an exiting
thread returns the unused tail of its latest grant.

While other threads run, a boxed double goes on the thread's private
list without any lock. Reads of a double are raw, so it needs no index
until the next collection, which adopts every thread's list into the
young index with the world stopped. The store barriers treat a heap
object outside every index as young, so a private object stored into
an old one keeps its remembered edge. Other objects still allocate
into the shared indexes under the heap lock.

### Locks

Rust helpers that touch the shared heap run under one heap lock while
workers exist. Helpers that touch only per-thread state or atomic words
skip it: control operations other than PROGV, reads and writes of image
symbols' values, reads of heap symbols' values, thread operations that
do not allocate, EQ hashing and EQL, compare-and-swap on a cons, and
double boxing. The lock is never held at a poll, a park or a Lisp call.

Identity hashes live in 16 address-sharded maps behind reader-writer
locks. Whether a newly hashed object is young is decided at the next
collection.

### Hash tables and packages

MAKE-HASH-TABLE accepts :SYNCHRONIZED, as in SBCL. While workers run,
writers of a synchronized table hold its lock and bump a version before
and after each change. Readers read optimistically, as a seqlock: they
accept a probe only if the version was even and unchanged across it.
The probe checks every index and bounds its chain walk, so a concurrent
resize cannot fault it. Weak tables keep the lock. Package and registry
tables are synchronized, and INTERN and every package graph change hold
the registry lock.

### CLOS dispatch caches

A receiver profile publishes each validated cache line as one immutable
vector of class, function, slot offset and method list. Compiled
callers load one line and check its class and method list before using
it, so a reader never pairs one class with another's slot offset.

### Atomics

EGCL-EXT:CAS runs a sequentially consistent hardware compare-and-swap
on CAR, CDR, FIRST, REST and SVREF places, on writable DEFSTRUCT slot
accessors whose slot is not a raw DOUBLE-FLOAT, and on SLOT-VALUE of an
ordinary STANDARD-CLASS instance (instance or class allocation), and
returns the value it saw. A structure place checks the object's type
and the slot's declared type, as the slot's writer would. A successful
swap applies the store barriers. ATOMIC-INCF and ATOMIC-DECF retry it
and return the previous value, as in SBCL. Other places, including
SLOT-VALUE of conditions, classes, funcallable instances and structures,
still serialize through one lock and are not atomic against plain
stores. ATOMIC-INCF and ATOMIC-DECF accept those places too. A class
redefinition that moves an instance's slots while a swap runs can lose
that swap. Compiled code calls the runtime; an inline LOCK CMPXCHG
is planned.

EGCL-THREAD:BARRIER is SB-THREAD:BARRIER: `(barrier (kind) form*)`
runs a memory barrier of KIND, then the forms, and returns their values.
`:read` orders earlier loads before later loads and stores (an acquire
fence), `:write` orders earlier loads and stores before later stores (a
release fence), and `:memory` orders everything (a sequentially
consistent fence). `:compiler` and `:data-dependency` issue no hardware
fence. Every kind is a runtime operation, so the compiler moves no load
or store across it. While threads run it takes no heap lock. A barrier
costs a call into the runtime; an inline fence instruction is planned.

### EGCL-CONCURRENCY

`lisp/concurrency.lisp` builds SB-THREAD's semaphores and
SB-CONCURRENCY's queues, mailboxes and gates on EGCL-THREAD. Load it
with `(require :egcl-concurrency)` or `:depends-on ("egcl-concurrency")`;
it is already in the image. EGCL-THREAD exports the semaphore operations
too, as SB-THREAD does.

| Object | Operations |
|---|---|
| Semaphore | `MAKE-SEMAPHORE`, `SIGNAL-SEMAPHORE`, `WAIT-ON-SEMAPHORE` (`:n`, `:timeout`, `:notification`), `TRY-SEMAPHORE`, `SEMAPHORE-COUNT`, `SEMAPHORE-WAITCOUNT`, semaphore notifications |
| Queue | `MAKE-QUEUE`, `ENQUEUE`, `DEQUEUE` (value and found-p), `QUEUE-COUNT`, `QUEUE-EMPTY-P`, `LIST-QUEUE-CONTENTS` |
| Mailbox | `MAKE-MAILBOX`, `SEND-MESSAGE`, `RECEIVE-MESSAGE` (`:timeout`), `RECEIVE-MESSAGE-NO-HANG`, `RECEIVE-PENDING-MESSAGES`, `MAILBOX-COUNT`, `LIST-MAILBOX-MESSAGES` |
| Gate | `MAKE-GATE`, `OPEN-GATE`, `CLOSE-GATE`, `WAIT-ON-GATE` (`:timeout`), `GATE-OPEN-P` |

Each object guards its state with one mutex and waits on one condition
variable. Results match SBCL's, but the queue is not lock-free as
SB-CONCURRENCY's is. A wait returns `NIL` (and `NIL` for found-p) when
its timeout passes. tests/threads/concurrency.lisp checks the results
and exact hand-off counts under contention.

### Memory model

The current guarantees, on x86-64:

- Aligned word-sized reads and writes of tagged values are atomic and
  never torn. Racing threads see some value that was stored.
- Global values of specials are atomic words with release stores and
  acquire loads. Dynamic bindings are private to their thread.
- Releasing a mutex happens-before a later acquisition of it. Starting
  a thread happens-before its first action, and a thread's last action
  happens-before a successful join.
- Compare-and-swap is sequentially consistent.

On arm64 and ppc64le, inline cons allocation issues a store barrier
(DMB ISHST or LWSYNC) after initializing the cons, and runtime
allocation helpers issue a release fence, so an object's fields are
visible before any store that publishes it. Synchronized tables read
optimistically only on x86-64; elsewhere readers take the lock. These
barriers have been checked only under QEMU, which does not reorder
like hardware.

Code can be installed while other threads run. On Linux AArch64 and
ppc64le the installer cleans the data cache and invalidates the
instruction cache for the new text, and other cores need no further
synchronization because installation keeps three rules:

- New text is written only while its pages are not executable. Cache
  maintenance runs before the pages become executable and before any
  entry that reaches them is published.
- Executable text is never changed in place. Polls and revocation
  change data words instead.
- Text addresses are never reused.

A change that breaks one of these rules, such as patching a call site
that another thread may be executing, must also synchronize the other
cores, with `membarrier(MEMBARRIER_CMD_PRIVATE_EXPEDITED_SYNC_CORE)` or a
stopped world. On macOS the code window is a `MAP_JIT` mapping, and
`sys_icache_invalidate` does the maintenance.
`tests/threads/code-install.lisp` calls functions on other threads as
soon as they are compiled, and runs natively on AArch64 Linux in CI.

## One stack for both languages

Run M stackful fibers on N native threads, with real parallel execution. Give each fiber one nonmoving, downward-growing virtual memory reservation with guard pages, a checked soft limit and emergency space on that same stack. Rust and Lisp call each other on the current SP. No separate Lisp activation stack, no Rust helper stack and no copying on language crossings. A worker's idle scheduler context is used only for scheduling. The thread's initial stack can host its root fiber. An attached foreign thread starts pinned to its own stack.

Maintain an explicit execution pointer to fiber-owned state including binding trail, dynamic chain, handler clusters, restarts, multiple values, pending transfers, allocation context, stack bounds and code references. Worker-local state holds poll requests, scheduler queue and OS thread identity. Reload worker state after migration. Flush allocation buffers or transfer ownership explicitly. Never cache fiber state in a process-global or permanently in worker TLS.

At a Rust boundary link a stack-resident record with previous boundary, caller map PC, SP, FP, saved register homes and handle scope. A precise walker follows Lisp maps to the boundary, scans handles and jumps over opaque Rust frames to the older published Lisp cursor. Rust keeps only registered handles across collection. Host unwind metadata supports debugging, never root inference. For a callback transfer, return explicit pending status through cooperating Rust callers, running Drop normally before the outer Lisp stub resumes unwinding. Disallow transfers past uncooperative foreign boundaries. Check remaining stack before entering Rust, bound helper recursion and dynamic storage and reserve enough for all admitted helper frames. Guard faults are a last-resort failure, not a recoverable Rust unwind.

## Scheduler and blocking

Expose spawn, yield, park, wake, join, cancel and native thread attachment. Workers pop locally, steal runnable fibers and sleep when idle. Use generation-tagged tokens and atomic transitions new → ready → running → parking → parked → ready or running → finished. Only one worker may claim a generation. Publish context before making it stealable. Wake racing parking sets a permit consumed before final park. Joining observes termination and rooted results with acquire ordering. Never recycle a stack while walkers hold it.

At a mapped yield save SP, FP, continuation PC, execution pointer, platform-required registers, live volatile roots, floating-point controls and platform-required state. Restore only after claiming ownership. For migration require a pure Lisp suspension without live host frames, thread-affine resources or outstanding transitions. Start movable fibers through an assembly root trampoline. Pin attached fibers and live Rust callbacks. Never move arbitrary Rust frames across threads. Use asynchronous I/O and timer wakeups. Blocking foreign code stays pinned, publishes safe handles and may trigger bounded replacement workers. No switch while holding runtime locks, borrowed heap addresses or partially committed tier transitions. Cancellation is delivered at a permitted poll through Lisp control, including cleanup. Delay during critical sections.

## Stop-the-world collection

Use a monotonic epoch, a synchronized worker registry and a per-worker request word reachable through the execution pointer. A poll is a load and predicted untaken branch. Slow entry saves the exact PC and writable live homes. Use the same poll sites for scheduling, invalidation and debugging, with separate acknowledgments. Keep GC and deoptimization maps distinct.

1. Both compilers poll after entry root publication, at loop backedges including tail cycles, on allocation slow paths and at blocking boundaries. Split long unrolled loops and bulk operations into bounded chunks. Verify every reachable cycle crosses a poll and restrict long straight-line regions. A suspended call needs a map even when the call itself has no poll. Never poll mid-shuffle, with unrooted multiple values or during a stack switch.
2. Under the rendezvous lock advance the epoch, snapshot participants, request stops and wake idle workers. Serialize worker attachment, detachment, native transitions and scheduler handoff with this protocol. Running workers publish saved state and acknowledge the requested epoch before waiting. A worker in a bounded switch finishes publication before acknowledging. A parked fiber is already described and needs no CPU time.
3. Classify Rust touching managed storage as running. Classify a blocked or foreign worker as safe only after it has published its last managed cursor and stable handles and relinquished heap access. Check the epoch under the same lock before reentry, including callbacks. A safe worker may continue unmanaged work but cannot touch relocatable objects. Never hold a lock needed by a stopping worker while waiting.
4. After all acknowledgments, enumerate each execution once, including runnable, parked, pinned, debugger-stopped and terminating fibers. Visit registers, stack homes, handles, global and compiler roots, packets, transitions and literal pools. Update all authoritative locations on relocation. A missing map aborts before moving anything. Publish completion and release workers. Reload relocated values before executing. Report tardy worker, PC and last poll on timeout. Never collect through an unacknowledged mutator.

This adapts the division between [HotSpot thread coordination](https://github.com/openjdk/jdk/blob/master/src/hotspot/share/runtime/safepoint.cpp) and [precise object maps](https://github.com/openjdk/jdk/blob/master/src/hotspot/share/compiler/oopMap.hpp). eg2 uses explicit flag polls and separately enumerates fiber stacks.

## Gates

Run one and many workers, more fibers than cores, nested Rust callbacks, repeated stealing, wake-before-park, cancellation inside protected forms, blocked foreign calls, worker attachment during a stop and a loop that never allocates. Force moving GC at every transition. Redefine code while an optimized fiber is parked and require invalidation before its first stale use. Check thread affinity, exact cleanup and destructor order, stack bounds, root identity and no duplicate execution. Measure request-to-last-ack latency separately from GC time, poll overhead, switch cost, committed stack bytes and starvation.

## Special variables

Assign each special a stable nonrecycled index and a traced global default cell. Keep a pointer to a sparse binding table at a fixed execution offset. Start each fiber on a shared immutable empty table. Use a 32-way radix tree with 32-slot leaves, grow the root only when a binding needs more index bits. Missing path or empty slot reads the global default directly. A present slot may explicitly contain UNBOUND, masking the global value. Use a presence bitmap distinct from payload. Shared global reads and writes use atomic tagged words. Fiber slots are single-owner.

Binding saves the index, prior presence and old value on the traced undo trail, allocates only missing nodes and installs the new value. Assignment updates the nearest active slot or global default. Unwind restores in reverse and prunes empty pages outside critical sections. Scan present values and saved bindings. Migration switches only the execution pointer. Fresh fibers start without inherited bindings unless explicitly copied. Measure read, bind/unbind and switch costs for empty, dense and sparse tables, including many fibers binding one high index. Compare a small inline hot prefix before fixing execution offsets.

## Generational heap

Start with a copying nursery and nonmoving mark/sweep old generation. Use worker-local bump regions, flush on handoff, allocate large objects directly old and promote survivors after two minors or on survivor-space pressure. Preflight evacuation space or run a full collection. Preserve identity via forwarding metadata, including headerless conses. A minor scans precise roots, dirty old cards and copied objects transitively. A major traces both generations and rebuilds remembered state. Handle weak references after strong closure. Old-to-young edges created by promotion must be recorded too.

Use 512-byte cards indexed by destination slot, with an object-start index for partial objects. The common heap store IR operation writes the tagged slot then marks the card dirty for old destination and young pointer using a relaxed atomic byte store. No poll or reorder across the pair. Rendezvous publication makes both visible before scanning. Retain or re-dirty cards still pointing into survivor space. Bulk writes mark every affected card before a poll. Apply to Rust helpers, literal patching and initialization of pretenured objects. Root tables use explicit tracing instead. Elide only for proven immediate values or known young destinations without intervening collection. Verify against a full old-space scan in stress builds. Measure minor survival, promoted bytes, remembered-set scanning, allocation throughput, peak RSS and pause percentiles.

## Native collector checkpoint

On Linux x86-64 the single-mutator [collector](../../runtime/src/heap.rs)
handles headerless conses and generated strings. The bootstrap host can supply writable external
roots to `Window::invoke_with_gc`. This forces a minor at every explicit
poll and enables the allocation slow path. Passing an empty root slice
tests stack and packet roots without host assistance. The noncollecting entry
continues to report storage exhaustion at the end of its allocation span.

The [walker](../../runtime/src/walk.rs) validates the active poll PC, suspended
return PCs and the fixed frame chain before copying tagged homes into a
temporary root buffer. It writes relocated roots back before native code
resumes. Cons field references load the tagged owner and checked byte offset
from their homes after the poll. The collector forwards identities once,
promotes second survivors, remembers promoted and mutated references and
sweeps unreachable old cycles. If every cell survives a minor, a second
evacuation makes room by promotion. A failed promotion still publishes
every root already moved by the first pass.

The [packet stack](../../runtime/src/code/packets.rs) belongs to the single
execution in the bootstrap window. The baseline supports explicit VALUES
and MULTIPLE-VALUE-PROG1 of a named call in function return position.
Reserve a header before calling, attach the result in a noncollecting
leaf and swap tail buffers in constant time. The collector traces only
the exact count in each suspended packet. Ordinary scratch is invisible
to GC. The host can request all results through `Window::invoke_values`.

[Strings, simple vectors and instances](../../runtime/src/heap/objects.rs) share individual
aligned allocations indexed by tagged address. They move on first survival,
promote on second survival and transfer identity hashes on each move. A
major collection sweeps unreachable old objects. Strings have no outgoing
edges. A worklist entry owns a copied slot buffer until the collector
has scanned its children. Moving the entry leaves the buffer address
stable. Publish the forwarding address before visiting children, so a
cycle or alias can reuse the copy even while it is pending. Install it
in the old or survivor map after scanning. All pending buffers must be
installed before identity hash repair. From-space remains allocated
until forwarding is complete. The first
identity hash assignment for a young key also records its address in a
weak list. After tracing, visit just that list to move or discard the
hash entries. Retain only keys copied into the next nursery. Promotions
and restored objects use the old-space table until the next full trace.
This list never contributes roots, and a failed promotion preflight
leaves it intact.

The collector indexes variable-sized objects and the identity hash
table by runtime-owned tagged words. These internal maps use the
SplitMix64 finalizer to distribute aligned addresses. The address
selects a bucket only. Moving an object changes its key and preserves
the assigned hash. Images store that hash with the encoded object
ordinal and rebuild the table at the actual mapped addresses. The
mixer never supplies a Lisp identity hash or selects buckets for user
keys.

During a stop in the single-mutator collector, copy a headered young
object before replacing the first two words of its source with zero
and the tagged destination. A valid header always has nonzero size
and layout. Even an empty instance occupies a full 16-byte block.
Install this pair before tracing children. Original tagged keys keep
the source storage accessible until every alias and assigned young
hash has been updated. The destination retains the original header,
payload and padding. Never write a forwarding pair to an old object
or a mapped image. A parallel evacuator would need synchronization
to publish a unique destination.

A vector or instance card covers 512 bytes counted from its header. The remembered
set holds pairs of old object address and card index. A minor collection
rescans only these cards on existing old vectors and instances. Both promotion and
rescan intersect each card with the layout's traced word range. Skip
immediate fixnums and forward every remaining reference, even after
finding a survivor. Remember the card once if any edge still points
into the nursery. Cons cards also
cover references to either kind of variable-sized object.

The x86-64 vector store template resolves displacement, checks the
physical simple-vector layout and checks the tagged index before
testing the value. It writes fixnums directly since they cannot add
a young reference. It leaves dirty cards intact because neighboring
slots can still point into the nursery. All other values take the
existing slot helper, which publishes the cons frontier and remembers
old-to-young edges. No raw payload address crosses a poll.

For units allocating variable-sized objects without conses, `Window::invoke_with_strings`
arms the next mapped poll after 64 KiB of fresh variable-sized allocation. A further
64 KiB of promotions since the last major requests a full trace. These
are bootstrap thresholds, and an allocation can exceed them. The
register tier currently resumes the baseline at a requested poll.
Units with cons allocation still force a collection at every mapped poll.
All tagged homes in a suspended frame count as roots, so a dead temporary
can survive until that home is overwritten or the frame returns.

Compiler windows, including restored ASDF executables, have a separate
policy. Each cons semispace holds at least 4 MiB. The fresh object
threshold is 8 MiB. After 32 MiB of promotions across both allocation
paths, the next collection includes a full trace. Crossing this budget
during evacuation does not arm another immediate poll. New survivors
can die before the next nursery fill. Subsequent promotion budgets
equal live old payload bytes at the last sweep, clamped to 32–128 MiB.
These thresholds control scheduling only. Explicit full collections
and the capacity check before evacuation take precedence. The
[measurements](../../bench/fasl/gc.md) include peak memory and pauses.

Run `cargo test --offline --test heap --test templates --test preview`.
This covers the single-mutator collector. Other layouts, general SSA packet recovery,
foreign handles, weak references, worker rendezvous and parked fibers still
need integration. Bootstrap symbol and callable objects remain pinned.

### Bootstrap binding checkpoint

Linux x86-64 baseline code accepts local SPECIAL declarations on required
parameters, LET, LET* and free references. Within one bootstrap session
the symbol pool supplies indexes. Each window owns atomic global cells.
Each invocation owns an empty [binding table](../../runtime/src/code/specials.rs)
and a control chain. The execution prefix points to the chain. Generated
code currently calls noncollecting helpers for reads, writes and binding
changes. Direct unbound reads propagate bootstrap error token 7.

The first binding in each of eight slots stores the full symbol index
and value directly. A nested binding of the same index saves the old
value in its control record. An index with the same low three bits uses
the sparse radix tree if the slot belongs to another symbol. Bindings
unwind in reverse order, so the slot owner outlives all collisions.
The collector traces live values in both locations and saved values in
the control records. The table moves with its execution on a switch.

For SYMBOL-VALUE, BOUNDP, SET and MAKUNBOUND, check the tagged address
against the pinned symbol pool bounds and stride. Recover the pool index
and use the same active binding or atomic default as compiled references.
For a movable symbol, the collector traces the global value in the symbol
itself. Publish the cons frontier before the old-to-young store barrier.
PROGV links movable bindings in 32 buckets on the active control
chain. Each bucket points to the newest matching bucket record by
one-based index. Check the symbol identity before using its value.
Indices survive record vector growth. Both normal return and transfer
restore the previous bucket head.

A collection may change a symbol's bucket. Discard the heads before
visiting roots and on a fiber switch. While the index is absent, binding
and unwinding only change the records. The next lookup rebuilds the
links in stack order from the active execution. The index never holds
a second copy of a Lisp value or a pointer into the record vector.

At the Lisp level, `%current-value` returns NIL and T directly and
reads the live cell on every other lookup. A binding to NIL counts
as present. Only the unbound marker normally requires a package
lookup to recognize a self-valued keyword. Before adopting a symbol
into KEYWORD, the registry sets a sticky flag that restores the
keyword check even for bound cells. The symbol can carry an old
value into the package and recover it after UNINTERN. This fallback
lasts for the lifetime of that registry.

A page stores 32 children or 32 values, with a separate presence mask.
Binding records retain the previous root, arena length and the first
modified slot in an existing page. LIFO restoration undoes that write
and truncates the arena to remove any new path. The collector visits
present leaf slots, saved values and global cells at a stop. The global
scan relies on exclusive single-mutator access. Cross-session symbol
linkage and scheduler ownership are still pending.

The [shared binding fixtures](../../tests/bootstrap/bindings.lisp) exercise
parallel and sequential initialization, nested cleanup, assignment and
restoration after THROW, GO and RETURN-FROM. The native test also forces
collection with separate conses reachable only through the active binding,
the saved value and the shared default.

## Thread and fiber dumps

Call `(egcl-ext:dump-threads)` to write to the error stream. Pass another
stream or NIL to return a string. For a standalone Unix process, start
with `EGCL_SIGQUIT=1` and use `kill -QUIT PID` (usually Ctrl-\\ at a
terminal) to request a dump on the original stderr. The opt-in leaves
inherited ignored signals and existing handlers alone. Without it,
SIGQUIT retains its usual behavior, including raw terminal restoration.

A native coordinator takes the roster and gives running executions one
shared 150 ms window to answer at a mapped poll. Current stacks are
cooperative samples taken after the roster. Saved stacks describe the
last park or entry into a native call. A worker blocked in a helper may
have no stack available. The report includes up to 16 physical Lisp
frames per stack, with tier, and up to eight examples of scheduled
fibers alongside counts by carrier and state. IDs identify executions
within this runtime session. Names are creation names. Avoid putting
secrets in thread, fiber or function names.

Parking saves raw return addresses. A dump copies those addresses while
holding the same lock the scheduler uses to resume the execution, then
looks up the frames after releasing it. With a native reporter enabled,
each code window indexes its code ranges and keeps names, definition IDs
and tiers for the lifetime of any outstanding dump. A suspended call can
therefore report its original code version even after redefinition or GC.
No Lisp worker has to resume to identify the parked frames.

A busy team can yield a partial report. Bursts can coalesce and reports
can be dropped if the output pipe fills. The signal handler only writes
a byte to a nonblocking socket. A separate writer handles backpressure
without holding a Lisp, team or stderr lock.

Wait details include the elapsed time, timeout status and the target
of a join or last observed mutex owner. A queue ID lasts for one
continuous period of contention and follows the mutex through GC.
Release invalidates the owner observation until another waiter verifies
ownership. An unknown owner ends a chain. All links used for a probable
cycle must be parked in the same roster, with no timeout or pending
interrupt. A condition wait has no owner edge. Interrupts, cancellation
and shutdown can still break a probable cycle.
