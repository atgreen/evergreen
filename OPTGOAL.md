```text
/goal Make the x86-64 T2 compiler emit tight code for ordinary,
undeclared library loops. Use EGCL-SEQUENCE::%SORT as the first
exemplar. Remove the store, reload and dispatch work that T2 now
emits around calls, joins and generic array access. Then
generalize each fix and show the gain on applications.

This goal extends GOAL.md. Everything there still applies,
including the project identity, architecture, engineering
practices, issue tracking, commit format and definition of done.
Where the two disagree about priorities, this document governs
while T2 code-quality work is active.

STARTING POINT

Read AGENTS.md, GOAL.md, docs/developer/register-allocation.md,
docs/developer/tiering.md, docs/developer/representation.md, compiler/assign.lisp,
compiler/live.lisp, compiler/regalloc.lisp,
compiler/assigned-x64.lisp and compiler/template.lisp
(CLEAR-LOCAL-HOMES). Also read the open Beads issues bliss-88cpt
(reload forwarding) and bliss-95113 (spill-home order). Read the
"Further decisions to test" section of docs/developer/register-allocation.md
(operand constraints and allocation quality). The eg2-* IDs that
section names are not in the current Beads database.

Produce the baseline listing with:

  echo "(disassemble 'egcl-sequence::%sort)" | target/release/egcl

from a `make release` build. On the release build at c4fcb0cb, the
%SORT object is 8,823 bytes with an 800-byte frame (0x320).

FINDINGS THAT MOTIVATE THIS GOAL

Measured from that listing. Offsets are into the %SORT object.

1. Spills sit at calls, not at definitions. Before every predicate
   call, each merge-loop iteration stores all 7 live values again
   (+0817..+085d). Four of them (src, dst, mid, end) do not change
   in the loop, and their homes already hold the right values.
2. Joins reload everything. After each inline store, all 7
   registers are reloaded (+1126..+1150, +1561..+158b) on a path
   that makes no call. Only one predecessor had the values in
   memory.
3. Call results take a round trip through memory: store to a home,
   reload at once, then store to a second home (+0a17..+0a25,
   +0bd5, +0c50, +0cc1, +0634, +0684, +0754). Register-to-register
   copy chains add to this (mov rdx,rax / mov rdi,rdx).
4. Dead stores write a register back to the home it was just loaded
   from (+0349, +053a, +0572, +05ca, +0c06, +0c1f). Some values have
   two homes at once (+0d3c..+0d51).
5. Every SSA value gets its own home, so the frame has about 100
   words. The prologue zeroes all of them on every call: 50 MOVUPS
   instructions, 372 bytes of code (+003a..+0174).
6. Almost every IR instruction is a "resume Before" point. If each
   point needs every variable in its canonical home, the allocator
   cannot keep values in registers. This is a likely root cause of
   items 1 to 4.
7. Each of the 5 inline AREFs and 3 inline (SETF AREF)s is a full
   generic dispatch: displaced headers, 6 element layouts and a
   boxing call. Together they take about 3.7 KB, around 42% of the
   object. SRC and DST are fresh simple-vectors that %SORT creates
   itself.
8. Loop indices bounded by a vector length still get fixnum tag
   tests and overflow checks on every increment. %LIMIT (MIN) is a
   full call 2 times per merge and once per pass.
9. Funcalls of PREDICATE and KEY resolve the callable inside the
   loop. KEY = NIL is tested twice per element.
10. Jump chains run up to 3 hops (+06b1 -> +2255 -> +06bc -> +1622),
    and a jump often skips over another jump.

CONSTRAINTS

- Keep the managed caller-saved ABI and the register conventions
  for arguments and results (docs/developer/abi.md, docs/developer/register-allocation.md).
  This was reviewed on 2026-12-20. HotSpot compiled Java code, SBCL,
  V8 and OCaml all treat managed registers as caller-saved. HotSpot's
  call-site OopMaps hold only stack slots, as EGCL's do. Their code
  quality comes from spill placement: SBCL PACK saves once and
  chooses stack TNs; C2 splits at the definition and
  rematerializes. Steps B to E port that placement. Do not propose
  a preserved register class unless profiles after B to E still
  show reload traffic across calls in hot loops. Even then, ask the
  user first.
- Keep deoptimization, OSR, GC root and debugger reconstruction
  exact. The GC and reconstruction contracts in docs/developer/tiering.md
  must stay distinct. A value may live in a register at a safepoint
  only if a side table recovers it.
- Keep VERIFY-ASSIGNMENT's independent symbolic replay. Extend it
  for every new placement freedom.
- Fix the compiler first. Change library source only when the
  library is plainly doing unneeded work. Every library change
  needs its own measurement and must not hide a compiler gap. File
  that gap as an issue.

PLAN, IN ORDER OF EXPECTED PAYOFF

Measure each step on its own. Land it only if it passes all gates.

A. Measure.
   - Add a bench for SORT and STABLE-SORT: simple-vector, list and
     string inputs; n = 8, 1,000 and 100,000; with and without
     :KEY; already-sorted, reversed and random inputs. Run matched
     SBCL baselines.
   - Add a static counter over T2 objects: spill stores, reloads,
     home-to-home copies, frame words, zeroing bytes and jump
     chains. Report it for %SORT and the resident compiler.
   - Add a dynamic counter from the same instruction classes over
     the hot loops of CL-JSON, CL-PPCRE and Babel.
B. Clean-home tracking during emission. A value stored to its home
   stays clean until it is redefined. Drop stores to a clean home
   (findings 1 and 4). Build on bliss-88cpt.
C. Spill at the definition, and hoist spill stores of loop-invariant
   values to the preheader (finding 1).
D. Coalesce call results into their final home or register, and
   remove copy chains (finding 3).
E. Join reloads: at a join, reload only the values used before the
   next clobber. Choose the join's register state by block
   frequency (finding 2).
F. Materialize state only at real safepoints. A resume point that
   cannot trap or poll needs no stores. Describe register-resident
   values through the recovery side table (finding 6). Measure
   whether B to E become simpler after this step.
G. Frame layout. Give T2-only temporaries shared, liveness-colored
   spill slots, separate from T1-compatible homes. Zero only the
   slots that are live across a safepoint before their first write
   (finding 5).
H. Type facts. Propagate SIMPLE-VECTOR from MAKE-ARRAY with no
   element type and from the internal sequence constructors. Use
   loop facts (0 <= i < length) to remove bounds, tag and overflow
   checks (findings 7 and 8).
I. Small helpers and calls. Inline the fixnum MIN/%LIMIT pattern.
   Hoist callable resolution out of loops. Unswitch loops on
   loop-invariant NIL tests such as KEY (finding 9).
J. Block layout and jump threading (finding 10).
K. Library follow-up, after the compiler work:
   - Insertion-sort short runs.
   - Skip a merge when its halves are already in order.
   - Copy run tails with REPLACE.
   - Cache the key of the element that stays.
   - For lists, write back into the original conses, or use a list
     merge sort.
   - Return at once when n < 2.

GATES FOR EVERY STEP

- make test, make test-selfhost, make test-asdf and make
  test-threads pass. make test-preview passes for changes to
  allocation or emission.
- tests/asdf/ssa.py --assign verifies every definition of the
  profiled image.
- Forced moving GC, deopt and OSR at legal sites in the changed
  shapes: calls in loops, joins, overflow slow paths and polls.
- Before-and-after static counters, object bytes for %SORT and the
  resident compiler, and the A benchmarks with paired runs. A
  change that adds code bytes must show runtime gains that pay for
  them.
- Cached Babel and CL-JSON round trips do not regress.

MILESTONES

1. %SORT merge loop: at most 2 stack stores and 2 reloads for each
   output element without :KEY. No prologue zeroing for slots that
   are written before the first safepoint. Report object size and
   frame words.
2. Simple-vector access in %SORT compiles to a bounds check (or
   none) and one load or store. The object is under 3 KB.
3. SORT of 100,000 random fixnums with #'< is within 2x of SBCL.
   Without :KEY, at most n·log2(n) predicate calls and no other
   calls in the merge loop.
4. The same allocator changes show a measured gain in CL-JSON,
   CL-PPCRE or Babel, with a count of the spills removed from the
   hot paths.

ISSUE TRACKING

Follow GOAL.md. File one Beads issue per plan step, under an epic
for this goal. Link the existing issues named in STARTING POINT.
Record listings, counters and timings in the issues.

GIT AND COMMIT POLICY

Follow GOAL.md and AGENTS.md. Use Assisted-by trailers, not
Co-Authored-By. Never add Signed-off-by. Use one branch per step.
Do not push, open pull requests or merge unless the user allows it
for this goal.

DEFINITION OF DONE

The goal is complete when milestones 1 to 4 are met on x86-64 Linux,
with reproducible evidence in bench/ and the issues. The AArch64 and
s390x emitters must either share the improvements or have filed,
scoped issues. docs/developer/register-allocation.md must describe the new
spill, join and frame policies. Report unmet criteria honestly.
```
