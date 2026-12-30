```text
/goal Read OPTGOAL.md and follow it. Work through epic eg2-xj59 in
the order given here. Fix the confirmed bugs first. Then build a
byte-identical object check, and use it to delete the legacy T2
pipeline and merge the duplicated ports into shared code. Make the
Core contract table the single source of op properties. Only after
that, generalize the optimizations, so each one is written once for
every target. Continue until the definition of done is met or
genuinely blocked.
```

This goal extends GOAL.md. Everything there still applies,
including the project identity, engineering practices, issue
tracking, commit format and definition of done. Where the two
disagree about priorities, this document governs while this work
is active. The previous OPTGOAL.md (the %SORT register-allocation
goal) is in git history at d850927e3.

WHY THIS ORDER

The compiler grew by porting a file to the next target and then
adding special cases to one port at a time. Today an optimization
must be written up to four times, and the copies already disagree.
So the order is:

1. Fix the bugs. They are small and need no refactor.
2. Build the safety net: a byte-identical object comparison.
3. Subtract. Delete the pipeline that nothing needs.
4. Centralize knowledge in the contract tables, with identical
   output.
5. Merge the duplicated ports into shared code, with identical
   output.
6. Generalize the optimizations. They now land once and reach
   every target, and each one is measured.

A refactor step that changes output is a bug in that step. An
optimization step that does not change output has no evidence.
Keep the two kinds of step separate. Never mix them in one commit.

STARTING POINT

Read AGENTS.md, GOAL.md and `bd show eg2-xj59` with each child
issue. Read compiler/core.lisp (*CORE-CONTRACTS*) first. It is the
design the rest of the compiler should use. Do not trust prose
documentation over code. Several docs describe a design that
changed later. Confirm each claim in an issue against the code
before you act on it, and correct the issue where it is wrong.

The review that produced the epic was done at bc604753e by reading
the code. Only these were confirmed by execution or close reading:

- eg2-xj59.1: reproduced on egcl 0.3.1.
- eg2-xj59.4: confirmed in the code.
- eg2-xj59.6: confirmed in the code.
- The legacy T2 reachability in eg2-xj59.11: checked against
  runtime/src/bin/egcl/native.rs and preview.lisp.

Treat everything else as a well-founded hypothesis.

CONSTRAINTS

- Keep deoptimization, OSR, GC roots and debugger reconstruction
  exact. Keep VERIFY-ASSIGNMENT's independent replay. Keep the
  security role of the runtime object verifiers. A shared verifier
  must reject at least everything that each per-target verifier
  rejects today.
- Keep the managed ABI and the register conventions.
- Generalize from the contract table, not from op names. If an op
  needs a new property, add a contract field. Do not add another
  `(member op '(...))` list.
- One shared layer per concern. Do not add a third style of target
  dispatch. Today the code uses global hooks, ECASE on the target,
  redefinition by load order and binary IF on s390x. Replace these
  with one target-description struct and a capability set.
- Prefer deletion. Before you add a helper, a flag or a layer, check
  whether you can remove the code that needs it.
- Never recognize benchmark names, inputs or checksums.

PHASE 0. SAFETY NET (do this before any refactor)

0a. Golden objects. Add a tool, for example tests/golden/run.sh,
    that compiles a fixed corpus to EGC1 objects for every target
    the cross-compiler supports: x64, s390x, aarch64, ppc64le and
    wasm64. The corpus is the resident compiler, the lisp/ library,
    and tests/targets plus the tier tests, at tiers T1, T2-assigned
    and T2-osr. The tool records a hash of each object and a
    readable diff on mismatch. It needs no QEMU, because it only
    compiles. It must run in a few minutes.
0b. Static counters. Report code bytes, frame words, spills,
    reloads and guard counts for each target. Reuse any counter the
    tree already has before you write a new one.
0c. Record a baseline for both at the starting commit in the
    epic. Run the benchmarks in bench/ that GOAL.md names on x86-64.

PHASE 1. BUGS (independent; any order, small commits)

- eg2-xj59.1: ASH with a huge count aborts the process. Signal a
  Lisp condition instead, and add the reproducer as a test.
- eg2-xj59.5: octet_slice_mut undefined behaviour. Run Miri on the
  affected code if that is practical.
- eg2-xj59.4: %remove-duplicates and function-object tests.
- eg2-xj59.6: ranges.lisp :sub endpoint. Dispatch on the op.
- eg2-xj59.3: NOTINLINE ignored. Add one INLINABLE-P guard and use
  it in every clause.
