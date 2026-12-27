```text
/goal Make Linux s390x a Tier 1 EGCL port alongside Linux x86-64.
Tier 1 means the same conformance, the same features, both tiers at
comparable quality, native validation on real hardware for every
change, and release packages users can rely on. Work autonomously,
in small verified steps. Commit, push and merge often. Do not
regress or slow down any other port.

This goal extends GOAL.md. Everything there still applies,
including the project identity, architecture, engineering
practices, issue tracking, commit format and definition of done.
Where the two disagree about priorities, this document governs
while s390x work is active.

WHAT TIER 1 MEANS HERE

s390x is Tier 1 when all of these hold on physical s390x Linux and
are checked again before each release:

1. ANSI: the default build and the release build pass the same
   tests as x86-64 with the same settings. Any failure that x86-64
   does not have is a bug, not a platform note.
2. Features: everything docs/user/manual.md and docs/developer/targets.md
   offer on Linux x86-64 also works on s390x, or the document names
   a deliberate, justified difference. Today's list includes
   callbacks, stack exhaustion, runtime conditions, DISASSEMBLE,
   automatic T2, release images, self-hosting, FFI, sockets,
   fibers, saved images, egclctl and diagnostics. Floating-point
   traps are still missing.
3. Tiers: T1 and T2 cover the same Core operations as on x86-64.
   T2 has live OSR, linked readers, and packed double and integer
   lowerings, or documented equivalents. A failed guard drops back
   to T1 exactly as it does on x86-64.
4. Performance: on the bench/ suite, s390x T2 over s390x T1 is
   within 25 percent of the x86-64 T2 over T1 ratio for the same
   workload. Compare each architecture with itself, never s390x
   time with x86-64 time.
5. Self-hosting: tests/selfhost/rebuild.sh passes natively. The
   image SBCL builds on x86-64 and two s390x rebuilds stay
   byte-identical.
6. Release: make release, packages and saved applications work,
   and CI builds and smoke-tests them.

STARTING POINT (2026-12-27, main at 77a2b034)

Read AGENTS.md, GOAL.md, docs/developer/targets.md, docs/developer/bootstrap.md
("Native s390x builds"), docs/developer/tiering.md, docs/developer/abi.md,
compiler/template-s390x.lisp, compiler/assigned-s390x.lisp,
compiler/osr-s390x.lisp, compiler/s390x.lisp,
runtime/src/object/s390x.rs and runtime/src/entry-s390x.S. Then read
the merged PRs #1849, #1850, #1852, #1854 and #1858. Each one
ported an x86-64 mechanism, and their messages say what was
verified.

Measured on cfarm191 (s390x, Debian 13, 8 CPUs, 15 GiB):

- ANSI, default build: 21,941 of 21,954. x86-64 passes 21,942. Both
  fail the four disputed LOOP tests and the eight EXP and EXPT
  underflow tests. s390x also fails MAKE-ARRAY.28: a 10,000-deep
  READ exhausts the 8 MiB stack because T1 frames hold a home per
  temporary, which is about 160 bytes for a small function.
- ANSI, release build: 21,938. MAKE-ARRAY.28 passes there.
  EXPT.ERROR.4 to .7 fail: s390x runs with floating-point traps
  masked and has no counterpart to runtime/src/code/float.rs, so an
  inline T2 single-float operation that overflows yields infinity.
- The threads, FFI, ports and socket suites, and
  tests/selfhost/rebuild.sh, pass. tests/asdf/repl.py fails only its
  packed double-float allocation check, because s390x has no packed
  double lowering.
- T2 gains are small: fib(30) takes 41 ms in T1 and 38 ms in T2.
  compiler/assigned-s390x.lisp has about 450 lines, against about
  6,800 in assigned-x64.lisp. Live OSR targets are x86-64 only:
  COMPILE-LINKED-OSR and COMPILE-HELPER-OSR decline elsewhere.
- Many shared paths still test (eq *machine-target* :x64). Each one
  is a candidate s390x gap. Find them with
  grep -n ':x64' compiler/*.lisp compiler/bootstrap/*.lisp, and with
  cfg(target_arch = "x86_64") in runtime/src.

HOW TO WORK ON s390x

Use cfarm191.cfarm.net over ssh. It has Rust under ~/.cargo, but no
SBCL. The proxy rejects scp, so copy files with
ssh HOST 'cat > FILE' < FILE.

- Bootstrap host: set EGCL_HOST_LISP to EGCL 0.0.10
  (~/bin/egcl-main), with EGCL_DISABLE_T2=1. It runs the stage-zero
  scripts quickly. The cross-compiler step under it takes more than
  25 minutes and about 9 GB, so do not wait for it.
- Fast path: the cross-compiler program and its output do not depend
  on the machine that runs them. Let the s390x build save its request
  (the egcl-xc-*.lisp program, with the legacy-host.lisp prelude, and
  the unit), run it under SBCL on x86-64, and return the output as
  the host's standard output. A cached answer keyed by a hash of the
  program and the unit gives a full native build in about a minute.
  Commit a supported version of this tool, in tests/targets or
  compiler/bootstrap, before relying on it in CI or documentation.
- Native EGCL as host: once the current egcl is a good host, prefer
  it to 0.0.10 for stage zero, and measure the time.
- Clean up after yourself on the shared machine. Keep work under one
  directory, remove scratch files, and do not touch files you did not
  create.

CONSTRAINTS: DO NOT INTERFERE WITH OTHER PORTS

- Guard target-specific code with the target: *machine-target* or
  *target-architecture* in Lisp, and cfg(target_arch) in Rust. Never
  change what x86-64, AArch64, ppc64le, Windows, macOS or Android
  emit, except through a shared fix that you name and verify on that
  target.
- Shared code may become target-generic, for example a host_target
  helper in place of Target::X64. Then x86-64 behaviour and output
  must stay identical. Check this with the x86-64 suites, and with
  tests/selfhost/rebuild.sh where it applies.
- Before each push, run cargo clippy for s390x, and cross-check
  x86-64 and AArch64 Linux. CI covers the rest. When a change touches
  shared code, wait for the x86-64 bootstrap and native-execution
  jobs before merging. For a change confined to s390x code, merging
  without waiting is fine.
- Do not lower another port's tests or expectations to make s390x
  pass.

PLAN, IN ORDER OF EXPECTED PAYOFF

1. Floating-point traps. Make every nonfinite inline float result in
   T1 and T2 follow the configured traps. Either redo the operation
   through the arithmetic helper, or port float.rs using the FPC
   trap masks and SIGFPE with a landing region. Fixes EXPT.ERROR.4
   to .7. Also check the masked case: with traps disabled, results
   must be infinities or NaNs, not errors.
2. Frame size. Shrink T1 frames, for example with home packing as
   on x86-64, so deep recursion matches x86-64 depth. Fixes
   MAKE-ARRAY.28 in the default build.
3. Conformance parity. Close every remaining :x64-only shared path
   that changes behaviour, such as operand sampling, linked readers
   and error links. Re-run ANSI in default, release, combined and
   --compile modes, with --loop-final-index last and
   --trap-underflow as well.
4. T2 quality. Grow assigned-s390x.lisp toward x86-64 parity. Start
   with the shapes bench/ shows to be hot: calls and returns, generic
   arithmetic, array access and loops. Then add packed double and
   integer lowerings, linked readers and live OSR, so
   COMPILE-LINKED-OSR and COMPILE-HELPER-OSR work on s390x. Measure
   each step with listings and timings.
5. Native CI. Run the full suites on physical s390x for each pull
   request, or at least nightly, through a native runner if one is
   available. Until then, run them on cfarm191 and record the results
   in each pull request. Keep the QEMU package job.
6. Release. Ship s390x release packages built with T2, document
   s390x as Tier 1 in README.md and docs/developer/targets.md, and
   remove the platform caveats that no longer apply.

GATES FOR EVERY STEP

- Build natively on cfarm191, from a clean tree synced to the
  branch.
- Run tests/threads/run.sh, the four tests/ffi suites,
  tests/ports/run.sh, tests/sockets/sockets.py and the ASDF suites.
  For any compiler change, also run the ANSI suite. Record counts
  and compare with the last known numbers in this document or in
  the issue.
- When T2 changes, test a forced T2 compilation of the affected
  functions (EGCL_FORCE_T2=PACKAGE::NAME), not only automatic
  promotion, which depends on timing.
- Run Clippy for s390x, and cross-check x86-64 and AArch64.

MILESTONES

1. Release ANSI matches x86-64 with the same settings.
2. Default ANSI matches x86-64 with the same settings.
3. The first T2 benchmark meets the Tier 1 ratio.
4. Live OSR works on s390x.
5. Native CI or a recorded native validation routine is in place,
   with release packages built in T2.
6. The documentation declares s390x Tier 1.

COMMUNICATION

Explain what you are doing and why as you go: the finding, the
hypothesis, the experiment and the result. When a milestone lands,
or a test that used to fail now passes, say so plainly and celebrate
it, with the before and after numbers. Report failures and dead ends
just as plainly. When you are waiting on a long build or test run,
say what is running and how long it usually takes.

ISSUE TRACKING

Follow GOAL.md. File an epic for this goal with one issue per plan
step. Record listings, ANSI counts and timings in the issues. The
existing issues eg2-2ec.8.8 (CAR and CDR failure links) and
eg2-zt7e.75 (stack exhaustion, done for s390x) belong under it.

GIT AND COMMIT POLICY

Follow GOAL.md and AGENTS.md. Use Assisted-by trailers, not
Co-Authored-By. Never add Signed-off-by. Use one branch per step,
named s390x-<topic>. The user allows pushing, opening pull requests
and squash-merging for this goal. Merge frequently, as soon as a
step's gates pass. Say in each commit message what was verified on
physical s390x and what was not.

DEFINITION OF DONE

The goal is complete when all six Tier 1 criteria hold on physical
s390x with reproducible evidence in the issues and bench/, and no
other port has regressed. Report unmet criteria honestly.
```
