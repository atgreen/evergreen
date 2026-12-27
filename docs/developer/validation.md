# Evidence and acceptance

## Performance thesis and early decision

A profile-guided compiler should beat SBCL when unannotated code repeatedly uses a stable type or callable that static compilation cannot assume. Losing this bet is possible. Test it before completing the full runtime. The typed NOTINLINE control isolates linkage. Use [the separate unannotated workloads](../../bench/thesis.lisp) to test the hypothesis.

| Workload | Candidate advantage or risk | SBCL median ns/element |
|---|---|---:|
| Redefinable addition | Guard and inline the current global target | 2.938 |
| Generic arithmetic | Unbox data-dependent additions, recover on a ratio | 2.463 |
| Declared fixnum array | Protect performance on explicitly typed code | 0.201 |
| CLOS method | Specialize effective method and reader | 5.146 |
| COUNT-IF with captured predicate | Inline a stable closure into traversal | 2.626 |
| Conses escaping into an old vector | Exercise nursery, card stores and promotion | 4.247 |

[Raw samples](../../bench/sbcl-thesis.txt) are five fresh SBCL 2.6.10 processes pinned to CPU 0. Each row gives workload, operations, sum of checksums, elapsed nanoseconds and ticks per second. Each case warms once and accumulates whole batches of 8,388,608 elements until at least 200 ms on CLOCK_MONOTONIC. Compare elapsed time per element because batch counts vary. Check the resolution of the eg2 adapter independently. The early kernels read 8,192 runtime-generated mutable increments cyclically. After timing, replace one increment with a ratio and verify both checksums, then replace the global addition function with subtraction. Require the actual data loads and backedge in generated code. The typed kernel is a separate control. Short fixed-count millisecond-quantized results are superseded.

**Early decision, eg2-y5o.** Use the same named and arithmetic kernels in both systems, same inputs and safety, no extra declarations or hand-specialized machine loop. Run template-only, SSA without speculation, speculative SSA and SBCL. Verify actual guard, inline and deopt paths by disassembly and separate forced misses after a side effect. Record compile plus execution and time to break even. Require the upper 95% paired interval for eg2/SBCL wall time below 1.0 on both kernels to advance the thesis. If either fails, attribute costs and revise before broad implementation. If an interval straddles 1.0, report inconclusive. Do not infer general superiority from two wins.

**First measurement.** The [x86-64 paired experiment](../../bench/early.md) passed the two early thresholds at revision `62251a6`. This covers manually selected SPEC bodies and the documented seed subset. BASE is an internal reference for promotion costs. General SBCL comparisons require equivalent numeric overflow, array and condition semantics.

### Preview T2 retirement

Block eg2-dik.14 until eg2-6ey demonstrates performance parity on
**each** of NAMED and ARITHMETIC. Keep preview SPEC runnable at the
same revision until the comparison passes. Archive the last preview
revision, binaries or reproducible build inputs, disassembly, profile
batches and raw samples. The full Core differential, recovery, review
and mixed-call gates still apply.

* Start AUTO in instrumented T1. Require actual threshold admission,
  a successful generation-checked publication and entry through the
  original callable. Verify guard misses, exact checksums, T1 recovery
  and NAMED redefinition. Count declines, entries by tier and exits.
  A forced T2 body, hand-selected transform or T1 fallback cannot pass.
* Use the early mutable-vector workload and fresh randomized processes.
  Pair AUTO and SPEC at each entry offset 0, 16, 32 and 48 modulo 64.
  Require at least 21 complete blocks per offset. Record installed loop
  addresses, PMU counts, CPU and wall time, compile and publish latency,
  training work and break-even. Report each placement separately.
* For each kernel and offset require the upper 95% paired bootstrap
  bound for AUTO/SPEC at most 1.00 on steady wall and CPU time. Record
  and explain any excess retired instructions. Repeat the original
  AUTO versus SBCL win criterion and include speed-3 and typed SBCL
  controls. Missing or inconclusive results keep the gate closed.

