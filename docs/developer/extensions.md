# Implementation plan for eight runtime extensions

The [Evergreen audit](evergreen.md) identifies source evidence and library fixtures. This document defines eg2 behavior and acceptance tests. The Beads IDs own implementation status. All interfaces below are proposals. Keep the small x86-64 performance experiment independent of these integrations.

## Decisions before freezing shared formats

| Boundary | Required design decision | Consumer |
|---|---|---|
| Callable and class layout | Uniform callable prefix, stable class identity and versioned layouts | MOP, guarded dispatch, debugger |
| Heap descriptors | Strong, weak and conditional fields, movable identity keys, atomic store barriers | Weak tables, finalizers, CAS |
| Shared core IR | Explicit atomic effects and safepoints, source spans and expansion origins | Both tiers, editor tools |
| Reader and FASL | Separate package identity from local spelling, record compile and runtime dependencies | Package nicknames, saved applications |
| Scheduler | Ownership of pending I/O, cancellation and fiber-local dynamic state | Gray streams, sockets, editor sessions |
| Code registry | Versioned source locations, retained core and explicit reachability edges | Images, shaking and live debugging |

Run early unit fixtures without external libraries. Then use Evergreen's pinned library revisions from docs/library-forks.md in isolated build directories. Introduce :eg2 selectors only where interfaces match. Exercise template-only, optimized and forced deopt modes. Preserve the ABI and FASL tests as independent gates. No extension may rely on the SBCL host still being present.

## 1. Metaobject protocol — eg2-9ts

**Bootstrap status.** The [class table](../../lisp/classes.lisp) creates
identities before filling metaclass and direct superclass links. It
covers an initial set of built-in classes and the metaclasses needed
by UIOP. FIND-CLASS, CLASS-NAME, metaclass tests and SUBTYPEP on
two class objects use these identities. CLASS-OF covers class objects
and a subset of primitive values. User classes, structure and condition
registration, class redefinition and integration with generic dispatch
are still open.

**Build.** In lisp/mop.lisp bootstrap CLASS, STANDARD-CLASS, FUNCALLABLE-STANDARD-CLASS, slot definitions, generic functions and methods as identities before filling links. Implement CLASS-DIRECT-SUPERCLASSES, CLASS-PRECEDENCE-LIST, CLASS-SLOTS, CLASS-DIRECT-SLOTS, SLOT-DEFINITION-NAME, GENERIC-FUNCTION-METHODS and method specializer and qualifier accessors. Reject premature finalized-layout queries. Add FINALIZE-INHERITANCE, COMPUTE-CLASS-PRECEDENCE-LIST, COMPUTE-SLOTS and COMPUTE-EFFECTIVE-SLOT-DEFINITION. Run user methods outside publication locks.

**Dispatch.** Implement SLOT-VALUE-USING-CLASS and its setter, SLOT-BOUNDP-USING-CLASS, SLOT-MAKUNBOUND-USING-CLASS, COMPUTE-APPLICABLE-METHODS, COMPUTE-EFFECTIVE-METHOD, COMPUTE-DISCRIMINATING-FUNCTION and SET-FUNCALLABLE-INSTANCE-FUNCTION. Preserve method combination, EQL specializers, argument precedence and CALL-NEXT-METHOD. Callable instances point to the ordinary Lisp entry with their own identity. Use an indexed slot fast path only for layouts whose access protocol is proven standard.

**Mutation.** Build candidate layouts and method tables off to the side. Validate superclass and method revisions before publishing. Invalidate affected subclasses, effective method caches, inlined assumptions and OSR targets via the [tiering rendezvous](tiering.md). Instances retain their old layout until updated. Make migration single-owner and reentrant-safe, preserve shared slots, and invoke UPDATE-INSTANCE-FOR-REDEFINED-CLASS exactly once on successful migration. Never hold a class write lock across Lisp callbacks.

**Pass when** closer-mop can inspect a custom metaclass, a virtual slot intercepts reads and writes, a callable instance changes behavior without changing identity, and a parked optimized caller observes a replaced method. Force GC during migration and test two workers racing to update one instance.

### Bootstrap generic functions

[The cross-compiler](../../compiler/bootstrap/generics.lisp) compiles each
method in its defining source session. The final unit gets one ordinary
native entry per generic function with a quoted method table. A later
definition with the same qualifier and specializers replaces the earlier
row, including across provider files. The table is immutable during
execution. The entry and methods use the normal function linkage slots.

[Target Lisp](../../lisp/mop.lisp) orders applicable methods against actual
class precedence lists, comparing required arguments in the declared
order. EQL matches take precedence over applicable class specializers.
Around methods wrap the before, primary and after sequence. After
methods run least specific first on normal return and preserve every
primary value. A lexical continuation holds the remaining methods and
the original argument list. Replacement arguments must preserve the
ordered applicable methods. The continuation may escape in a closure.

