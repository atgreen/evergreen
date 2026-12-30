# 🌲 Evergreen Scheme · completeness and speed

```text
/goal Read SCHEMEGOAL.md and execute it on eg-lisp. Make egscm a complete,
practical Scheme for writing and shipping real applications. Finish the
R7RS-small conformance audit, implement the Red and Tangerine libraries
of R7RS-large, grow portable SRFI and package coverage, and expose the
best of Evergreen through Scheme. Make automatic T2 beat Chez Scheme,
Guile, Racket and Chibi on a fair, reproducible suite. Prove every win
and publish every loss. Preserve EGCL and WebAssembly. Keep egclj and
egpy tested internally and out of distributions. Explain each step ELI18,
celebrate verified milestones with banners and icons, and commit and push
small tested changes frequently to eg-lisp. Continue through the acceptance
criteria. Leave main alone.
```

## Start with evidence

Read [AGENTS.md](AGENTS.md), the [Scheme guide](docs/user/scheme.md),
[language tests](tests/languages/README.md) and the current implementation.
This goal supersedes the Scheme and distribution priorities in
[LISPGOAL.md](LISPGOAL.md). Preserve other contributors' work. Check the
branch and upstream before each push. Never force-push.

Run `bd ready` and `bd prime`. Track work, discoveries, blockers, evidence
and closure in Beads. Look up the existing work on package demand, startup
and independent conformance tests (`eg2-fs2d`, `eg2-jqmp`, `eg2-4rb4`).
Sync with the matching project. If the identity mismatch in `eg2-p2n9`
persists, preserve both histories and report it. Keep going on independent
work. Keep personal comparisons and other private material out of Git.

**First deliverable** — reproduce the existing results and commit a
benchmark harness with baseline data before optimizing anything. Run a
small end-to-end example from a clean checkout, through the REPL, script,
saved native executable, Node and browser. Record the commit, toolchains,
inputs, commands and failures. Show where the first slow program spends
its time. Fix one measured bottleneck, repeat the comparison, then expand
the work. Alternate compatibility and performance work throughout.

## What a Scheme programmer should get

