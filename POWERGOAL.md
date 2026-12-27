```text
/goal Make Linux ppc64le a Tier 1 EGCL port alongside Linux x86-64.
Tier 1 means the same conformance, the same features, both tiers at
comparable quality, native validation on real POWER hardware for
every change, and release packages users can rely on. Work
autonomously, in small verified steps. Commit, push and merge
often. Do not regress or slow down any other port.

This goal extends GOAL.md. Everything there still applies,
including the project identity, architecture, engineering
practices, issue tracking, commit format and definition of done.
Where the two disagree about priorities, this document governs
while ppc64le work is active. S390XGOAL.md is the sibling goal for
s390x. Its order of work is a good model, and its merged pull
requests show how each x86-64 mechanism was ported.

WHAT TIER 1 MEANS HERE

ppc64le is Tier 1 when all of these hold on physical POWER Linux,
on a kernel with 64 KiB pages, and are checked again before each
release:

1. ANSI: the default build and the release build pass the same
   tests as x86-64 with the same settings. A failure that x86-64
   does not have is a bug, not a platform note.
2. Features: everything docs/user/manual.md and
   docs/developer/targets.md offer on Linux x86-64 also works on
   ppc64le, or the document names a deliberate, justified
   difference. That covers callbacks, stack exhaustion, runtime
   conditions, DISASSEMBLE, automatic T2, release images,
   self-hosting, FFI, sockets, fibers, saved images, egclctl,
   diagnostics and floating-point traps.
3. Tiers: T1 and T2 cover the same Core operations as on x86-64.
   T2 has profiling, live OSR, linked readers, and packed double and
   integer lowerings, or documented equivalents. A failed guard
   drops back to T1 exactly as it does on x86-64.
4. Performance: on the bench/ suite, ppc64le T2 over ppc64le T1 is
   within 25 percent of the x86-64 T2 over T1 ratio for the same
   workload. Compare each architecture with itself. Never compare
   POWER time with x86-64 time.
5. Self-hosting: tests/selfhost/rebuild.sh passes natively. The
   image SBCL builds on x86-64 and two ppc64le rebuilds stay
   byte-identical.
6. Release: make release, the packages and saved applications work
   on ppc64le with T2, and CI builds and smoke-tests them.

STARTING POINT (2026-12-27, main at 77a2b034)

Read AGENTS.md, GOAL.md, S390XGOAL.md, docs/developer/targets.md,
docs/developer/bootstrap.md, docs/developer/tiering.md and
docs/developer/abi.md. Then read the ppc64le code:
compiler/template-ppc64le.lisp, runtime/src/object/ppc64le.rs and
runtime/src/entry-ppc64le.S. If they have landed, also read
compiler/ppc64le.lisp, compiler/assigned-ppc64le.lisp and
compiler/select-ppc64le.lisp. Read the s390x pull requests #1849,
#1850, #1852, #1854 and #1858, and the AArch64 profiling and OSR
work in compiler/osr-aarch64.lisp. Use AArch64 only for
instruction-level patterns. x86-64 behaviour is the reference.

In review on 2026-12-27:

- PR #1848 (ppc64le-runtime-parity) adds:
  - STORAGE-CONDITION on stack exhaustion in threads, fibers and the
    main thread;
  - runtime errors through the arity signaller;
  - foreign callbacks;
  - a stack touch that uses stdux. Power kernels before 5.9 grow a
    stack only for a store with update of r1.
- Branch ppc64le-t2 adds the ssa, allocated and T2 tiers. On a
  smoke test they give the same results as T1. Profiling, OSR and
  --tier auto are refused on ppc64le for now.

Measured natively on cfarm135 (POWER9, 128 threads, 64 KiB pages,
AlmaLinux 8, kernel 4.18, glibc 2.28), with the branches above:

- The FFI suites pass: scalars 66, aggregates 22, embedded, and
  callbacks 38.
- Sockets 98, tests/ports/run.sh and every tests/threads suite pass.
- ANSI has not yet been run on POWER. That is the first
  measurement to take.
- The preview suite, the tier tests, self-hosting and bench/ have
  not been run natively. They need SBCL on the machine, or the
  cross-compiler fast path described below.

Known gaps:

- runtime/src/code/float.rs is x86-64 only, so floating-point traps
  are missing. On POWER the trap enables are in the FPSCR (VE, OE,
  UE, ZE, XE). The MSR FE0 and FE1 bits, set through
  prctl(PR_SET_FPEXC), choose precise SIGFPE delivery.
- T2 has no profiling, checkpoints, OSR or automatic promotion. The
  release image has no resident T2 code.
- DISASSEMBLE on ppc64le lists raw words, because there is no
  decoder yet.
- The native CI job is a QEMU package smoke test, and #1857 skips
  full architecture checks on pull requests.
- compiler/assigned-ppc64le.lisp has about 460 lines, against about
  6,800 in assigned-x64.lisp.
- Shared paths that test (eq *machine-target* :x64) are candidate
  gaps. Find them with:
  grep -n ':x64' compiler/*.lisp compiler/bootstrap/*.lisp
  Find the runtime ones by searching runtime/src for
  cfg(target_arch = "x86_64").

HOW TO WORK ON POWER

Use cfarm135.cfarm.net (user green) over ssh with BatchMode. It has
gcc, Rust and the IBM Advance Toolchain in /opt/at15.0. Do not put
/opt/at15.0/bin first on PATH. Its gcc links against glibc 2.34,
which the system loader rejects. If a test needs a newer python3,
symlink only that binary into a private directory.

- Cross-build, then copy. On x86-64, make ppc64le under QEMU takes
  about 14 minutes. Link against an AlmaLinux 8 sysroot made from
  the machine's own glibc 2.28 libraries. A binary linked against a
  current Fedora sysroot needs GLIBC_2.39 and will not start on
  cfarm135. Copy egcl, egcl-bootstrap, egclctl and the cold image
  with ssh HOST 'cat > FILE' or scp -O, then run the suites
  natively. Commit a supported version of the sysroot recipe and
  the copy script, in tests/targets or compiler/bootstrap, before
  relying on them in CI or documentation.
- Template-only changes need only a relink of egcl-bootstrap,
  because it embeds the compiler sources. Runtime changes change the
  image fingerprint, so they need a full build.
- Bootstrap host: SBCL can be built under ECL on the machine. It is
  slow, so do not block on it. The s390x fast path also works here.
  The cross-compiler program and its output do not depend on the
  machine that runs them. Run the saved egcl-xc-*.lisp request under
  SBCL on x86-64, and cache the answer by a hash of the program and
  the unit.
- Old kernels matter. Test on a 4.18 kernel with 64 KiB pages.
  Anything that touches memory far below r1, or assumes 4 KiB
  pages, will fail there before it fails anywhere else.
- Clean up after yourself on the shared machine. Keep work under
  one directory, keep the load modest, remove scratch files, and do
  not touch files you did not create.

CONSTRAINTS: DO NOT INTERFERE WITH OTHER PORTS

- Another agent is working on the AArch64 port. Do not edit
  template-arm64.lisp, aarch64.lisp, assigned-aarch64.lisp,
  select-aarch64.lisp, osr-aarch64.lisp or object/arm64.rs. In
  shared files, add :ppc64le or powerpc64 clauses next to the
  existing ones rather than rewriting them.
- Guard target-specific code with the target: *machine-target* or
  *target-architecture* in Lisp, and cfg(target_arch) in Rust. Never
  change what x86-64, AArch64, s390x, Windows, macOS or Android
  emit, except through a shared fix that you name and verify on that
  target.
- Shared code may become target-generic. When it does, x86-64
  behaviour and output must stay identical. Check this with the
  x86-64 suites, and with tests/selfhost/rebuild.sh where it
  applies.
- Before each push, run cargo clippy for ppc64le and cargo check for
  x86-64, s390x and AArch64 Linux. When a change touches shared
  code, wait for the x86-64 bootstrap and native-execution jobs
  before merging. For a change confined to ppc64le code, merging
  without waiting is fine.
- Do not lower another port's tests or expectations to make ppc64le
  pass.

PLAN, IN ORDER OF EXPECTED PAYOFF

1. Land the open work. Merge PR #1848, then the T2 tiers from
   ppc64le-t2, each with native cfarm135 results in the pull
   request.
2. Measure ANSI. Run the default and release builds natively, then
   triage every failure that x86-64 does not have. Record the
   counts here and in the epic.
3. Floating-point traps. Port float.rs using the FPSCR enable bits,
   PR_SET_FPEXC and SIGFPE with a landing region, or redo nonfinite
   inline results through the arithmetic helper. Check the masked
   case too: with traps disabled, results must be infinities or
   NaNs, not errors.
4. Profiling, OSR and automatic T2. Follow the AArch64 design:
   profile sites address their counters with BCL, MFLR, ADDIS and
   ADDI; leaf stubs update the counters with ldarx and stdcx.; add
   checkpoints and an osr-ppc64le.lisp; teach the verifier the new
   shapes. Then build resident T2 into the release image, as #1852
   and #1858 did for s390x.
5. T2 quality. Grow assigned-ppc64le.lisp toward x86-64 parity.
   Start with the shapes bench/ shows to be hot: calls and returns,
   generic arithmetic, array access and loops. Then add packed
   double and integer lowerings, linked readers and live OSR, so
   COMPILE-LINKED-OSR and COMPILE-HELPER-OSR work on ppc64le.
   Measure each step with listings and timings.
6. DISASSEMBLE. Decode Power ISA 3.0 instructions with their
   operands, so listings read like x86-64's.
7. Conformance parity. Close every remaining :x64-only shared path
   that changes behaviour, such as operand sampling, linked readers
   and error links. Run ANSI again in default, release, combined and
   --compile modes, also with --loop-final-index last and
   --trap-underflow.
8. Native CI and release. Run the full suites on physical POWER for
   each pull request, or at least nightly, through a native runner
   if one is available. Until then, run them on cfarm135 and record
   the results in each pull request. Ship ppc64le packages built
   with T2. Document ppc64le as Tier 1 in README.md and
   docs/developer/targets.md, and remove the caveats that no longer
   apply.

GATES FOR EVERY STEP

- Build from a clean tree at the branch's commit, then test those
  binaries on cfarm135.
- Run tests/threads/run.sh, the four tests/ffi suites,
  tests/ports/run.sh, tests/sockets/sockets.py and the ASDF suites.
  For any compiler change, also run the ANSI suite. Record the
  counts and compare them with the last known numbers in this
  document or in the issue.
- When T2 changes, force T2 compilation of the affected functions
  (EGCL_FORCE_T2=PACKAGE::NAME or --tier T2), and compare the
  results with T1. Do not rely only on automatic promotion, which
  depends on timing.
- Run the verifier unit tests in runtime/src/object/ppc64le.rs and
  Clippy for ppc64le. Cross-check x86-64, s390x and AArch64.

MILESTONES

1. PR #1848 and the T2 tiers are merged.
2. ANSI is measured natively, and release ANSI matches x86-64 with
   the same settings.
3. Floating-point traps work, and default ANSI matches x86-64.
4. Automatic T2 and OSR work on ppc64le, and the release image
   carries T2.
5. The first T2 benchmark meets the Tier 1 ratio.
6. A native CI job, or a recorded native validation routine, is in
   place.
7. The documentation declares ppc64le Tier 1.

COMMUNICATION

Explain what you are doing and why as you go: the finding, the
hypothesis, the experiment and the result. When a milestone lands,
or a test that used to fail now passes, say so plainly and
celebrate it, with the before and after numbers. Report failures
and dead ends just as plainly. When you wait on a long build or test
run, say what is running and how long it usually takes.

ISSUE TRACKING

Follow GOAL.md. Epic eg2-30hw tracks this goal. Keep one child issue
per plan step, and record listings, ANSI counts and timings in the
issues. eg2-zt7e.75 (stack exhaustion, done for ppc64le in #1848)
is related.

GIT AND COMMIT POLICY

Follow GOAL.md and AGENTS.md. Use Assisted-by trailers, not
Co-Authored-By, and never add Signed-off-by. Use one branch per
step, named ppc64le-<topic>. The user allows pushing, opening pull
requests and squash-merging for this goal. Merge frequently, as soon
as a step's gates pass. Say in each commit message what was verified
on physical POWER and what was not.

DEFINITION OF DONE

The goal is complete when all six Tier 1 criteria hold on physical
POWER with reproducible evidence in the issues and bench/, and no
other port has regressed. Report unmet criteria honestly.
```