Only required arguments participate in dispatch. The generic signature
records the optional count, rest or keyword policy and declared keyword
names. Each method retains its own defaults and supplied-p parameters.
Before running any method, dispatch checks keyword names against the
generic and all applicable methods, including auxiliary methods. The
ordinary method binder accepts the resulting union without appending
a synthetic argument to the rest list. Replacement arguments pass the
same check. See [CLHS 7.6.4](https://www.lispworks.com/documentation/HyperSpec/Body/07_fd.htm)
and [7.6.5](https://www.lispworks.com/documentation/HyperSpec/Body/07_fe.htm).

The bootstrap supports condition classes, user classes, a subset of
built-in classes and constant EQL specializers. It computes the order
on each invocation. Live method mutation, cache invalidation and user
method combinations still require the MOP above. See eg2-9ts.2 for
lexical next-method functions and expansion-time availability.

## 2. Weak pointers, tables and finalizers — eg2-bvg

**Build.** In runtime/src/weak.rs give weak fields dedicated layout descriptors. Expose MAKE-WEAK-POINTER, WEAK-POINTER-VALUE returning value and alive-p, FINALIZE and CANCEL-FINALIZATION. A live NIL is distinct from a cleared pointer. Register weak tables with the collector without retaining unreachable tables. Use the stable identity side table from the [representation contract](representation.md).

**Collection.** Compute ordinary strong reachability first. For each reachable table apply the following rules repeatedly until no new referent becomes live. Cycles with no external source of liveness must not bootstrap themselves.

| Weakness | Conditional tracing and entry retention |
|---|---|
| :key | A live key retains its value. Otherwise remove the entry. |
| :value | A live value retains its key. Otherwise remove the entry. |
| :key-and-value | Keep only when both are independently live. Trace neither through this entry. |
| :key-or-value | Either independently live member retains the other. Remove if neither is live. |

Process old weak owners during minor collection. Treat uncollected old referents as conservatively live until a major cycle. Remember weak edges separately from strong card scanning. Forward surviving references, clear dead pairs and update counts before resuming mutators. Never use user hashing functions under the collector lock.

**Finalization.** Root callback closures without a strong registration edge to the subject. Warn that capturing the subject in a closure keeps it alive. Queue dead registrations once, run callbacks on a normal Lisp fiber after GC, and isolate errors so subsequent callbacks still run. Race cancellation against dequeue with a single state transition. Cancellation wins until callback execution begins. Specify :dont-save for process-local resources and require explicit close for deterministic release.

**Pass when** forced minor and major collections cover all four modes, a value-to-key cycle, a chain needing multiple tracing passes, NIL, identity after copying, a cancelled callback, nested GC during callback and at-most-once execution. Exercise trivial-garbage with a dedicated eg2 adapter. Evergreen's adapter leaves some weak pointer cases unsupported.

## 3. Atomic operations — eg2-8n2

**Build.** In lisp/atomics.lisp expand (cas place expected desired), ATOMIC-INCF and ATOMIC-DECF through registered place expanders. Support cons fields, simple vector elements, shared global cells and proven ordinary instance slots. Reject arbitrary SETF expanders and virtual slots unless they provide an atomic protocol. Evaluate place subforms, expected value and replacement exactly once in order. CAS compares tagged identity and returns the observed old value. Specify and test old-value arithmetic wrappers separately from new-value variants.

**Lower.** Add atomic load, store, compare-exchange and fence nodes with explicit memory effects. Start sequentially consistent. Define shared mutable locations with atomic storage in Rust. Require compatible accesses on all paths. Emit locked CMPXCHG on x86-64 and appropriate acquire/release exclusive loops plus ordering barriers on AArch64. Select optional LSE instructions only after feature validation. Keep the destination object rooted, recompute interior addresses after polls and forbid a safepoint between a successful pointer update and the card barrier. A failed exchange does not dirty the card. Poll outside bounded retry batches. Never replay a committed operation on deopt. Atomic arithmetic validates the supported range before commit and reports overflow without partial mutation.

**Pass when** multiworker counters are exact, a failed CAS returns the observed value, place side effects occur once, a successful old-to-young store survives a minor collection, and contention cannot starve GC. Run publication litmus tests on physical Arm and x86 machines and the atomics port. Distinguish object identity from ABA protection in lock-free consumers.

## 4. Gray streams — eg2-ccr

**Build.** In lisp/gray.lisp define fundamental stream, input/output, character/binary and combined classes. Implement STREAM-READ-CHAR, STREAM-UNREAD-CHAR, STREAM-READ-CHAR-NO-HANG, STREAM-LISTEN, STREAM-WRITE-CHAR, STREAM-READ-BYTE, STREAM-WRITE-BYTE, element type, open state, close, position, column, clear, finish and force operations. Use positional (stream sequence start end) generics for STREAM-READ-SEQUENCE and STREAM-WRITE-SEQUENCE. Provide scalar fallbacks without recursive calls through public CL wrappers.

**Dispatch.** Route CL operators through these methods for extensible streams. Preserve EOF versus temporarily unavailable data, unread state, partial reads and exact sequence return conventions. Use specialized bulk paths only behind standard-layout and method-version guards. Pin no moving buffer across a park. Retain decoder state when a multibyte character spans reads.

**Pass when** a user-defined character stream supports READ and FORMAT, binary short reads return the correct ending index, nonzero slices and zero-length writes preserve neighboring elements, and CLOSE with :abort releases resources. Run trivial-gray-streams and a chipz decompression round trip. Test cancellation on a parked socket-backed method after section 7.

## 5. Package-local nicknames — eg2-2zl

**Build.** Store each owning package's local-name map to stable target package identities and maintain a reverse index. Implement ADD-PACKAGE-LOCAL-NICKNAME, REMOVE-PACKAGE-LOCAL-NICKNAME, PACKAGE-LOCAL-NICKNAMES, PACKAGE-LOCALLY-NICKNAMED-BY-LIST and DEFPACKAGE :LOCAL-NICKNAMES. Install the same semantics in the [bootstrap reader](bootstrap.md). Resolve local spellings relative to the current package before global lookup. Reject conflicting local replacements unless explicitly resolved. Protect reserved aliases and warn on shadowing global names. Make repeated identical definitions idempotent.

**Mutation.** Invalidate name caches by owner and package graph version. Rename preserves the target identity. Deletion removes incoming and outgoing mappings. Readable printing uses a local spelling only when rereading from the current package resolves the same symbol. Serialize identity and ordered alias actions. FASL symbol references must never silently retarget because the loading package has a different nickname.

**Pass when** two packages use the same nickname for different libraries, escaped names round-trip, compile and load occur under different *PACKAGE* bindings, and deletion, rename and restore invalidate stale lookups. Exercise UIOP package operations and a two-file ASDF system.

## 6. Saved images and tree shaking — eg2-a14

**Build in two stages.** First save an unpruned world. At a coordinated quiescent point stop compiler admission, join compilation, complete GC and reject unsupported live foreign resources or active user stacks with a named diagnostic. Persist the graph of objects, packages, definitions, literal identities, type layouts, load state and relocatable native code. Never serialize OS threads, raw addresses, locks, active stack PCs or obsolete optimized assumptions. A saved image captures completed initialization. Restoring must not rerun FASL load thunks. Recreate workers and resource bindings through ordered restore hooks.

Then add a reachability pass rooted at application entry, declared exports, restore hooks, foreign callbacks, methods, retained condition paths and explicitly declared dynamic lookup names. Traverse code-to-literal, callable, class, lexical closure, relocation, IR and dependency edges. Give each retained object a reason path. Keep weak edges weak. If reflective reachability is unknown, retain the relevant namespace or fail a requested strict shake with a diagnostic. Keep shared IR and baseline resume data for every retained optimizable body. Strip compiler tooling only in an explicitly restricted delivery mode.

**Pass when** an unshaken image and standalone shaken application produce identical output, callback and restart behavior from an empty working directory with source absent. Include embedded resources, cyclic literals, dynamically selected functions, weak references and a restored macro. Measure executable bytes, resident memory and process-to-first-result on glibc, musl and Windows. Run the [FASL gate](validation.md#fasl-load-through-first-use) independently without the workload in a saved image.

### Delivery options and staged shaking

**Done.** `SAVE-LISP-AND-DIE` accepts `:STRIP-DOCSTRINGS T`. Every
docstring lives in one place: the registry's EQUAL documentation table,
or the sixth field of a package descriptor that no lookup has
materialized yet. DEFUN and DEFVAR do not record docstrings today, so
the table holds package documentation and `(SETF DOCUMENTATION)` values.
Under the registry lock, the save clears the table and replaces each
pending descriptor with a copy whose documentation field is NIL. It then
pushes `:EGCL-NO-DOCSTRINGS` onto `*FEATURES*`, so the saved image
reports the omission. The process ends after the save, so changing the
live tables is safe. `tests/selfhost/application.py` saves with and
without the option and checks DOCUMENTATION and `*FEATURES*` in each.

Miser's stripper taught three rules. EGCL keeps all three.

1. **Errors still report.** A stripped image must still print
   unhandled errors, TYPE-ERROR and FILE-ERROR without extended FORMAT
   or the pretty printer. EGCL's batch reporter already prints
   `egcl: unhandled TYPE-ERROR: The value ... is not of type LIST` from
   a saved application. Before any pass removes FORMAT directives, the
   printer or CLOS reporting, give each standard error class a plain
   report built from `WRITE-STRING` and `PRIN1`. Test it in a shaken
   image with the removed facility absent.
2. **Record each removal as a feature.** Each stripped facility pushes
   `:EGCL-NO-<FACILITY>` onto the saved `*FEATURES*`, as
   `:EGCL-NO-DOCSTRINGS` does. Code then tests `#-egcl-no-compiler`
   rather than `FBOUNDP`, because a removed facility can leave an
   error-signaling stub.
3. **One option per facility.** Give `SAVE-LISP-AND-DIE` a keyword for
   each removable facility. Levels can come later as shorthands.

The next options, in order:

| Option | Feature | Removes | Precondition |
|---|---|---|---|
| `:strip-source-locations` | `:EGCL-NO-SOURCE-LOCATIONS` | Recorded source paths and form positions | Gather every place that records a definition's source into one table, as the documentation table does for docstrings. |
| `:strip-debug-info` | `:EGCL-NO-DEBUG-INFO` | Lambda lists, local names and the registry rows debugger views use | Keep the frame maps GC and unwinding need. |
| `:strip-compiler` | `:EGCL-NO-COMPILER` | The resident compiler, T2 worker and IR retained for promotion | FASL loading must not need the compiler. Turn off promotion. `EVAL` and `COMPILE` signal an error. |
| `:shake t` | `:EGCL-NO-<NAME>` per dropped namespace | Unreachable definitions, as described above | Every option above, and an explicit list of names the program finds at run time |

The image writer refuses to save a session with dynamic function
linkage. Today only `--cold-file` programs can save. Lifting that
restriction (saving from the REPL or after `asdf:load-system`) comes
before any shaking, because real applications are built that way.

## 7. Fiber-aware I/O — eg2-6zj

**Build.** Use nonblocking sockets and a readiness service: epoll on Linux, and on Windows the AFD driver's readiness polls completing through a completion port, as OpenJDK's `WEPollPoller` does. Readiness rather than overlapped transfers keeps Lisp buffers out of the kernel on both (docs/developer/sockets.md). Use a bounded blocking service for DNS, ordinary files and other calls without a reliable asynchronous path. Start with reads, writes and timers, then accept/connect, subprocess pipes, deadlines and cancellation. Keep synchronous Lisp APIs. Only the waiting fiber parks.

**Race protocol.** Key each wait by resource generation, operation ID and fiber park generation. Attempt the operation, register interest and retry before parking to close the lost-wakeup window. Completion, timeout, cancellation and close compete for one terminal result. On Windows retain each poll's native block through actual completion even when cancellation wins. Deliver at most one wakeup and discard stale events after descriptor reuse. Keep offsets for partial writes. Use monotonic deadlines. Never hold a runtime lock through a blocking call or expose a movable object as a native buffer.

**Pass when** one worker progresses a heartbeat, timers and many simultaneous socket pairs even while another fiber waits on DNS or subprocess output. Race close with readiness and timeout, force relocation on every park and verify cleanup once, no leaked registrations and bounded queue growth. Integrate usocket and Gray streams. Record throughput, worker occupancy and p99 wake latency.

## 8. SLIME and SLY — eg2-ayg

**Build.** Define one Lisp tooling service over the [versioned code registry](tooling.md). Expose evaluate, compile-region, completion, arglists, documentation, source lookup, cross-reference, inspection, threads and fibers, interrupt, frame locals and restart invocation. Version stop handles by execution, stop generation and frame ID. Retain source buffer name, offset and revision through expansion, FASLs and inlining. Use a per-session package, readtable, stream and dynamic environment. Invalidate handles on resume. Never evaluate arbitrary Lisp while the scheduler or GC owns the stopped world.

Implement Swank first and Slynk second as adapters to the same service. Use explicit opt-in local sessions and no automatically enabled listener. Keep editor transport separate from the stopped fiber. Execute restart selection in the original signaling context. Deliver interrupts at permitted polls and display optimized-out values explicitly.

**Pass when** scripted sessions for each editor connect locally, compile a region, navigate to the original buffer through macro expansion, inspect a closure, interrupt a hot loop, select a restart and resume. Redefine a function with its old frame still active. Require correct source for both versions, rejection of stale handles, and clean disconnect while debugging or parked.
