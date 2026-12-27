# Make Evergreen Common Lisp on AArch64 a top-tier port

```text
/goal Read ARM64GOAL.md and follow it. Bring native Linux AArch64 to
the same practical quality as x86-64 Linux, using real AArch64 hardware
for every claim that depends on generated code, the ABI, or the runtime.
Start from a fresh, recorded baseline. Work through correctness,
compatibility, safety, performance and operational gaps until the
AArch64 port meets the definition of done. Commit, push and merge each
coherent verified improvement frequently. Report progress in clear
increments, celebrate concrete wins, and explain the next action and
what its evidence showed.
```

Make native AArch64 Linux a first-class Evergreen Common Lisp target
alongside x86-64 Linux. Users should be able to build, bootstrap, run
ordinary Common Lisp, load compiled files, use the runtime and diagnose
failures with the same confidence they have on x86-64. Preserve the
language's semantics, memory safety, moving-GC correctness and the
project's release requirements. Do not claim parity by hiding tests,
weakening checks or relying only on emulation.

This goal extends `GOAL.md` and the repository's engineering practices.
Read `AGENTS.md`, `GOAL.md`, `tests/known-failures/aarch64.txt`, the
AArch64 compiler and runtime documentation, and `.multigr8/lessons.md`
when that file exists. Run `bd prime` and inspect relevant open beads
when the CLI is available. Treat the known-failure list as a prioritized
work queue: reproduce each failure on native hardware, determine whether
it is a compiler/runtime defect, a portability defect in the test, or an
unsupported feature, and record evidence for its disposition.

## Establish the baseline

Use a real AArch64 Linux system such as cfarm. Record the full source
revision, OS and kernel, CPU model, page size, Rust and C toolchains,
linker, available target libraries and relevant environment. Keep the
host clean: use a clearly named checkout and temporary build locations,
remove only files created for this work, and leave unrelated home files
alone.

Run the supported native build and bootstrap from a clean checkout.
Capture the complete results for Rust unit and integration tests,
preview tests, compiler and runtime probes, self-host tests, library,
ASDF, thread and GC suites, and the documented validation commands.
Compare with x86-64 Linux at the same source revision. For each suite,
record pass, fail, skip and unsupported counts plus the first actionable
failure. Keep failures visible; never turn an unavailable test into a
pass or a zero.

## Close the correctness and compatibility gap

- Verify the AArch64 calling convention, stack alignment, register and
  vector preservation, frame layout, unwind behavior, signal handling,
  foreign calls and process startup against the platform ABI.
- Validate both compiler tiers and transitions wherever supported:
  code installation, calls across tiers, promotion, OSR, deoptimization,
  condition landing, closures, multiple values, tail calls, lexical
  exits, rest and keyword arguments, and redefinition.
- Exercise allocation and precise moving GC at every relevant safepoint.
  Test root maps, derived pointers, stack scans, concurrent or parallel
  execution where supported, heap exhaustion and collection under
  stress. Use native hardware for generated-code and memory-order claims.
- Bring FASL and image production, relocation, verification, cross-build
  behavior and source-free loading to parity. Test both compact and wide
  object encodings where the target supports them.
- Match the x86-64 library, ASDF, stream, condition, thread and command
  line behavior. Distinguish architecture-independent bugs from features
  that genuinely depend on x86-64 facilities.
- Remove an entry from `tests/known-failures/aarch64.txt` only after its
  native test passes and the relevant CI check agrees. Fix portability
  assumptions in tests when they reject valid AArch64 behavior.
- Add focused regression coverage for each repaired defect and ensure
  CI builds and executes it on native AArch64 Linux. Keep the native job
  representative of the local validation; do not silently substitute a
  cross-build or emulator for hardware coverage.

## Reach and measure performance parity

Establish repeatable native AArch64 baselines for compilation, startup,
numeric and sequence workloads, allocation and GC, calls, closures,
streams, threads and representative applications. Compare against
x86-64 Linux and a suitable native AArch64 Common Lisp where available.
Document CPU, affinity, compiler settings, heap and GC settings, warmup,
commands, raw repetitions, counters and uncertainty.

Use profiles and hardware counters to identify the largest real gaps.
Optimize generated AArch64 code, runtime boundaries, allocation and
collector paths, and hot library call sites based on measurements.
Preserve semantics and safety. Re-run correctness and memory-safety
checks after code-generation changes, and keep raw before/after evidence
for every performance claim. Avoid optimizing one benchmark at the
expense of ordinary Lisp workloads.

## Work and report in small verified steps

Choose the next item from reproduced failures or measured gaps. Make
one coherent change, add or improve its regression test, run the narrow
test first, then the relevant native suites. Check the diff and build
state. Commit with the repository's required `Assisted-by:` trailer and
say what was not verified. Push and merge each coherent, verified change
frequently, following repository policy. Keep the branch current and
avoid bundling unrelated changes.

During the work, tell the user what you are testing, what the hardware
showed, what changed and what comes next. Mark real milestones with
specific evidence and celebrate them plainly; do not call the port
finished while significant known failures, unverified safety paths or
unmeasured performance gaps remain. If blocked, state the exact missing
capability and the next action that can resume progress.

## Definition of done

The native AArch64 Linux build, bootstrap and release checks pass. The
supported correctness, library, ASDF, thread, GC and self-host suites
pass on native hardware, with every remaining exclusion documented,
reproduced and justified as an actual platform limitation. CI covers the
same supported path on native AArch64. There are no unexplained failures
or stale known-failure entries. Performance baselines are reproducible,
major regressions are fixed or documented with evidence, and the port's
quality is comparable to x86-64 Linux for supported behavior. Report the
final revision, suite totals, remaining limitations and measured
performance comparisons.
