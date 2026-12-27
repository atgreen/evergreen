# Close Evergreen Common Lisp’s execution gap with SBCL

```text
/goal Read GOAL.md and follow it. Start with a fresh measurement of current
main and a verified count of deoptimizations. Use retired instructions
on a pinned core to choose changes. Prioritize the generated code and
runtime boundary, then standard library call sites. Continue through
verification and reporting until the goal is met or genuinely blocked.
```

Make ordinary, undeclared Common Lisp competitive with optimized SBCL on
x86-64 Linux. Match and then beat SBCL on the warmed CL-JSON round trip.
Demonstrate that the same improvements help independent programs. Keep
only T1 and T2. Preserve safety, full Lisp semantics and the release
requirements below. Never recognize benchmark names, inputs or checksums
in the compiler, runtime or library.

The original milestones were to halve CL-JSON time from `eeef5066` and
then get within 2× of SBCL. Preserve the evidence for both. The
comparison at `c4fcb0cb5` measured 2.553 s for EGCL and 1.432 s for SBCL,
a ratio of 1.78×. Establish a fresh baseline before changing code.

## 1. Make the instruction breakdown the scoreboard

Work exclusively in `build/t2-numeric-review` on `perf/t2-numeric-review`.
Set `TMPDIR`, `TMP` and `TEMP` to an existing disk-backed directory under
that worktree before running tools. Never write to `/tmp`. Check free space
before builds and profiles and monitor it during long runs. Preserve raw
results and unrelated changes.

Read `AGENTS.md`, run `bd ready` and `bd prime`, and inspect the latest
checkpoint, relevant issues and [application report](bench/apps/README.md).
Fetch `origin/main`, record its full SHA and build that exact revision
first. Keep any measurement tooling separate from the code under test.
Use the same harness on main, the parent of a proposed change and the
candidate. Record any differences between the branch and main.

### One command at every milestone

