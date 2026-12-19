```text
/goal Implement Evergreen Common Lisp (EGCL), a production-quality,
high-performance, self-hosting implementation of ANSI Common Lisp,
following the architecture and implementation plan in this repository.

Explain and close the remaining execution gap with optimized SBCL
on x86-64 Linux for ordinary, undeclared Common Lisp. Before further
local tuning, test how much work EGCL can eliminate through broader
T2 coverage, cheaper calls and optimization across function boundaries.
Use warmed CL-JSON, Babel UTF-8/16 and CL-PPCRE throughout.
Start each optimization cycle with matched EGCL and SBCL application
flamegraphs. Follow the widest paths from callers to callees.
Compare the installed machine code across those paths. Rank shared
causes by how much CL-JSON elapsed time they could save in total.
Find the largest amount of application time we can recover by removing
work. Make the remaining work cheaper only after checking why it runs.
Follow the evidence into the library, runtime, calling convention,
T1 or T2.

The first milestone is to halve the default CL-JSON round-trip time
relative to eeef5066 and demonstrate a measurable gain from the same
changes in an independent application. Then bring the round trip
within 2x of matched SBCL and continue toward parity and beyond.
These are interim engineering targets. Preserve the release criteria
below and report the remaining gap at every checkpoint.
Continue autonomously toward the release criteria below.

For the current performance investigation, measure and report speed
only. Skip memory sampling in benchmarks and omit memory usage from
new charts and comparisons. Preserve historical results. This applies
to the measurements below while the speed-only focus is in effect.

PROJECT IDENTITY

The implementation is called Evergreen Common Lisp.

- Executable: egcl
- LISP-IMPLEMENTATION-TYPE: "Evergreen Common Lisp"
- Implementation feature: :EGCL in *FEATURES*
- Implementation-specific package prefix: EGCL
- Foreign function interface package: EGCL-FFI

eg2 is the development repository name. Avoid introducing eg2 as a
public implementation identity. Preserve existing Beads identifiers.

STARTING POINT

Read AGENTS.md, README.md, every document under docs/, the existing
tests and benchmarks, and the Beads issue graph before making major
implementation decisions.

The repository contains a detailed architecture, executable semantic
oracles, assembly probes, benchmark controls, and an implementation
dependency graph. The initial planning baseline is commit e7378cb.

Use these as the starting point. Begin implementing promptly.

Consult ~/git/evergreen for lessons, algorithms, compatibility
requirements and existing library integrations. Pay particular
attention to its performance problems at execution-tier boundaries.
Do not reproduce those architectural problems.

Consult ~/git/miser as an independent bootstrap host candidate.
SBCL remains the primary bootstrap host.

ARCHITECTURAL REQUIREMENTS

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
   information according to docs/bootstrap.md.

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

EXPLAIN THE EXECUTION GAP

Keep eeef5066 as the historical baseline for the first milestone.
One Linux x86-64 application run took 8.80 seconds in EGCL and 0.80
seconds in SBCL for CL-JSON. A separate diagnostic run measured the
following totals over five rounds. Reproduce both under matched
conditions when verifying that milestone. Base new experiments on
the latest verified build and a contemporaneous SBCL comparison.

    Phase          EGCL      EGCL GC       SBCL    EGCL / SBCL
    Build records  0.356 s   0.155 s    0.029 s       12.3x
    Encode         7.166 s   0.457 s    0.759 s        9.4x
    Decode         7.158 s   0.493 s    0.535 s       13.4x

GC accounted for about 7.5% of measured EGCL time. Even subtracting
all reported EGCL GC time leaves decoding over 12x slower. Allocation
itself, initialization, barriers and cache effects remain possible
costs. Telling both encoders the row type still left a large gap.
Treat these observations as leads. No single cause is established.

CURRENT PRIORITY — FIND WHY EGCL EXECUTES MORE WORK

At ec36c6fd4, a warmed CL-JSON profile put about 33% of main-thread
CPU samples in T1, 18% in T2 JSON functions, 14% in other T2 code
and 35% in native runtime and other code. All 44 tracked JSON functions
had reached T2. In a separate warmed counter run, EGCL retired about
2.9x as many instructions as SBCL for CL-JSON, 3.2x for Babel and
3.6x for CL-PPCRE. CL-JSON retired 3.33 instructions per cycle in
EGCL and 3.35 in SBCL. These observations motivate the investigation.
A tier's CPU share alone cannot establish how much time we can save.

Run the following three experiments before resuming isolated library
or instruction tuning. Use the application profiling procedure below
for each. Start with the default build and change one factor at a time.
Keep the inputs, validation, declarations and safety policy matched.

1. Measure the effect of broader T2 coverage.

   Compare T1 only, default automatic T2 and a diagnostic build that
   aggressively promotes eligible hot application and library functions.
   Verify which bodies actually run after warmup. Split self CPU time
   by tier and by application, library and runtime. Explain why hot
   code remains in T1. Check eligibility, thresholds, compiler failures
   and calls that still enter old bodies. Report the time and work
   saved per request, including any shift into callees. Measure the
   cost of compilation separately. Use the diagnostic result to decide
   whether changing default promotion policy is worth pursuing.

2. Count calls that actually execute and measure their cost.

   Count calls per validated request within each tier, in both
   directions between tiers and into runtime helpers. Identify hot
   caller and callee pairs and the equivalent operation in SBCL.
   Separate useful callee work from dispatch, argument preparation,
   frame setup, spills, multiple values, return and recovery. Measure
   how often slow paths run. Compare the same operation with a
   same-tier and a cross-tier call, controlling for work inside the
   callee. Static call sites include cold exits and cannot substitute
   for dynamic counts.

3. Test what optimization across function boundaries can remove.

   At the most expensive recurring calls, compare the same promoted
   bodies with and without more aggressive guarded inlining. Inspect
   installed code before and after. Check whether type, range and
   layout facts now survive across calls and loop iterations. Count
   eliminated calls, checks, boxing, temporary objects and frame
   traffic. Identify what still prevents elimination. Test redefinition,
   invalidation, deoptimization and exactly-once effects. Keep only
   general rules that work through the ordinary T1 and T2 system.

For each experiment compare the three applications side by side.
Report elapsed time, cycles, instructions, branches and instructions
per cycle for each validated request. Explain how much of the gap
each mechanism could account for. Collect hardware counters
and instrumented traces separately from unprofiled timings. On a busy
machine, repeat in fresh processes with reversed launch order. Report
variation between launches as well as uncertainty within each launch.
Treat forced promotion as diagnostic. Confirm any proposed speedup
with default automatic promotion before claiming a production gain.

ATTRIBUTING THE EXCESS WORK

Apply this audit to the three experiments. Trace costs across encoding,
decoding and the rest of CL-JSON, and check whether the same causes
recur in Babel and CL-PPCRE.

1. Select the 20 hottest EGCL functions by self CPU time in the
   matched warm run. Include the dominant callers from the widest
   branches to expose work they could eliminate. Record the installed
   tier and match each operation to optimized SBCL, including inlined
   code, runtime helpers and work absent on one side. Report how much
   of the request the selected functions cover.

2. Compare installed disassembly side by side. Measure retired
   instructions and cycles per checked request on both systems.
   Attribute the excess to executed paths using instruction samples,
   call counts and loop frequencies. Distinguish estimates from direct
   counts. Static code size and call sites alone cannot establish cost.
   Separate hot paths from cold exits and time spent compiling.

3. Publish a table by cause across all callers. Break out spills and
   reloads, calls and frame setup, argument and multiple-value handling,
   type checks and generic arithmetic, dynamic bindings and lookups,
   allocation and collection. Show excess instructions, CPU time,
   estimated recoverable elapsed time and uncertainty. Reconcile with
   request totals, leave unexplained costs visible and count each
   operation once. Never sum nested inclusive times or assume that
   removing a fraction of instructions saves the same fraction of time.

4. Trace recurring costs back to register allocation, instruction
   selection, inlining, type propagation, tier selection or ABI rules.
   Check where EGCL introduced each operation, which information
   would let it remove the work and how SBCL handles the same case.

5. Trace temporary objects to their creation sites in separate
   diagnostic runs. Check whether escape analysis, scalar replacement,
   stack allocation or eliminating intermediate results can remove
   work while preserving identity, lifetime and observable behavior.
   Measure the effect on execution and GC time. Keep benchmark runs
   and charts speed-only.

SELECTING AND VERIFYING FIXES

Rank shared causes by recoverable seconds across the entire CL-JSON
round trip and reach across other programs. Prioritize changes with
a credible path to reducing total elapsed time by 10–20% or more.
This is a planning target. Use small experiments to test a larger
hypothesis. If no cause reaches that range, document the evidence
and pursue the largest supported opportunity. Resume library tuning
when the audit identifies a substantial shared cost there.

Before implementation, record the affected paths, predicted savings,
uncertainty and independent workload in Beads. Prefer eliminating work
at its source. Prototype ABI changes compatibly across both tiers.
Compare observed savings with the prediction and update the ranking
after each experiment. Use the T2 coverage inventory below as a guide.

For each milestone rebuild the baseline and candidate under matched
conditions. Report median time for each, the ratio to contemporaneous
SBCL and the fraction of the original time gap closed, computed as
(baseline - candidate) / (baseline - SBCL) when baseline exceeds SBCL.
Select an independent application that exercises the same operation
before tuning. Explain any regressions. Retain inconclusive results.
Keep the standard JSON workload, validation and dependencies unchanged.

APPLICATION PERFORMANCE

Use Beads for dependencies, current status and evidence. Keep the
default build and automatic promotion enabled for the primary run.
For each architectural experiment, use steps 1–4 to locate the work
and the audit above to attribute it. Use steps 5–8 to test the cause
and verify the result. Rank the three experiments by recoverable
CL-JSON seconds and evidence from the other two applications.

1. Reproduce the gap. Run make and then
   python3 bench/apps/run.py --runs 3 json
   python3 bench/apps/diagnose-json.py
   as separate checks. Record the revision, machine, versions, inputs
   and results. Keep the original workload and its checksum intact.
   It builds 20,000 records, encodes and decodes them, then sums
   their IDs, five times. Measure these phases separately in a
   diagnostic run so record creation and validation are visible.
   Run the corresponding Babel and CL-PPCRE workloads from bench/apps.
   Verify all eight Babel converters reach T2 in the default run.
   Check that the installed tiers of hot application and library
   functions stay stable during measurement. Record differences
   between builds and exclude rounds that include a tier change.

2. Capture CPU flamegraphs for both EGCL and optimized SBCL over
   the same timed work, input, CPU placement and warmup state. Start
   after BENCH-READY and stop at BENCH-DONE. Exclude dependency
   loading. On Linux x86-64 try
   perf record -e cpu-clock:u -g --user-callchains -p PID
   Give EGCL_PERF_MAP and EGCL_PERF_JITDUMP fresh filenames under
   the disk-backed worktree TMPDIR (docs/runtime-tools.md). Resolve
   JIT addresses and retain T1 and T2 labels. Separate application,
   compiler and GC threads. Check stack depth, unresolved samples
   and lost events on both systems. If stacks are unreliable, report
   that limitation and use phase timings, call counters and leaf
   samples to verify attribution. Diagnose allocation separately and
   isolate GC time from its callers.

3. Compare the graphs side by side. Build a differential flamegraph
   for corresponding paths, aligning equivalent operations even when
   names differ. For each thread, multiply the fraction of samples
   on a path by the thread's user CPU seconds in the same interval.
   Use the same scale for both systems. Equal percentages can hide a
   large time gap. Keep unmatched paths visible and use unprofiled
   elapsed time to check how much of the gap is recoverable.

4. Start at the bottom of a conventional flamegraph, where the
   application enters the work. Width measures inclusive sampled
   time, including descendants. Follow the widest branches upward,
   prioritizing the largest excess seconds over SBCL. At each level
   ask why the caller needs each expensive child. Does SBCL avoid
   the operation, perform it fewer times, inline it or use a different
   algorithm or representation? Can EGCL remove the call and its
   entire subtree, hoist work out of a loop or reuse a result?
   Compare executed EGCL and SBCL assembly at the first divergence.
   A missing frame alone cannot distinguish inlining from elimination.
   Check call counts and return to the next widest branch when the
   potential saving is small.

5. For a Lisp library routine, check the algorithm and representation.
   Count traversals, temporary lists, string copies, buffer growth,
   conversions and generic calls. Vary input size to expose repeated
   scans. For example, if a stream copies its entire output on each
   append, fix buffer growth before tuning the copy loop. Check
   sequence, string, stream, FORMAT, numeric and hash operations
   where profiles implicate them. Keep third-party sources pinned.

6. For runtime costs, trace allocation, collection, dispatch and
   transitions to their callers. For compiler costs, verify which
   bodies ran, why hot functions stayed in T1, and what checks,
   calls, boxing or spills survived in T2. Compare the same program
   with EGCL_AUTO_T2=0 to isolate the effect of automatic tiering.
   Inspect installed instructions alongside optimized SBCL. Separate
   common paths from cold recovery code.

7. Change one cause at a time. Prefer a reusable library algorithm,
   runtime primitive or compiler rule. Never recognize a benchmark
   name, literal expression or fixture. Preserve public semantics,
   including argument checks, evaluation order, mutation, identity,
   dynamic bindings, conditions and user callbacks. Test the generic
   path and boundary cases as well as the fast path.

8. Regenerate the matched and differential flamegraphs after the
   change. Check that the predicted subtree shrank and look for work
   shifted elsewhere. Time independent runs without profiling.
   Alternate old and new builds under matched conditions. Report
   raw samples, medians and uncertainty per docs/validation.md.
   Compare only steady-state throughput after matching warmups on
   both Lisps. Verify hot EGCL functions reached automatic T2 before
   reporting a T2 comparison. Exclude first calls and warmup timings.
   Startup and cold compilation are separate workloads.
   Check an independent caller and run the full bench/apps suite
   at milestones. Retain slow rows, failures and regressions.
   Re-rank costs after each change and move to the next largest
   reproducible gap across the suite.

DIAGNOSTIC EXAMPLE FOR CHARACTER ACCESS

Use microbenchmarks to isolate a cause identified in an application
or guard against a regression. Let the application determine priority.
When DECODE-JSON-STRING implicates character access, use the existing
bench/characters comparisons. Keep the source, data and observable
result matched across systems.

1. Begin with a checksum over a string using CHAR. Compare a direct
   loop with a separately compiled helper called once per character.
   Use a matched NOTINLINE control and verify the call survived.
   Vary string length and invocation count independently to separate
   fixed setup cost from cost per character. Include non-ASCII data.

2. Measure one change at a time. Compare lexical and special access,
   moving a dynamic binding outside versus inside the loop, direct
   calls versus FUNCALL, and string indexing versus READ-CHAR on a
   string stream. Add PEEK-CHAR and the decoder's actual control flow
   incrementally. Verify the checksum and final stream position.
   Keep each variant's semantics identical across implementations.

3. Compare default EGCL, T1 alone and optimized SBCL. Record the
   installed tier of each hot caller and callee after warmup. Where
   useful, isolate T1-to-T2 and T2-to-T1 calls and compare them with
   same-tier calls. Check what happens when definitions change.

4. Place the executed loop and callee disassemblies side by side.
   Trace argument passing, frame setup, stack checks, safepoints,
   dynamic lookup, multiple-value handling, boxing, indirect calls,
   Rust transitions and spills. Distinguish operations executed on
   every iteration from cold branches. Count instructions and cycles
   per character with hardware counters where available. Otherwise
   report elapsed time per character and the limits of static counts.

5. Test whether the largest difference also occurs in the real
   decoder. Count executions in a separate instrumented run. Multiply
   the measured extra cost per operation by its frequency to estimate
   seconds lost, then test that prediction with a controlled change.
   Avoid adding overlapping caller and callee costs. Record predicted
   savings, observed savings and unexplained time. If the experiment
   explains little, follow the next measured path in decode or encode.

WHAT COUNTS AS PROGRESS

Distinguish three claims in Beads and performance reports.

- Implemented means the change runs through the default system
  and regression tests cover correctness and fallback behavior.
- Effective means a second input or caller exhibits the intended
  mechanism. Show fewer traversals, bytes allocated, calls, checks
  or instructions and quantify the effect on the affected routine.
- Application improvement means a validated end-to-end workload
  improves beyond measurement noise. Report the remaining SBCL gap
  and any speed tradeoffs on other workloads. A smaller
  function or a faster microbenchmark alone supports no such claim.

When results are inconclusive, record that outcome and investigate
the next measured cost. Keep startup, compilation and loading as
regression checks. Preserve the platform and release goals below.

T2 OPTIMIZATION COVERAGE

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

VALIDATING EACH T2 OPTIMIZATION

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

RELEASE MILESTONES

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
   specified in docs/bootstrap.md. Resolve unexplained differences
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
   enter these forms in order in the same session:

   (asdf:load-system :babel)
   (defparameter *bytes* (babel:string-to-octets "Héλ🌲" :encoding :utf-8))
   (babel:octets-to-string *bytes* :encoding :utf-8)

   ASDF must discover and load Babel and its dependencies. The reader
   must resolve BABEL's exported symbols on the next input. Verify that
   *bytes* contains (72 195 169 206 187 240 159 140 178) and the final
   form returns "Héλ🌲". Run tests/asdf/babel.lisp as REPL input in
   fresh processes with cold and warm caches, without a host Lisp.
   Both sessions must finish without errors.

Proceed through the staged release milestones defined in
docs/compiler.md.

- R1, eg2-581: compiler preview
- R2, eg2-amd: self-hosted developer system
- R3, eg2-34g: adaptive Linux implementation
- R4, eg2-rt5: distribution and platform support
- R5, eg2-uvp: ecosystem, conformance and application delivery

Continue beyond individual milestones without waiting for routine
approval.

SPECULATIVE OPTIMIZATION IN T2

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

PERFORMANCE OBJECTIVES

The central engineering objective is to produce a Common Lisp
implementation capable of outperforming SBCL on meaningful workloads.

Use steady-state execution time after automatic T2 promotion as
the throughput metric. Record the warmup protocol. Compare both ordinary
and type-declared Lisp with SBCL compiled for speed. Record compiler
versions, optimization settings, safety policy and type declarations.
Match declarations and safety within each comparison. Label forced
T2 and hand-built Core measurements as diagnostic results. Confirm
gains on source-level Lisp before claiming an application speedup.

Keep compiler throughput, startup and FASL load times as regression
checks. Use bench/fasl/babel.py with pinned sources to distinguish
empty-cache builds from cached first use. Preserve the UTF-8 checks
and verify cached files remain unchanged.

Follow docs/validation.md and preserve its statistical methodology.

In particular:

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
- Measure startup time, memory consumption, generated code size,
  GC throughput and pause latency.
- Validate performance against real applications and established
  benchmark suites.

Inspect generated assembly frequently. Use hardware performance
counters where available.

Do not accept benchmark improvements caused by eliminated workloads,
weaker semantics, reduced safety, inappropriate declarations,
unmatched inputs or measurement artifacts.

If the early speculative experiment fails, investigate the cause,
record the evidence, revise the architecture where justified, and
repeat the experiment.

Never silently weaken an acceptance criterion to make a milestone
pass.

ENGINEERING PRACTICES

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

ISSUE TRACKING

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

GIT AND COMMIT POLICY

You are explicitly authorized to create local Git commits throughout
this goal without requesting permission for each commit.

Follow the AI-Assisted Contributions policy in AGENTS.md. A human
owns every change. The human committer or merger reviews the work,
confirms it can be distributed under the project's licence and takes
responsibility for it. Only humans may add a Signed-off-by: trailer.

Work on main unless a separate branch is justified by an isolated
experiment or substantial architectural change.

Commit frequently at coherent, tested checkpoints. Each commit should
represent one understandable engineering change and leave the
repository in a usable state.

Do not accumulate an entire milestone into a single commit.
Do not create meaningless commits merely to demonstrate activity.
Do not rewrite published history, force-push, create a remote or
push to a remote without separate authorization. The human also
decides whether to open pull requests or send bug reports to other
projects. Obtain explicit authorization before doing either.

Review the staged diff before every commit. Exclude build artifacts,
temporary files, credentials, unrelated changes and machine-local
configuration.

COMMIT MESSAGE REQUIREMENTS

Write commit messages for experienced compiler and runtime engineers
who may need to understand the change years later.

Use this subject format:

    subsystem: Imperative summary of the change

Use lowercase subsystem names such as:

    abi, runtime, gc, compiler, reader, bootstrap, core, templates,
    x86-64, aarch64, ssa, optimizer, deopt, osr, fasl, threads,
    fibers, ffi, clos, conditions, debugger, profiler, build,
    tests, bench, docs

Keep the subject concise, preferably within 72 characters.
Use the imperative mood and omit the trailing period.

Separate the subject from the body with a blank line.
Wrap prose at approximately 72 characters.

For substantive changes, explain:

- What problem motivated the change.
- Why the chosen solution is appropriate.
- Which invariants or architectural decisions matter.
- Any compatibility, ABI, representation or performance consequences.
- How the change was verified.

State which relevant tests, targets or benchmarks could not be run.
Distinguish execution under QEMU from testing on physical hardware.

Explain non-obvious reasoning. Avoid narrating the diff.

Performance commits must include actual before-and-after measurements,
the relevant platform and workload, and appropriate uncertainty when
available. Distinguish measured improvements from expected ones.

Use one trailer block in the following order. For a bug introduced by
an identifiable commit, give its first 12 SHA characters and exact
subject. Always include the relevant Beads issue IDs. End every commit
containing AI-generated content with one Assisted-by: trailer per
assistant.

    Fixes: <12-character SHA> ("subject")
    Beads: eg2-2ec.1
    Assisted-by: AGENT_NAME:MODEL_VERSION [TOOL1] [TOOL2]

Use the actual assistant and model version. List only analysis tools
that shaped the change, such as perf or llvm-dwarfdump. Omit everyday
tools such as git, cargo, sbcl, compilers and editors. Omit the tool
list when no analysis tools contributed.

Do not credit assistants with Co-Authored-By: trailers. Omit generated-by
notices, session identifiers, conversational commentary, emojis and
generic progress reports.

Avoid vague subjects such as:

    Initial implementation
    Update code
    Fix bugs
    Make progress on compiler
    Implement phase 2
    Various improvements

Example of a good commit message:

    abi: Reject interior pointers in safepoint maps

    The copying nursery can relocate an array while optimized code
    holds an address into its payload. Treating that address as a
    tagged root would leave the resumed loop with a stale pointer.

    Require a tagged owner and a reconstructible byte offset at
    safepoints. Reject maps containing an independently live managed
    interior address.

    This keeps the first stack map format independent of derived
    pointer relocation.

    Verifier tests passed for valid owner-offset pairs and malformed
    maps on x86-64 Linux and under AArch64 QEMU. Physical AArch64
    hardware was unavailable.

    Beads: eg2-2ec.1
    Assisted-by: Codex:GPT-6

Another example:

    compiler: Preserve compiler macro expansion environments

    Compiler macro functions can inspect lexical declarations and
    local macro definitions through their environment argument.
    Passing the global environment produced incorrect expansions
    inside MACROLET and LOCALLY.

    Thread the lexical environment through shared call lowering so
    both native tiers consume the same expansion. Preserve NOTINLINE
    declarations and identity-based expansion refusal.

    The bootstrap corpus passed for direct calls, FUNCALL and SETF
    function names.

    Beads: eg2-gwu
    Assisted-by: Claude:claude-opus-5-5

These examples illustrate the desired writing style. Only describe
changes and verification that actually occurred.

AUTONOMY AND CONTINUITY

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

DEFINITION OF DONE

The goal is complete when Evergreen Common Lisp is a working,
self-hosting, independently usable Common Lisp implementation that:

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

Begin implementation now.
```
