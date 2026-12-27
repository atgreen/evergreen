```text
/goal Make Evergreen Common Lisp (EGCL) a production-quality
multithreaded Common Lisp. Run Lisp threads in true parallel on one
shared heap. Model the runtime's thread, safepoint, locking and
compilation-installation machinery on OpenJDK HotSpot, adapted to
EGCL's Lisp semantics, native tiers and precise moving collector.

The current priority is correctness of parallel execution, followed
by scalability. Programs that are correct on one thread must remain
correct and memory-safe on many. CPU-bound and allocation-intensive
workloads must scale with cores. Continue working autonomously
toward a validated release.

This goal extends GOAL.md. Everything there still applies, including
the project identity, architecture, engineering practices, issue
tracking, commit format and definition of done. Where the two
documents disagree about priorities, this one governs while
multithreading work is active.

PROJECT IDENTITY

The implementation is called Evergreen Common Lisp.

- Executable: egcl
- Implementation feature: :EGCL in *FEATURES*
- Thread package: EGCL-THREAD (nickname EGCL-THREADS)
- Fiber package: EGCL-FIBER
- Extension package: EGCL-EXT

eg2 is the development repository name. Avoid introducing eg2 as a
public implementation identity. Preserve existing Beads identifiers.

STARTING POINT

Read AGENTS.md, GOAL.md, docs/developer/concurrency.md, docs/developer/concurrent-gc.md,
docs/developer/extensions.md section 3 (atomics), runtime/src/code/team.rs,
runtime/src/code/threads.rs, lisp/packages.lisp (threads, mutexes,
condition variables), lisp/fibers.lisp and tests/threads before making
major decisions.

Parallel execution landed in these steps:

- #1255: Lisp threads run in parallel. Rust helpers that touch the
  shared heap take one heap lock while workers exist. A collection
  stops every thread at a poll. Each thread conses from a private
  nursery grant. Each thread has its own binding chain and inline
  staging buffer. Shared T1 profile counters freeze while workers
  run. Concurrent marking (EGCL_GC=grove) is disabled once workers
  start.
- #1258: Joins, mutex waits and condition waits park on a team-wide
  event count instead of spinning. Receiver dispatch caches are
  immutable lines published with one store. make test-threads runs
  in CI.
- Branch parallel-blocking: :SYNCHRONIZED hash tables, a package
  graph lock, synchronized package and registry tables.

Measured baseline on a 16-thread x86-64 Linux machine:

- CPU-bound loop: 155 ms on one worker, 162 ms on 4, 202 ms on 8.
- Allocation with collections: 1.31 s on one worker, 2.03 s on 8
  (6.2x throughput).
- FIND-SYMBOL on synchronized package tables: about 50% slower
  single-threaded, because each lookup asks the runtime whether
  threads exist.

Known gaps:

- The per-Window Team is a leftover of round-robin scheduling.
  Thread lifetime is tied to one invocation scope.
- A thread blocked inside a helper (stdin, sockets, long FFI) delays
  every collection.
- One heap lock serializes every Rust helper.
- Live T2 promotion is declined while workers run.
- Wakeups broadcast to every waiter.
- Only x86-64 has been tested in parallel.

REFERENCE: OPENJDK HOTSPOT

Consult the OpenJDK sources (github.com/openjdk/jdk) for each design
below. Read the actual implementation, not only the descriptions. Do
not copy code. Adapt the designs to EGCL's representation, precise
maps, T1/T2 recovery points and Lisp semantics. Record each adopted
design and every deliberate departure in docs/developer/concurrency.md.

- Thread registry and safe lists:
  src/hotspot/share/runtime/threads.cpp and threadSMR.cpp.
- Per-thread state: src/hotspot/share/runtime/javaThread.hpp.
- State transitions:
  src/hotspot/share/runtime/interfaceSupport.inline.hpp.
- Safepoints: src/hotspot/share/runtime/safepoint.cpp and
  safepointMechanism.cpp.
- Per-thread handshakes (JEP 312):
  src/hotspot/share/runtime/handshake.cpp.
- Parking: src/hotspot/share/runtime/park.cpp and the Parker in
  os_posix.cpp.
- Monitors: src/hotspot/share/runtime/objectMonitor.cpp,
  synchronizer.cpp and lightweightSynchronizer.cpp.
- TLABs: src/hotspot/share/gc/shared/threadLocalAllocBuffer.cpp.
- Concurrent symbol table:
  src/hotspot/share/classfile/symbolTable.cpp and
  utilities/concurrentHashTable.hpp.
- Code installation and invalidation: src/hotspot/share/code/
  (nmethod, codeCache, dependencies) and compileBroker.cpp.
- Virtual threads (Loom): src/hotspot/share/runtime/continuation.cpp
  and java.lang.VirtualThread.
- Java memory model: JLS chapter 17 and the JSR-133 cookbook.

ARCHITECTURAL REQUIREMENTS

1. One thread registry per heap

   Replace the per-Window Team with a single Threads registry owned
   by the shared heap, the role HotSpot's Threads list plays. Compiler
   and helper-arena windows must not own thread state.

   Represent every thread that runs Lisp, native or fiber, as one
   LispThread record. It owns the Execution, state, poll word, cons
   and object allocation buffers, published roots, parker, held
   locks and dynamic-binding chain. Register and unregister threads
   so that a safepoint or handshake can enumerate them without
   racing thread creation or exit (HotSpot's thread SMR).

   Decouple thread lifetime from the invocation that created it. A
   thread started at the REPL must keep running across later forms.
   Distinguish daemon from non-daemon threads. At process exit, wait
   for non-daemon threads, as DestroyJavaVM does.

   Preserve existing handle semantics. Saved images, restored
   applications and stale handles must keep the guarantees tested in
   tests/selfhost/application.py.

2. Thread states and safepoints

   Give each thread an explicit state, following JavaThreadState:
   in Lisp, in the runtime (a Rust helper), in native code or blocked
   (already safe), parked, and new or exiting.

   Make every transition into native code or a blocking wait publish
   the thread's roots first. A collection must not wait for threads
   in a safe state. On the way back, a thread checks for a pending
   safepoint and blocks until it ends (ThreadStateTransition). This
   requires walkable caller frames at helper call sites.

   Replace the running counter, stop flag and blind poll arming with a
   state-based safepoint synchronizer. Arm each thread's poll word
   with a release store. A thread must never clear an arming it has
   not serviced. Bound safepoint latency and report the slowest
   thread, its PC and its last poll.

3. Per-thread handshakes

   Implement handshakes that run an operation on one thread at its
   next poll, or on its behalf while it is safe, without stopping the
   others. Use them for stack walks (backtraces of other threads),
   cancellation, deoptimizing one thread's frames and code
   installation.

4. Parking and monitors

   Give each LispThread a Parker with a single permit. unpark(t)
   wakes exactly t, and an unpark before park is not lost. Replace
   the team-wide event broadcast.

   Implement Lisp mutexes as monitors. Take the uncontended path with
   one CAS on an owner word and no runtime call. Spin briefly, then
   inflate to a queue of parked waiters. Keep recursion counts and
   condition-variable wait sets per monitor. Avoid convoys and lost
   wakeups. Make JOIN-THREAD wait on the target thread's exit,
   unparking only its joiners.

   This depends on real atomics (eg2-8n2): CAS, atomic increment and
   fences, lowered to LOCK CMPXCHG and LDAXR/STLXR or LSE.

5. Narrow locking and concurrent tables

   Allocate objects, not only conses, from per-thread buffers. Size
   them adaptively and bound the waste at refill, as HotSpot sizes
   TLABs. Most helpers should then need no global lock.

   Split the heap lock into named locks with a documented order,
   following Heap_lock, CodeCache_lock and Compile_lock. Never hold a
   lock across a safepoint, a park or a call into Lisp.

   Make the package system's symbol tables and other hot internal
   tables concurrent, with lock-free reads, following
   ConcurrentHashTable. Single-threaded FIND-SYMBOL and INTERN must
   return to their pre-threads cost.

   Keep user hash tables unsynchronized by default and support
   :SYNCHRONIZED, as SBCL does.

6. Compilation while threads run

   Install, promote, invalidate and reclaim generated code safely
   while other threads execute it. Install with handshakes or
   safepoints and dependency tracking, following nmethods and
   compiled-method dependencies. Retire the profile-counter freeze:
   hot shared code should reach T2 quickly and leave its counters
   behind, as tiered compilation does.

   Run optimizing compilation on dedicated compiler threads
   (eg2-dik.8). Serialize EVAL, COMPILE and LOAD that mutate global
   compiler state under a world lock. Bind the reader's package and
   readtable state per thread instead of mutating shared session
   fields.

7. Fibers as virtual threads

   Model fibers on Loom's virtual threads. A fiber mounts on a carrier
   thread and unmounts at a yield, sleep, park or blocking I/O. A
   fiber that holds a monitor or is inside native code is pinned. Run
   carriers from a shared work-stealing scheduler instead of fixed
   per-group threads. Support migration as docs/developer/concurrency.md
   describes (eg2-2ec.14, eg2-6zj).

8. Memory model

   Specify what racing Lisp threads may observe, following the Java
   memory model. Word-sized reads and writes of tagged values are
   atomic and never torn. Initialized objects are safely published.
   Special variables, symbol values and function cells follow defined
   rules. Locks and atomics provide happens-before. Document the model
   in docs/developer/concurrency.md.

   Emit the required barriers on weakly ordered targets: a store-store
   barrier before publishing a new object on arm64 and ppc64le, and
   acquire/release on caches and poll arming. Make newly installed
   code visible to other cores with instruction-cache synchronization
   (membarrier SYNC_CORE or equivalent) (eg2-ynwn.7).

9. Library safety

   Make every global table and cache in lisp/ and the resident
   compiler safe for concurrent use. This covers packages, hash
   tables, CLOS class tables, generic-function states and caches,
   method combination, the designator resolver cache, Gray-stream
   and socket one-time initialization, the readtable, *FEATURES*,
   documentation, gensym and random state. Use immutable snapshots
   published with one store where readers are hot. Use locks where
   updates are compound (eg2-ynwn.6).

IMPLEMENTATION ORDER

Use Beads as the authoritative dependency graph. The epic is eg2-ynwn.
File each numbered requirement above as a child issue with acceptance
criteria before starting it, and link existing issues (eg2-8n2,
eg2-2ec.14, eg2-dik.8, eg2-6zj, eg2-2wz, eg2-ynwn.5 through .11) as
dependencies.

Work in this order, keeping every intermediate state shippable:

1. Finish and merge the parallel-blocking branch: synchronized tables
   and the package lock.
2. Thread registry and LispThread (requirement 1), with thread states
   and the state-based safepoint synchronizer (requirement 2). Retire
   Team. Close the blocked-helper gap (eg2-ynwn.10).
3. Parker and per-thread wakeups (requirement 4, first half).
4. Atomics (eg2-8n2), then CAS-based monitors (requirement 4, second
   half). Replace the lock-based EGCL-EXT:CAS with real CAS.
5. Per-thread object allocation and split locks (requirement 5),
   including lock-free package table reads.
6. Handshakes (requirement 3), then code installation and promotion
   while threads run (requirement 6).
7. Library safety (requirement 9) alongside each step, then the
   world lock for the resident compiler.
8. Memory model and weakly ordered targets (requirement 8), validated
   on AArch64.
9. Fibers as virtual threads (requirement 7).

For each step, follow this cycle.

1. Read the corresponding HotSpot implementation. Write down the
   invariants it relies on and how EGCL will provide them.
2. Write a failing test first: a race, deadlock, lost wakeup or
   scaling regression that the step should fix. Use forced
   collections and high thread counts to make races likely.
3. Implement the smallest complete version. Keep unsafe Rust narrow
   and document the synchronization invariant of every shared field.
4. Run the full gates, including the stress tests below, and measure
   the affected workloads before and after.
5. Commit, push, open a pull request, wait for CI and squash-merge.
   Record the evidence in Beads.

VALIDATION

Maintain tests/threads as the multithreading gate and run it in CI.
Grow it into these categories:

- Semantics: joins, values, errors, names, liveness, per-thread
  special bindings, shared globals, timeouts, and interrupt and
  cancellation behavior.
- Races: concurrent INTERN, package creation, DEFCLASS, DEFMETHOD and
  redefinition while other threads dispatch, hash-table growth,
  removal and iteration, and printer, reader and FORMAT use from
  several threads.
- GC: forced and natural collections with many threads allocating,
  weak tables and finalizers under contention, threads parked in
  every state, and threads blocked in I/O and FFI during collections.
- Liveness: no lost wakeups, no deadlocks, bounded safepoint latency,
  and progress for every waiter.
- Stress: randomized schedules and repeated runs with high thread
  counts. Run under EGCL_GC_STRESS where available.
- Tooling: Rust tests for the registry, parker, monitor and safepoint
  state machine. Use loom-style model checking or ThreadSanitizer
  builds where practical.

Verify every claim on physical hardware for its architecture.
Distinguish QEMU results from hardware results.

PERFORMANCE OBJECTIVES

- Near-linear scaling of CPU-bound work up to the physical core
  count.
- Allocation-intensive scaling limited by memory bandwidth and
  collection, not by locks.
- Uncontended mutex acquire and release without a runtime call.
  Compare with SBCL and Java monitors.
- Single-threaded performance must not regress. Compare with
  single-threaded builds and record the cost of each change.
- Safepoint latency reported as percentiles. Measure separately the
  time to reach a safepoint and the collection pause.
- Report thread creation, park/unpark round trips, monitor handoff,
  handshake latency and lock contention profiles.

Compare scaling with SBCL threads, and where meaningful with
equivalent Java programs on HotSpot, on matched workloads. Follow
docs/developer/validation.md for statistical methodology.

Do not accept speedups caused by lost work, weaker synchronization,
skipped collections or eliminated checks.

ENGINEERING PRACTICES

Follow GOAL.md. In addition:

- Document the owning lock or the atomic protocol of every shared
  runtime field. A field without one is a defect.
- Never hold a Rust Mutex guard across a stack switch, park,
  safepoint or Lisp call.
- Prefer immutable snapshots published with one release store over
  fine-grained in-place updates of shared structures.
- Treat every data race in Rust or the runtime as a bug, even when a
  test passes.
- Keep the single-threaded fast paths fast. Gate multithreaded costs
  behind cheap checks or per-thread state.

ISSUE TRACKING

Follow GOAL.md. Track all work under eg2-ynwn and the linked issues.
Record HotSpot references, design decisions and measurements in the
issues.

GIT AND COMMIT POLICY

Follow GOAL.md and AGENTS.md, with one change for this goal. The
user has authorized committing, pushing branches, opening pull
requests and squash-merging them once CI passes, for multithreading
work. Use a branch per step. Never force-push shared branches or
rewrite published history.

Use the commit format in GOAL.md, with the subsystems threads,
fibers, gc, runtime, clos, compiler or docs as appropriate.

AUTONOMY AND CONTINUITY

Follow GOAL.md. Report progress after each merged step: what changed,
the measurements, and the remaining gaps. Ask before decisions that
change public API, saved-image compatibility or default runtime
behavior beyond what this document describes.

DEFINITION OF DONE

The goal is complete when EGCL:

- Runs Lisp threads in true parallel on one heap on x86-64 and
  AArch64 Linux, verified on physical hardware.
- Uses a per-heap thread registry, explicit thread states, a
  state-based safepoint protocol and per-thread handshakes. Threads
  in native code or blocked do not delay collections.
- Provides parked waits with per-thread permits, and CAS-based
  monitors whose uncontended acquire makes no runtime call.
- Provides real atomics (CAS, atomic increment and decrement, fences)
  and a documented memory model.
- Allocates objects and conses from per-thread buffers. It uses
  named, ordered locks instead of one heap lock, and concurrent
  symbol tables with lock-free reads.
- Installs, promotes and invalidates compiled code while threads run,
  with no counter freezing.
- Keeps its library and resident compiler safe under concurrent use,
  with the documented exceptions that SBCL also leaves to the user.
- Runs fibers as virtual threads on a shared carrier scheduler.
- Passes tests/threads, the stress suite and all existing gates in
  CI, with no known data races.
- Meets the scaling and single-thread performance objectives, with
  reproducible evidence.
- Has accurate documentation in docs/developer/concurrency.md.

Report unmet criteria honestly. Continue until they are resolved or a
concrete external blocker prevents progress.

Begin implementation now.
```