- eg2-xj59.2: arm64 single-float traps. First write a test under
  QEMU that shows the bug, then fix it in T1 and in assigned T2.
- eg2-xj59.7, .8, .9: inconsistencies between ports. Fix by making
  one function the truth. Phase 4 may absorb some of these. If so,
  fix them there, and say so in the issue.
- eg2-xj59.10: make CI exercise the production AArch64 emitter.

These steps may change golden objects. Regenerate the golden set
in the same commit, and explain each change in the message.

PHASE 2. SUBTRACT

- eg2-xj59.11: delete the legacy specialized T2. This is
  build-ssa, allocate-registers and solve-liveness in optimize.lisp
  and regalloc.lisp, plus x64.lisp, s390x.lisp, aarch64.lisp and
  ppc64le.lisp. First move ppc64le-arithmetic-immediate. Make
  "T2" mean T2-assigned. Port or delete the tests and benches that
  use the old path.
- In the same issue, decide the fate of assigned-arm64.lisp and
  a64.lisp, and of select-*.lisp (the --tier ssa diagnostic).
  These are either test-only or diagnostic. Delete them, or reduce
  each to one target-neutral file. Record the decision.

Gate: golden T2-assigned and T2-osr objects are byte-identical.
Forced-T2 objects are expected to change. Show that they now equal
the T2-assigned objects.

PHASE 3. ONE SOURCE OF OP KNOWLEDGE (output identical)

- eg2-xj59.12: derive every op list from *CORE-CONTRACTS*. This
  covers terminators, branch targets, conditional branches,
  failure-slot ops, clobbers, stores, clonable ops and the numeric
  set in CHECK-T2-SUPPORT. Add a machine-op contract table for
  selected ops, with pure, fixnum-result, commutative, guard,
  clobbers-nothing and a CSE key. Replace the scattered
  *MACHINE-TARGET* tests with a per-target capability set.
- Add a test that fails if a literal list of Core or machine op
  keywords appears outside the contract tables.

Gate: every golden object is byte-identical. Where an old list
differed from the derived property on purpose, keep the
difference. Name it as an explicit contract field and give the
reason in the issue.

PHASE 4. MERGE THE PORTS (output identical)

Do these in this order. Each one makes the next one smaller.

1. OSR. Write one parameterized compile-osr-pair and emit-osr-entry,
   then delete osr-aarch64.lisp, osr-ppc64le.lisp and osr-s390x.lisp.
   This is in eg2-xj59.16.
2. Assigned bridges (eg2-xj59.16). Add a t2-target struct with
   register roles, primitive emitters and capabilities, and one
   generic emit-assigned with per-target hooks. Do ppc64le and
   aarch64 first, because they are the closest copies. Then do
   s390x, then x64. Define compile-linked-t2 once. Move the
   target-neutral Core rewrites and proofs out of
   assigned-x64.lisp into neutral files, so other targets can use
   them. Do not turn them on for other targets yet. That is
   Phase 6.
3. RISC T1 emitter (eg2-xj59.15). Write each helper once over a
   register-role and primitive struct, starting with ppc64le from
   arm64. Then do s390x. It needs compound primitives for memory
   operands. Add one tag-test driver for all five ports. Write one
   IEEE fault-check table and one exec fp-traps constant. Make
   a64-logical-immediate use a64-mask.
4. Runtime verifiers (eg2-xj59.17). Write one header parse and one
   generic finish over an Isa trait. Name the fixup kinds and the
   state kinds. Use the stricter arity-patch rule everywhere. In
   the same issue, add one sync_text, put relocation next to each
   verifier, add a resume index in install_body, and add fixnum
   decode helpers.
5. Front end (eg2-xj59.18). Dispatch the operator through a table
   in expanded-expr-1. Turn library-binding into data in
   *LIBRARY-FUNCTIONS*. Write the SETF places as a table.
6. Library (eg2-xj59.19). The cleanups listed in the issue.

Gate: every golden object is byte-identical. For the runtime, use
the existing verifier tests, and add rejection tests for each
malformed form that a per-target verifier rejects today. For the
front end and the library, use make test-selfhost and golden
objects. Record the net lines removed for each step.

PHASE 5. ONE DATAFLOW SOLVER (eg2-xj59.14)