Turn the [extra instructions by location table](bench/apps/README.md#two-large-sources-of-extra-work)
into a reproducible script under `bench/apps/`. Reuse the suite definitions
and measurement boundaries in `run.py`. Document one command to run the
suite and write the tables, plus a replay mode for archived per-run data. Test the
aggregation against known counts, missing events and unmatched samples.

For every workload, show EGCL, SBCL, EGCL minus SBCL and the change from
the previous accepted build. Record the following per completed workload.

| Measure | Required detail |
| --- | --- |
| Retired user instructions | Total, per-thread scope, and excess by location |
| Retired calls | Total and estimated source-to-destination counts for generated and native code in both directions, including calls within each group |
| Allocation | Bytes allocated during the measured work, with the counter definition and scope for each implementation |
| Branches | Retired branches, misses and miss rate |
| Tier activity | Installed hot tiers, promotions, invalidations, recompilations and actual deoptimizations |
| Elapsed time | Unprofiled repetitions, median and spread as a secondary check |

Partition instruction estimates once, using the same rules on both systems.

1. Runtime helpers and external libraries, including their own stack traffic.
2. Generated stack loads and stores, with the move classification documented.
3. Generated comparisons, tests and conditional branches.
4. Generated calls, returns and frame operations.
5. Other generated instructions.
6. Unresolved locations and the sampling residual.

Reconcile the rows with the hardware total. Break out helper families,
hot caller/callee pairs and generated tiers. Distinguish direct counts
from estimates based on instruction samples or sampled branch histories.
Keep unknown destinations visible. Report missing counters, multiplexing,
lost samples and uncertainty. Never turn an unavailable count into zero.

### Check for deoptimization on every EGCL workload

Separate setup, warmup and the measured interval. Verify that counters
cover every relevant thread and return boundary. The runtime reports
`deopts-at-return` once per returning invocation with exits. Sum the event
**values**. Check the `dropped` field and ensure the invocation returns
before collection stops. If an invocation spans phases, or the thread-local
4,096-event buffer loses data, use phase-local counter deltas at the exit path.

Prove the measurement with a deliberate failed speculation and a stable
control. Report exits per workload and phase, including verified zeros
or an explicit unknown. A stable code map, a guard instruction or a
branch miss cannot establish whether a side exit ran. For nonzero counts,
identify the function, guard, reason, T1 resume point and frequency.
Check for repeated exits, recompilation and lost T2 execution. Verify
exactly-once effects on both sides of calls, including OSR and GC.

### Run matched comparisons on the shared machine

- Use release builds, default automatic promotion and optimized SBCL.
  Match input, work, declarations, safety, library versions and warmup.
  Record compiler settings, CPU, affinity, heap and GC configuration,
  event names, thread scope, commands, revisions and raw repetitions.
- Pin the application to the same physical core for each paired run.
  Alternate run order. Account for compiler and GC workers separately
  and consistently. Check for interference on the core and its sibling.
  Follow [the validation protocol](docs/developer/validation.md). Use separate
  passes for counters, profiling, intrusive diagnostics and clean timings.
- Warm both systems. Validate the installed hot application and library
  bodies before and after the interval from `BENCH-READY` to `BENCH-DONE`.
  Exclude tier changes from steady-state comparisons and disclose T1
  holdouts. Verify the eight Babel converters. Label forced tiers as
  diagnostics. Keep cold startup, compilation and first use separate.
- Preserve the CL-JSON workload and checksum. It builds 20,000 records,
  encodes and decodes them and sums their IDs, five times. Attribute
  each phase separately in a diagnostic run. Include Babel UTF-8/16,
  CL-PPCRE and every other application suite entry in each milestone.
- Keep allocation bytes in the engineering scoreboard. Keep the public
  application charts speed-only. Omit RSS and peak memory sampling.

## 2. Redesign the boundary between generated code and the runtime

Treat this and the call-site work in section 3 as the leading candidates.
Use the fresh breakdown to set the order within them. The old CL-JSON
estimate was about 95 million native-to-native calls versus 17 million
in SBCL. Drive that count toward SBCL's level while reducing total
instructions. Track generated-to-native calls separately.

Rank the 15–20 hottest runtime entry points by attributable instructions.
For each, record its callers, call count, common case, slow cases, work
SBCL performs, and estimated removable instructions. Decide whether to
emit the common case inline, use a shared stub or retain a runtime call.
Document the reason and verify the installed code. Avoid double counting
nested helpers when estimating savings.

Start with handler and restart setup. Compare SBCL's stack record setup
with EGCL's full call chain on the same successful path. Determine what
can be installed and removed without a call. Test signaling, unwinding,
nested handlers, restart invocation and GC. Apply the same analysis to
dynamic reads, binding and unbinding, allocation, argument packets and
symbol lookup. Account for existing thread slots and direct binding slots.
Use one design across both tiers for the ABI, roots, barriers, exceptional
paths and fallback. Land independently testable changes.

## 3. Specialize standard library calls at the call site

Inspect the actual lowering of `(rassoc x alist)` through wrappers,
keyword parsing and the selected worker. Distinguish sites already
specialized to `%RASSOC-EQ` from those still paying for generic dispatch.
Explain which facts the compiler loses and where a rewrite can retain them.

Build reusable call-site rewrites for ASSOC, RASSOC, MEMBER, FIND,
POSITION, GETHASH, constant-control-string FORMAT and CONCATENATE.
Prioritize common argument shapes with known defaults or constant
keywords. Share workers and keep the general path for uncertain cases.
Show the eliminated work in installed assembly and in application counts.

Test left-to-right evaluation exactly once, duplicate and unknown
keywords, default tests, :KEY, :TEST and :TEST-NOT, errors, multiple
values, sequence types and stream effects as applicable. Respect lexical
bindings, NOTINLINE and redefinition rules. Use differential tests with
SBCL and examples outside the benchmark suite.

## 4. Improve T2 code quality before expanding promotion

Reproduce the reported doubling of branch misses with broader T2
coverage. Compare T1, default promotion and broader promotion on matched
inputs. Record which functions changed tier. Isolate application and
library promotion, then compare the same hot bodies. Locate the extra
misses in the installed code. Test guard frequency, actual exits,
indirect calls, code layout and branch direction separately. Explain
why CL-PPCRE benefited where other workloads did not.

The old estimate of 3.2 billion excess generated stack moves includes
more than spills. Classify the hot moves by cause, including argument
passing, frame setup, root materialization, register shuffles and
spill/reload pairs. Compare live ranges and register assignments with
SBCL. Fix the largest proven cause. Expand coverage only when the newly
promoted code earns its cost against T1 in the application scoreboard.

## 5. Audit library algorithms and broaden the suite

Recheck the historical package-search gap of roughly 15× in instructions.
Trace collection, copying, sorting and traversal after the package-walk
changes. Compare work per element and scaling with SBCL. Look for
avoidable passes, repeated lookup and intermediate objects across the
library. Verify behavior on mutation, early exit and errors.

Add independent real workloads beyond CL-JSON, Babel and CL-PPCRE, for
example package and symbol traversal, CLOS-heavy dispatch or stream
processing. Establish their inputs, correctness checks and baselines
before tuning. Include them in the same milestone command.

## How to select and verify a change

1. Start with matched EGCL and SBCL application flamegraphs. Follow the
   widest stacks from callers to callees. Ask at each edge why the child
   runs, how often, and whether SBCL avoids it. Compare the installed
   instruction sequences side by side at the first divergence. Retain
   JIT maps, tier labels and unresolved samples. See [runtime tools](docs/user/runtime-tools.md).
2. Rank causes by recoverable whole-workload instructions and recurrence
   across applications. Predict which calls, instructions or allocations
   will disappear. Change one cause and add source-level regression tests.
3. Iterate quickly with a paired pinned-core run of the affected workload
   and an independent control. Repeat enough to separate the change from
   run variation. Reject a result that merely moves work between buckets.
   A microbenchmark can diagnose a cause but cannot qualify a change.
4. Keep a performance change only with a reproducible reduction in total
   retired instructions, unchanged results and no unexplained material
   regression in independent workloads. Investigate conflicting elapsed
   results. Timing alone cannot qualify a change. Demonstrate a gain in
   a second application before claiming a general win.
5. At each milestone rerun the full scoreboard, regenerate affected
   profiles and update the speed charts. Put the latest revision and
   date first. Preserve historical data under clear labels. Report
   measured wins, regressions, uncertainty and remaining gaps in plain
   language. Record rejected experiments and their evidence in Beads.

The performance target requires repeatable warmed results against SBCL
with matching semantics, an explanation of the remaining instruction
gap and independent validation. Use elapsed time to verify any claim
about speed or parity. Continue past intermediate milestones when this
goal is active. Honor explicit pauses.

## Project and release requirements

The following requirements remain in force throughout the investigation.
Use the T2 catalog to check correctness and coverage when the scoreboard
points to a specific cause. The investigation above sets the work order.

### Project identity

The implementation is called Evergreen Common Lisp.

- Executable: egcl
- LISP-IMPLEMENTATION-TYPE: "Evergreen Common Lisp"
- Implementation feature: :EGCL in `*FEATURES*`
- Implementation-specific package prefix: EGCL
- Foreign function interface package: EGCL-FFI

eg2 is the development repository name. Avoid introducing eg2 as a
public implementation identity. Preserve existing Beads identifiers.

### Architectural requirements

Preserve the following fundamental design decisions.

1. Native execution

   T1 is an extremely fast template-based native compiler.
   T2 is an optimizing SSA compiler supporting profile-guided
   optimization, speculative specialization, guarded inlining,
   deoptimization and on-stack replacement.

   Both tiers generate native machine code and share one calling
   convention. Ordinary calls between tiers must have essentially
   the same cost as calls within a tier.

   Emit machine bytes, relocation records and maps directly in the
   compiler for every supported ISA. Keep assembly listings optional.
   Use external assemblers for independent tests and platform build
   inputs only. Support in-process DISASSEMBLE for both tiers using
   the installed bytes and their matching metadata.

   Do not introduce a bytecode execution tier or interpreter as a
   shortcut to implementing the native compiler.

2. Runtime and ABI

   Implement the runtime in Rust and the compiler and standard
   library in Common Lisp wherever practical.

   Use a single native stack shared by Lisp and Rust on each fiber.

   Follow the versioned ABI, representation and target specifications.
   Preserve efficient register use, caller-saved managed registers,
   multiple values, precise stack maps, non-local control transfer,
   dynamic bindings, closures, callable instances and foreign calls.

   Every optimization must preserve Common Lisp semantics, including
   observable effects during deoptimization and OSR.

3. Memory management

   Implement precise generational garbage collection with a copying
   nursery, remembered sets, write barriers and safepoints.

   Support stable object identity, weak references, weak hash tables,
   finalization, pinning and GC-aware atomic operations.

   Design allocation and collection for real allocation-intensive
   Lisp workloads.

4. Adaptive compilation

   Run optimizing compilation on dedicated native compiler threads
   while application threads continue executing baseline code.

   Support safe installation, invalidation and reclamation of
   generated code. Handle function redefinition, method changes,
   class redefinition and invalidated speculative assumptions.

   Preserve strict floating-point semantics across tiers and hosts.

5. Bootstrap and compilation

   Build a real cross-compiler hosted initially by SBCL.

   Maintain explicit separation between host and target environments.
   Implement the target reader, macro expansion, compiler macros,
   compile-time evaluation, EVAL-WHEN, source transforms and inline
   information according to docs/developer/bootstrap.md.

   Generate the cold image on the bootstrap host.

   Generate reusable cross-compilers that run on the host and emit
   native code and FASLs for an explicitly selected target. Support
   this workflow first from SBCL and then from self-hosted EGCL.

   By R3, provide a documented, reproducible command on x86-64 Linux
   that builds a complete AArch64 Linux egcl executable and its cold
   image. Cross-build and link the target runtime. Run all build-time
   Lisp on the host using the target ABI, features and object layout.
   The build must work without an emulator or access to target hardware.
   By R4, cover both glibc and fully static musl distributions.

   Achieve self-hosting and compare normalized cross-compiled and
   self-compiled output. Investigate every unexplained difference.

   Provide native FASLs containing directly usable template-generated
   machine code, relocations, metadata and portable core IR for
   subsequent optimization.

6. Platforms and concurrency

   Design for x86-64 and AArch64 from the beginning.

   Support Linux with glibc, fully static Linux builds using musl,
   and Windows x86-64.

   Implement native threads and migratable M:N fibers, fiber-local
   dynamic bindings, synchronization primitives and fiber-aware I/O.

   Maintain platform abstraction boundaries without imposing
   unnecessary overhead on common execution paths.

7. Common Lisp and ecosystem

   Implement ANSI Common Lisp, including the full condition and
   restart system, CLOS, the Metaobject Protocol, Gray streams,
   package-local nicknames, compiler macros and interactive
   development facilities.

   Preserve compatibility with the existing Evergreen EGCL-FFI API
   wherever practical so that its CFFI port can be reused.

   Support ASDF, real Common Lisp libraries, saved images,
   application delivery and tree shaking.

   Provide introspection, profiling, source-level debugging, DWARF,
   GDB JIT integration, platform unwind information and the facilities
   needed by SLIME and SLY.

### T2 optimization coverage

Use this catalog to assess coverage when profiles point to generated
code. A closed issue establishes the scope demonstrated by its tests.
Check generality on new callers. Give particular attention to guarded
inlining and escape analysis where call and allocation costs warrant
them. Track correctness blockers independently of performance rank.

1. Enable automatic T2 promotion by default (eg2-tree9). Run plain
   make and start target/release/egcl with no tiering flags or special
   environment. Verify background promotion for hot REPL definitions
   and functions loaded from FASLs. Check the installed tier, cold
   startup, worker memory, quiet output, environment access, fallback
   to T1 and an explicit opt-out.

2. Generalize type inference and propagation (eg2-67o66). Carry proven
   types, ranges and layouts through branches, joins, loops and local
   calls. Test declared and undeclared inputs. Verify that successful
   guards remove redundant checks and that alternate entries, including
   OSR, cannot bypass a required check.

3. Integrate speculative inlining into the ordinary background compiler
   (eg2-dik.7). Inline profitable local calls and stable profiled global,
   closure and method targets. Respect NOTINLINE and code size budgets.
   Redefine an inlined callee and verify invalidation, nested frame
   reconstruction and exactly-once effects.

4. Implement global value numbering and eliminate redundant checks
   (eg2-a4l8t). Reuse equivalent computations when the earlier result
   dominates the use. Verify repeated arithmetic and reads across
   branches. Test intervening writes, aliases, calls and numeric traps.

5. Eliminate dead computations and stores (eg2-mia0k). Remove unused
   pure results and provably unobservable writes. Test conditions,
   multiple values, GC roots and barriers, unwind-visible values and
   values needed only to reconstruct a frame.

6. Extend escape analysis and scalar replacement (eg2-d5a3). Eliminate
   temporary objects when their fields suffice. Use stack storage where
   lifetime permits. Measure allocations and verify identity, captured
   references, moving GC and materialization on deoptimization.

7. Generalize loop optimization (eg2-30bs7). Hoist invariant work,
   simplify induction variables and eliminate proven bounds checks.
   Test zero trips, non-unit strides, mutation, overflow, polls and OSR.

8. Adapt recompilation to changing profiles (eg2-t71qg). Attribute
   guard failures to sites, revise assumptions and bound retries.
   Switch operand types repeatedly, then stabilize them. Verify that
   execution avoids deoptimization loops and profitable code recovers.

9. Keep numeric values unboxed (eg2-ewx3q). Carry raw integers and
   floats through joins, loops and inlined calls. Check allocation and
   spills, strict FP behavior, overflow, boxing at ABI boundaries and
   recovery of tagged Lisp values on exits.

10. Add automatic SIMD vectorization (eg2-cyihc). Prove independence
    or guard against aliasing. Inspect the installed vector loop and
    test scalar fallback, CPU feature selection, overlapping arrays,
    short inputs, tails and floating-point exceptions.

### Validating each T2 optimization

Exercise each change through the default compiler on source-level Lisp.
Use forced tiers and hand-built Core to isolate failures. Keep the
register-move regression (+ (- 7 x) 7) as a check for needless trips
through RAX and verify that overflow recovery retains the operands.

Vary constants, operand order, control flow and live ranges. Verify
that the compiler uses data flow and liveness to make its decision.
Test counterexamples where a value remains live, a guard fails or an
effect prevents the transformation. Check register coalescing, live
range splitting and instruction selection where warranted. Verify
GC maps, OSR entries and deoptimization state. Check sensitivity
to code placement before attributing small timing changes to T2.

### Release milestones

Preserve these requirements and their regression tests throughout
performance work. Follow their dependency order for broader release work.

1. Self-host EGCL on x86-64 Linux (eg2-amd).

   Audit the compiler's own Lisp sources for missing language features
   and host dependencies. Cross-compile the compiler modules and build
   a cold image containing the target reader, macro expander and T1.
   The first checkpoint is to boot without SBCL installed, compile a
   fresh (lambda (x) (+ x 1)) and call it successfully.

   Then use EGCL to rebuild its own compiler without invoking a host
   Lisp. Compare normalized cross-build and self-build artifacts as
   specified in docs/developer/bootstrap.md. Resolve unexplained differences
   before resuming REPL development.

2. Deliver a minimal self-hosted REPL (eg2-wy4e).

   Use EGCL's own reader, compiler and runtime in one persistent
   session. Show the current package name or nickname in the prompt.
   Verify multiline input, multiple values, redefinition, persistent
   state and recovery after errors. Test terminal and piped input.
   Leave advanced line editing and history to external front ends.

3. Load the supplied lisp/asdf.lisp (eg2-nqn).

   Load the unmodified file in a fresh EGCL process without host ASDF.
   Check ASDF:ASDF-VERSION and UIOP package behavior, then run the
   two-file ASDF:LOAD-SYSTEM test with cold and warm caches.

4. Load and use Babel through EGCL's ASDF (eg2-v6h2).

   Use ocicl install with tests/asdf/ports/ocicl.csv and put the tree on the
   ASDF source registry. Load the unmodified Babel and Alexandria
   sources. Support EGCL explicitly in trivial-features and report
   the target's actual platform, word size and byte order.

   Start with DEFMETHOD on existing ASDF generic functions. Preserve
   their methods, recognize linked classes such as ASDF:TEST-OP and
   evaluate EQL specializer forms at method definition time. Make
   EVAL available to compiled ASDF code loading Alexandria.

   Start the ASDF-enabled EGCL REPL with Babel unloaded. From CL-USER,
   enter these forms in order in the same session.

   ```lisp
   (asdf:load-system :babel)
   (defparameter *bytes* (babel:string-to-octets "Héλ🌲" :encoding :utf-8))
   (babel:octets-to-string *bytes* :encoding :utf-8)
   ```

   ASDF must discover and load Babel and its dependencies. The reader
   must resolve BABEL's exported symbols on the next input. Verify that
   `*bytes*` contains (72 195 169 206 187 240 159 140 178) and the final
   form returns "Héλ🌲". Run tests/asdf/babel.lisp as REPL input in
   fresh processes with cold and warm caches, without a host Lisp.
   Both sessions must finish without errors.

Proceed through the staged release milestones defined in
docs/developer/compiler.md.

- R1, eg2-581: compiler preview
- R2, eg2-amd: self-hosted developer system
- R3, eg2-34g: adaptive Linux implementation
- R4, eg2-rt5: distribution and platform support
- R5, eg2-uvp: ecosystem, conformance and application delivery

Continue beyond individual milestones without waiting for routine
approval.

### Speculative optimization in T2

Make ordinary undeclared Common Lisp competitive with carefully
type-declared code. Build on general guard elimination on x86-64
(eg2-wjsf). Use the original Evergreen compiler's structural facts
and integer loop peeling designs as references. Keep EGCL's native
T1 recovery points and shared calling convention.

- Use profiles to predict operand types, layouts and call targets.
  Only a static proof or a successful guard establishes a fact.
  Specialize stable sites before SSA simplification so later passes
  can fold operations, eliminate checks and keep values unboxed.
  Keep mixed sites generic when specialization is unprofitable.
- Track facts about individual SSA values on successful paths.
  At joins, retain only facts guaranteed by every incoming path.
  Recheck assumptions at alternate entries, including OSR. Have
  the verifier independently justify every eliminated guard.
- For example, in (let ((sum (+ x y))) (- sum y)), a successful
  guarded fixnum addition proves that SUM and the same Y are fixnums.
  The subtraction needs no further tag tests. Prove result ranges
  separately and retain overflow checks wherever overflow is possible.
- Move invariant guards out of hot loops when safe. Keep arithmetic
  in registers across iterations. Consider peeling an initial
  iteration when it establishes a narrower steady-state type.
  Prove layout and bounds separately. Preserve moving-GC roots.
- On a failed speculation, reconstruct all logical frames, including
  inlined calls, and resume native T1 at the correct operation.
  Rebox raw values as needed. Never repeat a committed effect.
  Distinguish a miss before a call from a result guard after it.
- Feed misses and invalidations back into tiering. Recompile with
  revised assumptions or back off at unstable sites. Test that a
  change in operand types cannot cause a persistent deopt loop.

### Release performance checks

Keep compiler throughput, startup and FASL load times as regression
checks. Use bench/fasl/babel.py with pinned sources to distinguish
empty-cache builds from cached first use. Preserve the UTF-8 checks
and verify cached files remain unchanged.

Follow docs/developer/validation.md and preserve its statistical methodology.

- Demonstrate negligible overhead at native tier boundaries.
- Demonstrate genuine speculative optimization wins on ordinary
  undeclared Lisp code. Compare automatic promotion with speculation
  enabled and disabled, and with optimized SBCL on matched inputs.
  Report warmup, steady-state timings, executed checks, spills,
  deoptimizations and recompilations. Inspect installed machine code.
  Use forced T2 runs to diagnose differences.
- Measure declared and undeclared workloads separately.
- Measure CLOS dispatch, closures, generic arithmetic, sequence
  operations and allocation-intensive programs.
- Measure compilation throughput, installation overhead and
  end-to-end compilation latency.
- Match or beat SBCL when loading a FASL and using its contents
  for the first time.
- Measure startup time, generated code size, GC throughput and pause
  latency. Reserve memory consumption tests for release qualification.
- Validate performance against real applications and established
  benchmark suites.

Inspect generated assembly frequently. If hardware counters are
unavailable, report the limitation and defer the performance decision.

Do not accept benchmark improvements caused by eliminated workloads,
weaker semantics, reduced safety, inappropriate declarations,
unmatched inputs or measurement artifacts.

Never silently weaken an acceptance criterion to make a milestone
pass.

### Engineering practices

Work incrementally. Prefer small, working, independently testable
changes.

Write regression tests for every discovered correctness defect.
Exercise negative cases, malformed metadata, uncommon control
transfers, forced collections and exceptional execution paths.

Use SBCL as a differential testing oracle where appropriate.
Distinguish implementation-defined behavior from ANSI requirements.

Maintain executable tests of the actual implementation. Reference
oracles, design documents, assembly examples and mocked execution
cannot substitute for running generated EGCL code.

Maintain the documentation alongside the implementation. When
evidence contradicts the design, update the design, its tests and
the affected Beads dependencies together.

Keep Rust unsafe code narrow, documented and reviewable. State the
invariants on which each unsafe operation relies.

Avoid unnecessary dependencies, premature abstractions, speculative
infrastructure and large untested rewrites.

Do not leave placeholder implementations, silent fallbacks or
unimplemented execution paths disguised as completed features.

### Issue tracking

Use Beads continuously.

- Run bd prime and bd ready when beginning or resuming work.
- Inspect and claim an issue before implementing it.
- Record discoveries, defects and follow-up work immediately.
- Maintain accurate dependencies.
- Record implementation decisions and validation evidence in the
  relevant issue.
- Close an issue only when its acceptance criteria are satisfied.
- Keep the dependency graph free of cycles.
- Maintain the repository's Beads export and follow its configured
  synchronization workflow.

Do not maintain a separate Markdown TODO list.

### Git and commit policy

Commit tested changes frequently on the performance branch. Review
the staged diff and exclude artifacts, credentials, local configuration
and unrelated changes. Preserve published history. Follow the user's
current authorization for pushes, pull requests and merges. Verify
required checks before merging. Never force-push.

Follow AGENTS.md. A human owns the change and reviews licensing. Only
a human may add a Signed-off-by trailer. Use a concise imperative
subject with a lowercase subsystem prefix. Explain the cause, design,
invariants, validation and any tests or targets left unverified.
For performance changes give the platform, workload, paired counts,
timings and uncertainty. Include applicable trailers in this order.

```text
Fixes: <12-character SHA> ("subject")
Beads: <issue ID>
Assisted-by: AGENT_NAME:MODEL_VERSION [TOOL1] [TOOL2]
```

Include Fixes for identifiable regressions. End AI-assisted commits
with one Assisted-by trailer per assistant. List only analysis tools
that informed the change.

### Autonomy and continuity

Make routine engineering decisions independently.

Use the existing design as a strong starting point while remaining
willing to revise decisions when implementation evidence warrants it.

When blocked on one task, pursue independent ready work in the
execution gap investigation above. Ask for guidance when a product
decision, unavailable resource or irreversible action requires user
involvement.

Periodically report meaningful progress, completed milestones,
important findings and measured results. Keep these reports concise.

At every session boundary, leave the repository, commit history,
documentation and Beads state sufficient for another session to
continue without reconstructing the project's history from chat.

Do not declare success merely because a planning milestone is complete,
a reference test passes, or a prototype executes.

### Definition of done

For release, Evergreen Common Lisp must meet all of the following
requirements as a self-hosting, independently usable implementation.

- Builds reproducibly from documented bootstrap prerequisites.
- Generates a cross-compiler on x86-64 Linux that produces a runnable
  AArch64 Linux EGCL. Verify the executable architecture and runtime
  dependencies. Boot under QEMU and on physical AArch64, load a
  cross-compiled FASL, compile and run fresh Lisp with T1 and T2,
  and compare normalized cross-build and target self-build output.
- Rebuilds its own compiler without a host Lisp and verifies the
  normalized artifacts against the cross-build.
- Executes Lisp using its own native compiler and runtime.
- Provides a persistent self-hosted REPL with a package-aware prompt.
- Loads the supplied lisp/asdf.lisp unmodified and passes the cold
  and warm two-file system tests.
- Runs (asdf:load-system :babel) at the EGCL prompt and calls Babel's
  public UTF-8 functions directly in that session, with cold and warm caches.
- Supports both native compilation tiers and verified transitions.
- Demonstrates redundant type-check elimination in straight-line
  code and hot loops, with tests for type changes, overflow, OSR,
  redefinition and exactly-once effects across deoptimization.
- Passes the documented correctness and conformance gates.
- Meets the documented platform and distribution requirements.
- Loads and runs substantial real-world Common Lisp software.
- Provides practical interactive development and debugging tools.
- Meets the documented performance acceptance criteria.
- Demonstrates the CL-JSON milestones above with reproducible evidence
  linking reduced execution costs to gains in a second application.
- Has reproducible benchmark evidence supporting its performance
  claims.
- Has accurate user, developer, build and architecture documentation.
- Has no unresolved release-blocking defects.

Report any unmet acceptance criteria honestly. Continue working until
they are resolved or a concrete external blocker prevents progress.