The [first complete run](../../bench/arithmetic/README.md#first-complete-automatic-promotion-comparison)
passes the default SBCL threshold for both kernels at every offset.
Only NAMED at offset 16 passes both preview thresholds. Keep SPEC runnable.
The [Core Ultra 7 255H run](../../bench/arithmetic/README.md#automatic-promotion-on-the-core-ultra-7-255h)
passes seven of eight comparisons. ARITHMETIC at offset 16 remains
inconclusive for both wall and CPU time.
The [binding guard reuse run](../../bench/arithmetic/README.md#automatic-promotion-after-binding-guard-reuse)
passes NAMED at all four offsets and ARITHMETIC at offset 16. The other
three arithmetic placements remain inconclusive. Keep each run intact
when evaluating the gate.
Automatic promotion in the shipping runtime retains its additional
worker, migration, invalidation, loaded-code and OSR requirements.

**Broader performance claims, eg2-yp6.** Keep the five untyped probes and the typed control diagnostic. Before making an overall performance claim run independent cohorts with identical inputs, compiler safety, memory budgets and correctness checks. Pin versions and corpus digests in the result manifest.

* cl-bench revision 81c6b475d48b5c43d8a5d10d662e20e78baa0575 in the sibling checkout. Include TAK, TAKL, BOYER, CLOS-INSTANTIATE, CLOS-DEFMETHOD, STRING-CONCAT, HASH-STRINGS, HASH-INTEGERS and BIGNUM/ELEM-1000-100. Report unsupported tests.
* Applications. Run CL-PPCRE matching and capture extraction over a fixed log corpus, CL-JSON decode and re-encode over a fixed UTF-8 document set, and a clean ASDF build of Alexandria plus CL-PPCRE. Compare match offsets, parsed trees and library test outcomes. Include compiler thread CPU and report cold, warm and time to break even.
* Declared code. Include the typed vector case, typed dot products in both float widths, declared byte-vector scans and the typed NOTINLINE named control. Verify order and bit results. Require per-case results even on regressions.

Report paired ratios, GC and memory per case. Use a paired bootstrap of the geometric mean within each cohort. Require an upper 95% bound below 1.0 in each cohort for an overall faster claim. Publish regressions and inconclusive comparisons. Keep compile, [load](#fasl-load-through-first-use) and steady execution claims separate.

## Evergreen evidence

Inspected sibling checkout c0926876a9811675b1a02722547c18692b59b303. Source evidence identifies possible costs. It does not establish their frequency or time share.

| File relative to evergreen | Observation | eg2 requirement |
|---|---|---|
| crates/egcl/src/cli/bytecode.rs lines 25449–25539, c2i_call_result | One fallback looks up the symbol, checks bytecode and arity, accounts heat, selects native code and checks native depth. It can take run_with_sym or apply_function. | One entry convention, no per-call policy selection by caller. Test deep mixed recursion. |
| Same file lines 29678–29748, run_native_callable | Mapped entries can run directly. Stale code may root a copied argument vector, refresh or run retained bytecode. | Publish whole bodies atomically. Count stale work and retain old frames. |
| crates/egcl/src/cli/bytecode/call_table_ordinary.rs and spec/04-07-x86-64-lisp-abi.md | Ordinary native calls already have a fast path. The spec distinguishes multiple entry kinds and describes writable roots and transfer obligations. | Preserve these correctness constraints. Use one ordinary ABI from the first generated instruction sequence. |
| docs/design/load-performance-handoff.md | Library load has diffuse costs and noisy small changes. | Measure complete loads separately from tiny call loops. |

For an Evergreen comparison build its pinned revision in an isolated directory. Record configuration, count actual ordinary hits, c2i entries, run_with_sym, native reentry, builtin dispatch, refresh and depth declines by site in an instrumented run. Count nested paths separately to avoid double attribution. Repeat uninstrumented. Do not infer a transition cost by subtracting whole program times. No Evergreen executable was benchmarked for this proposal.

## Reproduce the controls

From the eg2 root run

```sh
sbcl --noinform --script tests/abi.lisp
sbcl --noinform --non-interactive --load bench/named.lisp \
  --eval "(disassemble 'eg2-chain)" --eval "(disassemble 'eg2-step)"
```

SBCL 2.6.10-1.fc44 on Intel Core Ultra 7 255H, Linux x86-64. See [captured disassembly](../../bench/sbcl-x86-64.txt). Five exploratory fresh processes after one million warmup iterations returned 16445585 at 50 million iterations. CPU ns/iteration were 0.944, 1.090, 1.076, 1.115, 1.069 (median 1.076). COMPILE-FILE of the semantic oracle intentionally exercises a mixed &OPTIONAL and &KEY lambda list, which SBCL flags with a style warning. First process also requested disassembly after timing. Unpinned, no frequency controls. This includes loop, linkage, an increment and mask. It is a typed single-result control, neither a universal target nor an isolated CALL latency. Keep a separate undeclared-result cohort.

## Progressive release matrix

See the [Linux x86-64 baseline call matrix](../../bench/calls/README.md) for synthetic measurements. Before the optimizer exists use T (template) and P (independently assembled probe) in TT, TP, PT, PP and alternating chains. Repeat with O (optimized) replacing P before enabling automatic promotion. Pin each function body independently. Disable inlining, constant folding across calls, tail elimination and promotion for comparisons. Confirm emitted call instructions and count selected edges in a separate validation build. Fail on missing edges. Then measure normal policy separately.

* Cross direct lexical, named, captured closure, FUNCALL, APPLY, generic hit/miss, builtin and host callback with arities 0, 1, 3, 6, 7, 8, 20 and boundary errors. Include omitted versus explicit NIL, unknown and duplicate keys, argument side effects and rejected arity while collecting.
* Cross 0, 1, 2, 3, 4, 8, 20 and boundary-count probes for maximum legal results with primary, discard, forwarding, bind, concatenation and preservation across allocation and unwinding. Poison unused homes. Check identity as well as equality. Validate limit rejection using internal probes.
* Exercise all control protocols in [the ABI](abi.md). Include signal and decline without unwind, handler recursion, invoking a restart while the signaler is live, inactive restart, GO in cleanup, nested transfer replacement, dynamic rebinding, debugger reentry, interrupts at polls and exhausted-stack reporting. Compare event traces, values, cleanup counts and final dynamic depth. Run the applicable ANSI conditions, restarts, control and multiple-value suites with a named result for every case. No unclassified skips or failures. The portable oracle is a smoke test.
* Generate deterministic seeded graphs with legal calls, loops, special bindings, forced collection, code replacement while suspended and exit targets at different depths. Compare against SBCL for defined behavior, shrink divergences and save seeds. Test invalid metadata and boundary failures against the ABI verifier. Force relocation at each distinct map PC. Verify retired bodies survive suspended callers and are reclaimed afterward.

## Performance decision rules

Use release builds, record compiler flags, CPU model/core, governor, kernel, revision and clock source. Pin one physical core, idle background compilation, alternate paired runs in randomized blocks, warm and calibrate each sample to at least 200 ms. Collect 21 fresh-process pairs, raw checksum, wall and CPU time, instructions, cycles, branches, branch misses, instruction-cache misses where available, bytes allocated and emitted text/map bytes. Mark unavailable counters explicitly. Report median paired ratio and bootstrap 95% interval with a fixed seed. Never subtract an empty loop as the headline.

Provisional budgets, open to revision with recorded data:

1. Zero host dispatches, managed activation allocations, argument heap copies and dynamic record pushes per warmed ordinary fixed call without dynamic constructs. Zero body conversions. Inspect machine code as well as counters.
2. With identical probe bodies compare mixed versus homogeneous edges for the same caller and callee work. Target upper confidence bound at most 1.05 for CPU time. Investigate intervals crossing the threshold, including code alignment and indirect prediction. Compare real TT/TO/OT/OO separately since bodies differ. Report absolute named-control cost versus SBCL separately. This control cannot establish a speculative win.
3. Compare carry versus explicit status, three versus four register results, caller-saved spills versus an experimental preserved-register build, and heat enabled versus disabled. Change one variable per build. Include zero-cost leaf, live-across-call pressure, many-value and rare-transfer workloads. Reject faster variants that break map composition, ordinary unwind or debugger entry.
4. Time reader, expansion, core lowering, emission, fixups, map validation, installation and first execution separately. Use 10,000 distinct 32-operation functions, large branchy forms, closures, cleanup-heavy code and a real macro-rich source load. See the [warm 32-operation corpus](../../bench/templates/README.md) for the initial measurement. Start with a target of 1M core operations/s per core for warm template emission including fixups and maps, excluding RX installation. Report p50/p95/p99 per function, throughput, peak RSS, text and metadata bytes per operation, cold startup and full load. Compare against a simple spill-everything emitter and against SBCL end to end. Track compile plus execute at 1, 10 and 10,000 invocations.
5. Preserve raw rows keyed by revision, workload, seed, caller, callee, sample and policy. Require correct answers before including timing. Use a dedicated machine for numerical gates and deterministic path assertions in ordinary CI.

## Live tiering acceptance

Run `sbcl --noinform --script tests/tiering.lisp` for reference results. The loop returns five values through a restart and cleanup. Its step function records an effect before returning five values to a pending addition. An optional ratio disrupts the fixnum profile. The reference checks the entire event sequence, sum, handler binding, restart, cleanup count and outer scope. It cannot prove that any tier transition occurred.

* Before baseline core acceptance, use synthetic fixtures to force the independent probe to round-trip at a loop header and after the step call, with relocation while staging. Verify exactly the same result and trace.
  On Linux x86-64, `cargo test --offline --test templates` runs
  `check_recovery` with two independently emitted baseline bodies sharing
  tagged homes. Switch at header 10000 and after call 20000, evacuating
  the nursery at each switch. Check the pending sum, all 40000 effects,
  10001 alternate iterations and relocation of a cons reachable only from
  the fifth returned value. Repeat with no ratio and with the ratio at
  0, 20000 and 39999. This probe uses a special binding for the log.
  Optimizer frame reconstruction and the reference restart remain separate
  tests.
* For T2, force OSR at header 10000 and force deoptimization after step 20000 returns in the same invocation. Require transition logs matching both keys, no second function entry and no repeated step. Separately train on integers, then require an actual speculative miss on the ratio with baseline recovery. Require a one-shot hot loop to promote under normal policy before it returns.
* Sweep forced exits through every guard, poll and suspended return, including nested inlining, closure aliases, arithmetic overflow, method changes, class changes and redefinition during compilation. Compare with baseline-only execution. Force GC during preparation, verify control token identity and exercise non-local exits immediately after resumption. Reject malformed recipes and failed imports without partial mutation.
* Force 10,000 alternating transitions in one invocation. Require bounded stack, retired-code and staging memory. Then enable backoff and verify the unstable site stops recompiling while unrelated sites still optimize. Report transition latency percentiles, deopt counts by reason, time to first OSR, speedup including compilation, text and metadata growth and baseline overhead with tiering disabled. Retain the ordinary call gates. Fail tests that silently stay in one tier.

## FASL load through first use

Require eg2 to match or beat SBCL on **each** workload for both LOAD and total elapsed wall time from immediately before LOAD through the first checked result. Neither an average across workloads nor a faster compiler offsets a regression. Use each implementation's own native FASLs produced from identical source. Run with default release safety and tooling, no debugger attached, no preloaded target definitions and no pre-resolved workload symbols. Check the result outside the timed region. Source compilation is a separate measurement.

On the Linux x86-64 reference host run from the repository root with a chosen CPU and the sibling Evergreen checkout or provide --ppcre pointing to CL-PPCRE 20250606-a2ea581. Use the bundled resident EGCL with --no-init --load (or --eg2 for a standalone --script adapter) and a monotonic GET-INTERNAL-REAL-TIME at microsecond resolution or better. The SBCL adapter uses CLOCK_MONOTONIC. Verify clock resolution before release comparisons.

```sh
taskset -c 0 python3 bench/fasl/run.py > control.csv
taskset -c 0 python3 bench/fasl/run.py --egcl ./target/release/egcl > paired.csv
python3 bench/fasl/compare.py paired.csv
```

The dedicated latency protocol uses one untimed compilation process per fixture per engine, removes the staged sources and touches artifact pages outside the timer. Each timed sample starts a fresh process, initializes its measurement function, loads each FASL once, then looks up and calls the last generated function or runs CL-PPCRE:SCAN. The 17 library files follow the pinned ASDF serial order without ASDF startup. Use 21 or more randomized paired trials. Unlike throughput trials, never pad a sample by reloading a module. The fixed-seed paired bootstrap takes 10,000 resamples. Require the upper endpoint of the 95% interval of the median eg2/SBCL ratio at most 1.00 in all eight comparisons. Missing, inconclusive or incorrect data cannot pass. Report p95, artifact bytes, first-call delta, startup and post-load traversal separately. Repeat cold-file tests on isolated machines with verified equivalent cache conditions. Do not use the warm control as cold evidence. Require parity for cold and warm loads on native targets with a matched SBCL. Mark unsupported comparisons unverified.

For cold-file runs on an isolated Linux host, install util-linux
`fincore` and set `TMPDIR` to a private directory on a disk-backed
filesystem. Use the same CPU, build and library revision as the warm
run. Save the control and paired samples separately.

```sh
taskset -c 0 python3 bench/fasl/run.py --cold > cold-control.csv
taskset -c 0 python3 bench/fasl/run.py --cold --egcl ./target/release/egcl > cold-paired.csv
python3 bench/fasl/compare.py cold-paired.csv
```

After each child reports readiness, it waits outside the timers.
The parent syncs each temporary FASL, requests eviction with
`POSIX_FADV_DONTNEED` on that file, and checks every fixture with
`fincore`. The parent releases the child only if every page count is
zero. No global cache flush is needed. This checks the Linux page
cache for the FASLs only. It says nothing about device caches or
process isolation. A shared-host run is diagnostic only.

Cold rows append `cache=cold` and `resident_pages=0` to the usual
columns. A failed check stops the run. Discard any partial output.
The comparison rejects mixed cache modes and missing cold evidence.

[Native FASL comparison](../../bench/fasl/parity.md) includes paired samples, clock checks, and remaining gaps.

[Reference samples](../../bench/fasl/sbcl.csv) on Linux x86-64, CPU 0, SBCL 2.6.10-1.fc44, Intel Core Ultra 7 255H. Medians in milliseconds are calculated independently. These historical warm-cache controls predate the paired run.

| Fixture | FASL bytes | LOAD | First call | Through first result |
|---|---:|---:|---:|---:|
| One function | 1,263 | 0.2524 | 0.0009 | 0.2537 |
| 128 functions | 38,744 | 0.5148 | 0.0013 | 0.5163 |
| 4,096 functions | 1,243,862 | 7.9648 | 0.0025 | 7.9671 |
| CL-PPCRE | 852,285 | 64.2935 | 4.0918 | 68.7895 |
