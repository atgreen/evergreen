# 🌲 Evergreen Scheme · faster than Racket

```text
/goal Read RACKETGOAL.md and execute it on eg-lisp. Make egscm run
Scheme faster than Racket CS on the fixed 20-program suite, in automatic
mode, with every answer verified. Replace the heap-continuation
trampoline with native calls and stack-captured continuations, pay down
the backend costs the spike measured, then add the optimizations Chez
does not have. Keep full R7RS behavior, including re-entrant
continuations. Prove every win and publish every loss. Explain each
step ELI18, celebrate verified milestones with banners and icons, and
commit and push small tested changes frequently to eg-lisp. Continue
until the gate at the end of this file is met. Leave main alone.
```

This goal extends [SCHEMEGOAL.md](SCHEMEGOAL.md) and [GOAL.md](GOAL.md).
Their engineering practices, issue tracking, commit format and benchmark
protocol still apply. Where they disagree about priorities, this file
governs while the work is active. The other rivals in SCHEMEGOAL.md
(Chez, Guile, Chibi) stay in the published tables, but only Racket
decides when this goal is finished.

## Why this goal exists

On 30 December 2026 Racket CS 9.2 was about 18 times faster than egscm
in automatic mode and about 15 times faster with T2 forced, as a
geometric mean over the 20 programs in [bench/scheme/v1.json](bench/scheme/v1.json).
Evergreen won one program, the floating-point sum.

The cause is how egscm runs a procedure call, not the quality of the
optimizer. Racket runs a Scheme call as a machine call on a native
stack. For every call it cannot prove safe, egscm allocates a closure
for the rest of the computation, pushes it on a list, wraps the callee
and an argument list in a transfer object, returns to a dispatch loop
and applies it there. Every parameter lives in a cons cell. The fast
paths in [languages/scheme/loops.lisp](languages/scheme/loops.lisp)
recognize particular source shapes, so each win has covered one
benchmark at a time.

A spike tested the alternative. It compiled calls as native calls and
tail calls as jumps, kept unassigned variables out of cells, and
disabled every loop recognizer. Results in forced T2, milliseconds per
v1 input, median of ten processes on a shared laptop:

| Program | Before | Direct calls | Racket CS | Still behind |
| --- | ---: | ---: | ---: | ---: |
| tak | 0.351 | 0.129 | 0.0333 | 3.9x |
| ctak | 3.19 | 0.517 | 0.0794 | 6.5x |
| cpstak | 13.57 | 1.44 | 0.112 | 12.9x |
| deriv | 11.12 | 0.813 | 0.0770 | 10.6x |

The gap on those four fell from about 52x to about 7.7x. Direct calls
are necessary and are not enough. The rest of the gap is in the shared
backend and runtime, which is why this goal spends most of its effort
there.

What the spike showed is still missing:

* **Closures are allocated by calling the Rust runtime.** cpstak spent
  43% of its samples there. The environment is a cons list.
* **Every activation is expensive.** A tail self-call through a global
  cost about 5.1 ns against 1.3 ns in Racket. tak cleared a 304-byte
  frame on every entry and checked the callee's tag and argument count
  on every call.
* **T1 has no tail jumps.** Automatic mode starts in T1, so tail loops
  overflowed the stack.
* **The native stack has a fixed depth.** A non-tail recursion 100,000
  deep failed.
* **Continuations could only escape.** The spike used catch and throw.
  The pinned R7RS suite passed every group in T2 except 6.10 Control
  Features, which stopped at the first re-entry.
* **Startup is dominated by the image checksum.** An empty program took
  about 0.33 s against 0.26 s for Racket.

## Start with evidence

Read [AGENTS.md](AGENTS.md), [bench/scheme/README.md](bench/scheme/README.md),
[bench/scheme/racket.md](bench/scheme/racket.md), the ABI in
[docs/developer/abi.md](docs/developer/abi.md) and the frontend in
[languages/scheme/compiler.lisp](languages/scheme/compiler.lisp).

Run `bd ready` and `bd prime`. The work is tracked under epic
`eg2-qt2r`. Its comments hold the spike results. Its blockers are
`eg2-dmrl` (inline closure allocation), `eg2-bi68` (activation cost),
`eg2-o3sf` (T1 tail jumps), `eg2-osko` (deep recursion) and `eg2-zdjt`
(re-entrant continuations). Related work: `eg2-dik` (speculation and
deoptimization), `eg2-p91j` (startup), `eg2-k4r1` (T2 worker restore
latency). File a bead for every discovery, follow-up and loss the moment
it appears, and close beads only with evidence.

The spike source may still exist in the worktree
`../evergreen-direct-spike` on the local branch `spike/direct-calls`,
uncommitted, behind an `EGSCM_DIRECT=1` build flag. Treat it as a
reference for what worked. It is throwaway code. Rebuild each part
properly with tests, and do not merge it as it stands. If the worktree
is gone, the description above is enough to proceed.

**First deliverable.** Before changing the compiler, rerun the full
20-program comparison against Racket CS at the current commit and commit
the raw samples and report. The published table predates several
changes. Every later claim is measured against this baseline.

## The work, in order

Do the stages in this order. Each stage must leave every test passing
and must be measured before the next one starts.