Write one solver that is edge-sensitive, iterates in RPO, and
widens on retreating edges. Express each existing analysis as an
instance of it. Do this one analysis at a time: liveness, fixnum
must-sets, ranges, then home facts. For each analysis, compare the
old and new results on the whole corpus before you delete the old
code. Remove the 64-pass give-up in assign.lisp. Then consider a
reduced product lattice, if it removes code: tag x interval x
minimum vector length.

Gate: golden objects are byte-identical. If the new solver is
strictly more precise, move that step to Phase 6 and measure it.

PHASE 6. GENERALIZE THE OPTIMIZATIONS (output changes, measured)

Each optimization is written once in the shared layer and turned
on for every target whose capability set allows it. Land each one
on its own.

1. Constant folding on every op whose result range is a single
   value and that cannot fail on that path (eg2-xj59.13).
2. Value numbering over Core before selection, keyed by contract
   purity, for all targets. Delete the x64-only gate in
   live.lisp:951 (eg2-xj59.13).
3. Dead-code removal as a mark-sweep over SSA names, across
   blocks (eg2-xj59.13).
4. Port the single-target peepholes to the shared layers:
   - branch-over-jump inversion;
   - tag-test and branch fusion;
   - interval mask;
   - immediate operands and compare-with-immediate (one FITS-IMM-P
     per target);
   - fixnum-mask elision;
   - profile-guided compile-linked-t2.
5. Turn on, for aarch64 and ppc64le, the neutral rewrites that
   Phase 4 moved out of assigned-x64.lisp. Turn on inlining there
   once inline exits are verified.
6. General loop-invariant code motion into preheaders, for pure
   ops and for checked ops that dominate every latch. Remap the
   recovery states of hoisted checked ops. VERIFY-ASSIGNMENT must
   check that remapping.
7. Source-level folding of *PURE-FUNCTIONS* on constant arguments.
   Do rationals and characters first. Fold floats only with
   semantics that match the target.

Gate for each item: the PHASE 0 counters and the GOAL.md
benchmarks, before and after, with paired runs. A change that adds
code bytes must show runtime gains that pay for them. Add forced
moving GC, deopt and OSR at legal sites in the changed shapes.

PHASE 7. RUNTIME PERFORMANCE (eg2-xj59.20)

Do this after Phase 6. Use profiles to choose among:

- a page-granular space table for object lookup;
- an xor_bytes table cache;
- netpoll wake batching, with the fired mark set before the wake.

Each change needs a benchmark that shows it matters.

GATES FOR EVERY STEP

- make test, make test-selfhost, make test-asdf, make
  test-threads and make lint pass. Also run make test-preview for
  compiler changes.
- Golden objects: byte-identical for every refactor step. Where
  output changes, the commit explains each change.
- For changes that touch a port, run its cross build and the
  target suites under QEMU (make aarch64, make s390x, make
  ppc64le, tests/targets/run.sh), or the wasm64 build. If a target
  could not be run, say so in the commit message.
- tests/asdf/ssa.py --assign verifies every definition of the
  profiled image.

MILESTONES

1. Every Phase 1 bug is fixed and has a regression test.
2. The legacy T2 pipeline is gone. There is one T2 per target.
3. No literal op list remains outside the contract tables, and a
   test enforces this.
4. Phases 4 and 5 are complete with byte-identical golden objects.
   Record the net compiler lines removed. The review estimated
   5,000 to 7,000.
5. Constant folding, value numbering and dead-code removal run on
   every target, with measured gains on aarch64 and s390x under
   QEMU counters, and on x86-64 in wall-clock time.

ISSUE TRACKING

Follow GOAL.md. Use the existing epic eg2-xj59 and its children.
Do not file duplicates. Split a child issue when one step needs
several commits. Record in the issues the golden results, the
counters, the lines removed and any review claim that turned out
to be wrong.

GIT AND COMMIT POLICY

Follow GOAL.md and AGENTS.md. Use Assisted-by trailers, not
Co-Authored-By. Never add Signed-off-by. Use one branch per step.
Add a Fixes: trailer when the commit that caused a bug is known.
Do not push, open pull requests or merge unless the user allows it
for this goal.

DEFINITION OF DONE

The goal is complete when milestones 1 to 5 are met, each child of
eg2-xj59 is closed or closed with a recorded reason, and the golden
tool and the op-list check run in CI. Report unmet criteria
honestly.