1. **A trustworthy language.** Audit every required form, procedure and
   behavior against the [corrected R7RS-small report](https://standards.scheme.org/corrected-r7rs/r7rs.html).
   Maintain a clause-to-test index. Distinguish required behavior, optional
   features, unspecified results and extensions. Preserve the 16 library
   export lists and all 1,325 pinned Chibi checks. Add an independently
   maintained corpus and differential tests against other Schemes. Reduce
   disagreements to minimal programs and resolve them from the standard.
   Include macro hygiene, exact arithmetic, Unicode, shared cyclic data,
   multiple values, exceptions, dynamic loading and proper tail recursion.
   Stress multi-shot continuations across garbage collection, dynamic-wind,
   parameter changes, promotion and fallback. Fix every confirmed required
   behavior gap. Publish exclusions with reasons.
2. **A substantial standard library.** Pin the [R7RS-large](https://r7rs.org/)
   Red and Tangerine library definitions and map their names to the
   [portable interfaces](https://docs.scheme.org/guide/r7rs-portable/).
   Track evolving proposals separately. Support the applicable Scheme and
   SRFI import names with shared bindings and accurate feature detection.
   Prioritize hash tables, comparators, sorting, strings, sets, generators,
   bitwise operations, regular expressions and formatting. Prefer portable
   reference code with provenance, licenses and upstream tests. Specialize
   measured bottlenecks while preserving the portable behavior. A stub or
   an import that only resolves earns no coverage credit.
3. **An ecosystem that works.** Use SRFI 64 and upstream test runners.
   Survey at least ten additional independent packages from Snow Fort and
   Akku, freeze the selection and record blockers before porting. Get at
   least ten additional suites passing, including examples from both
   managers. Preserve failures and skips in the published matrix. Test
   installation, conflicting paths, imports, includes and compiled
   applications in clean environments. Pin and verify inputs. CI must
   reject absent tests, wrong counts, unexpected failures and silent skips.
4. **Useful Evergreen facilities.** Provide documented Scheme libraries
   for threads, fibers, synchronization, files and processes, networking,
   C interop, profiling and debugging. Reuse the runtime. Demonstrate safe
   ownership, cancellation, error handling, foreign callbacks and GC
   behavior. Specify continuation boundaries across threads and foreign
   calls. Advertise only capabilities available on the current host.
   Include runnable examples and a platform matrix.
5. **A pleasant path to deployment.** Keep the banner, interactive editing,
   useful error locations and recovery, script arguments, exit status and
   `egscm --build OUTPUT FILE` reliable. Run saved applications twice
   after deleting their sources. Check deferred initialization and dynamic
   imports at launch. Ship a useful command-line application using external
   libraries and a browser example. Test Linux x86-64, wasm64 under Node
   and interactive Chrome and Firefox. Measure startup, peak memory and
   shipped bytes for each supported deployment. Document host requirements.

## 🏁 What counts as beating another Scheme

T1 is the quick compiler. T2 is the optimizing compiler. Automatic mode
starts in T1 and can promote frequently executed code. Users should see
the benefit with the default settings.

* Pin [r7rs-benchmarks](https://github.com/ecraven/r7rs-benchmarks) and
  publish a fixed, versioned list of at least 20 portable programs before
  tuning. Include numeric loops, recursion, dispatch, closures, lists,
  allocation, vectors, strings, parsing and continuations. Add at least
  three end-to-end workloads, including one using third-party libraries.
  Verify exact outputs or justified numeric tolerances on every run.
  Check that increasing the input actually increases the work.
* Use the same physical Linux x86-64 machine, inputs, algorithms, precision,
  safety guarantees and resource limits. Pin compiler versions and publish
  invocation scripts. Give each competitor its recommended optimized
  configuration. Keep dialect adapters minimal and reviewable. Use each
  implementation's normal compiled execution mode where available. Record
  hardware, OS, CPU settings, build flags and memory limits.
* Report fresh-process latency, build time, time to reach T2, warmed
  execution, allocation, GC time, peak resident memory and artifact size
  separately. Compare scripts with scripts and applications with comparable
  deployments. Include all startup and compilation costs in end-to-end
  measurements. Keep the work observable and include GC during timed runs.
* Run `egscm --tier t1`, `--tier t2` and `--tier auto`. Confirm the tier
  of the hot procedures with diagnostics in a separate instrumented run.
  Record promotion, guards, exits and recompilation. Report time spent
  waiting for the optimizer. Show that forced T2 gains reach automatic mode.
* Interleave implementations in randomized order with a recorded seed.
  Use a documented warm-up rule, at least ten independent process samples
  per case and a second session on a different day. Publish raw samples,
  medians, dispersion and 95% bootstrap confidence intervals. Record crashes,
  timeouts, unsupported cases and all slowdowns. A missing required result
  blocks a suite victory. Keep the original baseline when adding cases.
* **The goal is an overall win against each of Chez Scheme, Guile, Racket
  and Chibi.** For each rival compute its median time divided by Evergreen's
  median time per program. Take the equally weighted geometric mean across
  the fixed warmed suite. Require the lower 95% confidence bound to exceed
  1.0 in both sessions for automatic mode. Show the forced T2 results and
  the improvement over T1 alongside it. Publish the individual program
  wins and losses, plus separate end-to-end results. A single faster example
  deserves a named milestone. Reserve the overall claim for the full gate.

## Make T2 earn the result

Trace a real Scheme program from `languages/scheme/compiler.lisp` through
`languages/core.lisp`, shared Core, generated machine code and the runtime.
Use profiles, allocation counts and disassembly to choose changes. Investigate
boxing, closure cells, continuation allocation, generic arithmetic, call
dispatch, bounds checks, tail calls, inlining and promotion delays. Start
with the largest measured cost. Keep Scheme semantics in the frontend and
put generally useful optimizations in the shared compiler.

For each optimization, add a reproducer, an adversarial correctness case
and a before/after measurement. Exercise overflow into big integers,
redefinition and shadowing, GC, exceptions and failed assumptions after
side effects. Verify fallback never repeats effects. Reject benchmark-name
special cases, hard-coded answers, unsafe arithmetic shortcuts and changes
that hide work outside the timer. Check regressions in EGCL and other
frontends. Explain and resolve material regressions before declaring victory.

## Verification and reporting

Run the focused checks on each change. At milestones run `make test-egscm`,
`make test-lisps`, `make test-egpy`, `make test-scheme-packages`, the
applicable shared compiler and runtime suites, the Wasm checks and package
install tests. Keep performance smoke tests in CI. Use a controlled runner
for performance claims. Provide one command to reproduce each published
comparison from a clean checkout.

Ship only Common Lisp and Scheme language binaries. Keep Clojure and Python
source builds and regression tests working. Check the actual RPM, DEB,
archive, WebAssembly and release manifests. Keep preview language packages
out until explicitly authorized. Do not publish a release as part of this goal.

Explain each step as if I were 18. Say what the program does, why it is
slow or wrong, how the change works, and how we know. Celebrate only
verified results with a short banner such as **🌲🏆 T2 wins on list traversal**.
Give the actual timings, machine, competitor, result check and commit.
Update the user guide, compatibility tables and performance report as
you go. Push tested milestones to `eg-lisp` and inspect the resulting CI.

Finish when the five user outcomes, the performance gate and regression
checks are all supported by reproducible evidence. Report any unmet
criterion plainly and keep it open. A benchmark harness, a roadmap or a
successful build alone does not complete this goal.