1. **A backend that makes a call cheap.** Allocate closures inline with
   a flat environment. Emit tail jumps in T1 and for calls with more
   than six arguments. Cut the cost of entering a body: clear only the
   frame slots that a collection can see, and call a known binding
   directly without the tag and count checks. These changes belong in
   the shared compiler and must also be measured on EGCL.
2. **Native calls for Scheme.** Compile a non-tail call as a call and a
   tail call as a jump, on every path, in T1 and T2. Guarantee proper
   tail calls for any number of arguments. Give deep non-tail recursion
   a stack that grows.
3. **Continuations from the stack.** Implement `call/cc` by capturing
   native frames using the existing collector stack maps, so a program
   that never captures a continuation pays nothing. Re-entry, multiple
   resumption, `dynamic-wind`, parameters, exceptions and `guard` must
   all behave as R7RS requires. Move winds and handlers out of Common
   Lisp special variables. Specify what happens at thread and foreign
   call boundaries.
4. **Cheap variables and known bindings.** Box only variables that are
   both assigned and captured. Treat definitions inside a library or
   program as known, so calls between them are direct and can be
   inlined. Keep redefinition at the REPL correct through invalidation.
5. **Primitives as ordinary compiler operations.** Compile every
   standard pair, vector, string, character and numeric procedure with
   an inline fast path whenever the binding is the standard one,
   regardless of the surrounding code shape. When the general path is
   at least as fast as a recognizer in `loops.lisp`, delete that
   recognizer. Keep the unboxed floating-point loop until its
   replacement is measured faster.
6. **Get ahead of Chez.** Parity is not the goal. Use what an
   ahead-of-time compiler lacks: inline through closures and
   higher-order calls using T1 profiles with deoptimization, keep
   floating-point values unboxed across calls, remove bounds checks and
   hoist loop-invariant work, and avoid allocating objects that never
   escape. Make strings and ports fast, since `string` and `read1` are
   Racket's weakest results. Bring startup below Racket's.

Alternate large structural steps with measurement. After each stage,
rerun the full suite and publish the table, including programs that got
slower.

## Rules that protect the result

* **No behavior is traded for speed.** Preserve the 16 library export
  lists and all 1,325 pinned checks in T1, T2 and automatic mode,
  `tests/languages/continuations.py`, and `make test-egscm`. Overflow
  into big integers, redefinition, shadowing, exceptions and collection
  during a call must all still work. Add an adversarial test with each
  optimization.
* **No benchmark special cases.** Reject anything keyed to a program
  name, a hard-coded answer, an unsafe arithmetic shortcut or work moved
  outside the timer. An optimization must be stated in terms of the
  language, and must help code the suite does not contain.
* **Shared work stays shared.** Put Scheme semantics in the frontend and
  general optimizations in the shared compiler. Check EGCL, egclj and
  egpy for regressions with `make test-lisps` and `make test-egpy`.
  Preserve WebAssembly. Explain and resolve any material regression
  before moving on.
* **Refactors and optimizations are separate commits.** A refactor that
  changes generated code is a bug in that commit. An optimization with
  no measured change has no evidence.
* **A fair comparison.** Use the protocol in
  [bench/scheme/README.md](bench/scheme/README.md): the same machine,
  inputs and algorithms, Racket CS in its recommended configuration with
  dependencies precompiled, interleaved processes in random order with a
  recorded seed, at least ten samples per case, exact output checks on
  every run. Record hardware, operating system, CPU settings and whether
  other work was running. Results taken on a busy shared laptop guide
  the work. Only a quiet, controlled machine supports a victory claim.

## Working style

Explain each step as if I were 18. Say what the program does, why it is
slow, how the change works and how we know it helped. Use plain words
and real numbers. When you profile, say where the time went.

Commit and push small tested changes frequently to `eg-lisp`. Check the
branch and upstream before each push, never force-push, preserve other
contributors' work and inspect the resulting CI. Each commit message
states what was measured and what was not verified, and ends with the
`Assisted-by:` trailer from [CLAUDE.md](CLAUDE.md). Keep private
comparisons out of Git. Do not publish a release.

Celebrate only verified results, with a short banner such as
**🌲🏆 tak now beats Racket CS** followed by the timings, machine,
result check and commit. Named milestones worth a banner:

* 🌱 the first program within 2x of Racket on the general path
* 🌿 the pinned R7RS suite passing in all three tiers on native calls,
  including re-entrant continuations
* 🌳 each additional program that beats Racket in automatic mode
* 🔥 the last loop recognizer deleted with no program slower
* 🚀 first launch faster than Racket
* 🏆 the full gate below

Report a loss as plainly as a win. A missed target is a result, so
record it on the bead with the numbers and say what it implies for the
next step.

## 🏁 Finished means

For each of the 20 programs, divide Racket's median time by Evergreen's.
Take the equally weighted geometric mean. The goal is met when the lower
95% bootstrap bound of that mean exceeds 1.0 in automatic mode, in two
sessions on different days, on a controlled machine, with every output
verified and no required result missing. Show forced T2 and T1 beside
it, the per-program wins and losses, and the first-launch and
end-to-end results separately.

All conformance, continuation, package, EGCL, egpy and WebAssembly
checks must pass at the same commit, and every published comparison must
be reproducible from a clean checkout with one command.

A faster subset, a harness, a roadmap or a successful build does not
complete this goal. If a criterion cannot be met, say which one, show
the evidence, keep it open and continue with the rest.
