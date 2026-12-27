# Register allocation for EGCL

Research and recommendation, 2026-12-14. The source baseline is
`2dad34e`. The implementation and resident measurements below follow
`3aa6f11`.

**Keep the Lisp SSA allocator.** Fix repeated range searches first.
Then measure which instructions force unnecessary moves before changing
spill or eviction policy. These address two different outcomes. Faster
lookup shortens compilation. Better operand constraints can improve
the code that users run.

## Evidence from EGCL

The [prebuilt ASDF experiment](../../bench/fasl/prebuilt.md) found that
stack T2 changed only 179 of 5,700 objects. An experimental allocator
with register assignment changed bodies accounting for 97% of recorded
backedges in a separate hot image. That still produced no clear
improvement in cached Babel loading. Changed bytes and loop entry
counts tell us little about the cost of instructions actually executed.

Two short samples during a particularly slow, experimental all-assigned
build found FRAGMENT-AT, interval endpoint accessors and generic number
comparisons prominent among Lisp samples. Runtime control dispatch
also dominated those samples. These observations motivated a separate
experiment. They do not assign a percentage of the entire build to
fragment lookup.

[Live analysis](../../compiler/live.lisp) already orders half-open segments
per SSA name. [Assignment](../../compiler/assign.lisp) splits segments
around barriers. Originally FRAGMENT-AT restarted a list traversal even
when the previous call already found the right fragment. A name with F pieces
and Q queries can require O(F × Q) tests. Queries come from multiple
passes, including tie selection, fixed transfers, recovery recipes,
edge moves and the independent verifier. Even a forward function walk
can visit an earlier point when following a backedge.

### Lookup replay

The [probe](../../bench/fragment-lookups.lisp) intercepts successful
FRAGMENT-AT calls in BUILD-ASSIGNED-MACHINE, through verification and
before emission. It checks ordering, compares the binary result with
the original fragment by EQ, and tries a cached fragment and its right
neighbor for forward queries. A miss incurs the full binary search cost.
The same cached index is shared across passes for that list. Count one
candidate per piece inspected. The probe derives the linear count from
the original hit's ordinal. It excludes index creation, hashes, cursor
bookkeeping, cache effects and time per comparison.

| x86-64 input | Queries | Longest list queried | Original | Binary | Cursor + binary |
|---|---:|---:|---:|---:|---:|
| Repository benchmark Core | 951 | 13 | 3,547 | 2,335 | 1,947 |
| 8 calls | 230 | 26 | 1,676 | 659 | 539 |
| 32 calls | 854 | 98 | 19,280 | 3,087 | 2,227 |
| 128 calls | 3,350 | 386 | 279,776 | 14,815 | 9,531 |
| 512 calls | 13,334 | 1,538 | 4,363,040 | 70,079 | 41,027 |

The synthetic chain keeps an argument alive across calls. Quadrupling
128 calls to 512 increases linear work 15.6×. The hybrid inspects 106×
fewer candidates at 512 calls, but only 1.8× fewer on the small kernels.
This is a count reduction, not a timing prediction. The AArch64 allocation
model produced the same chain counts. See [both targets](../../bench/fragment-lookups.csv).
All runs were SBCL-hosted on Linux x86-64. No target instructions were run.

Reproduce from the repository root with SBCL. The measured compiler
sources were isolated from unrelated register allocator edits.

```sh
set -e
lab=$(mktemp -d)
git archive 2dad34e | tar -x -C "$lab"
cp -f bench/fragment-lookups.lisp "$lab/bench"
mkdir "$lab/out"
(cd "$lab" && sbcl --noinform --no-sysinit --no-userinit --script abi/generate.lisp out)
(cd "$lab/runtime" && sbcl --noinform --no-sysinit --no-userinit \
  --script ../bench/fragment-lookups.lisp ../out/abi.lisp) >"$lab/report.csv"
cmp "$lab/report.csv" bench/fragment-lookups.csv
```

## What to take from other compilers

| Design | Technique and relevance |
|---|---|
| LLVM | [LiveRange::find](https://github.com/llvm/llvm-project/blob/main/llvm/lib/CodeGen/LiveInterval.cpp) partitions ordered ranges by end position. [advanceTo](https://github.com/llvm/llvm-project/blob/main/llvm/include/llvm/CodeGen/LiveInterval.h) advances an iterator. The next range can start after a hole. Check both endpoints before returning a location. |
| HotSpot and SSA linear scan | [C1](https://github.com/openjdk/jdk/blob/master/src/hotspot/share/c1/c1_LinearScan.hpp) tracks split children. [Wimmer and Franz](https://bernsteinbear.com/assets/img/wimmer-linear-scan-ssa.pdf) integrate SSA destruction with edge resolution and preserve lifetime holes. [C2](https://github.com/openjdk/jdk/blob/master/src/hotspot/share/opto/chaitin.cpp) builds interference graphs and coalesces. Both approaches still need correct operand locations. Replacing our allocator with graph coloring would leave the current query problem unsolved. |
| V8 Maglev | [The allocation contract](https://chromium.googlesource.com/v8/v8/+/refs/heads/15.4.12/docs/compiler/maglev/compiler-maglev-regalloc.md) makes fixed registers, temporaries, tied results and deoptimization inputs explicit. This is directly useful when replacing a T1 template in T2. |
| Cranelift regalloc2 | [Ion](https://github.com/bytecodealliance/regalloc2/blob/main/doc/ION.md) groups related ranges, evicts or splits on conflict, and switches from iteration to a fresh search over sparse gaps. Its tree answers physical interference queries. Our immediate problem is simpler, a point query for one SSA name. [Fastalloc](https://github.com/bytecodealliance/regalloc2/blob/main/doc/FASTALLOC.md) uses reverse traversal for compiler throughput. T1 already has a cheap path, so adding a third allocator needs independent justification. |
| regalloc3 | [The design](https://github.com/Amanieu/regalloc3/blob/main/DESIGN.md) collects uses, fills operand locations by walking assigned segments, models fixed constraints, and accounts for block frequency and rematerialization. [Register units and groups](https://github.com/Amanieu/regalloc3) are useful for overlapping registers and paired operands. Treat this as a design reference. |
| SBCL | [PACK](https://github.com/sbcl/sbcl/blob/master/src/compiler/pack.lisp) accounts for storage classes, conflicts and saves around operations. Compare emitted save and reload traffic on equivalent Lisp functions, including generic arithmetic, calls and multiple returns. |
| Ruby ZJIT | [The transition to global linear scan](https://railsatscale.com/2026-05-27-a-new-register-allocator-for-zjit/) explains the cost of requiring fixed locations at every block boundary. EGCL already tracks cross-block liveness and holes. Preserve that investment. |

## Indexed fragment lookup (eg2-gfib)

Keep lists for passes that visit adjacent fragments. For a name with
more than eight pieces, build a simple vector of references to those
same pieces after splitting and before register placement. Start and
end positions are final. The references see subsequent changes to
locations. Each index belongs to a single assignment.

Probe the last hit, then its successor on a forward miss. Binary search
the remaining prefix or suffix if necessary. Never substitute the
nearest fragment for a lifetime hole. A lookup can jump backwards at
any time, including when a verifier or an OSR pass starts. Test every
cursor against the linear answer at the cutoff, in holes and at exact
endpoints. The x86-64 regression also assigns the same machine with
and without the index and compares the full plan, recovery recipes,
move schedule and emitted object.

### Reproducing the resident comparison

Use a fresh archive for the benchmark switch. Both paths read the
switch once per assignment. All four processes use the same image,
function IDs and saved Core. The production compiler has no switch.

```sh
lab=$(mktemp -d)
git archive HEAD | tar -x -C "$lab"
taskset -c 3 python3 bench/fragment-compile.py "$lab" --prepare
taskset -c 3 python3 bench/fragment-compile.py "$lab" --name egcl.xc::decode-metadata
```

Time a single COMPILE-LINKED-T2 request after resolving the definition,
including the REPL command and reply. Verify installation and compare
the entire object outside that interval. Reject a run if it does not
exercise the requested lookup path or changes the query count.

On Linux x86-64 the indexed, linear, linear, indexed order gave the
following elapsed seconds in a profiled ASDF image. CHECK-FASL-CORE
ran on logical CPU 3 and DECODE-METADATA on CPU 4. A second four-run
sequence repeated the CHECK-FASL-CORE comparison. Results concern
compilation latency on these inputs only.

| Function | Linear seconds | Indexed seconds | Indexed / total queries | Object bytes |
|---|---|---|---:|---:|
| CHECK-FASL-CORE | 44.64, 45.36 | 2.58, 2.12 | 453,625 / 472,186 | 129,384 |
| CHECK-FASL-CORE repeat | 43.54, 45.91 | 2.13, 1.87 | 453,625 / 472,186 | 129,384 |
| DECODE-METADATA | 3.42, 3.46 | 0.36, 0.37 | 86,654 / 94,172 | 60,461 |

The production lookup passed `tests/asdf/ssa.py --assign` over all
7,261 definitions of the profiled loop-worker image in 198.54 seconds
(766 wide frames, 243,050 register fragments and 19,931,120 verified
object bytes). In the separate [prebuild experiment](../../bench/fasl/prebuilt.md),
building the 7,250-definition ASDF executable with T2 took 191.58
seconds versus 17.30 for T1 after bootstrap. The loop-worker fixtures
are absent from those two executables.

## Home facts and edge stores (bliss-dxpnq.2)

Every SSA name has a canonical home: the T1 slot of its variable.
Values that live in a register between calls are stored back to that
home on CFG edges, so a loop used to store each loop-carried value on
every iteration even when the slot already held it.

[Assignment](../../compiler/assign.lisp) now tracks *home facts*: the one
SSA name whose value each frame location holds. Facts cross an edge by
renaming each argument to its parameter. Entries are the meet over
predecessors, computed by optimistic forward iteration. OSR headers
and blocks reached by non-local transfers start with their parameters
alone. The function entry starts with no facts: a fused register entry
(X64-REGISTER-ENTRY) moves arguments straight to their registers and
delays the argument homes. An edge move into a slot that already holds
its parameter's value is dropped.

The replay follows VERIFY-ASSIGNMENT with three deliberate
differences:

- A full clobber keeps facts for values that span it at their assigned
  stack locations. On x86-64 these can include colored spill slots
  as well as canonical homes. The call's return mask traces those slots.
- A slow poll or arithmetic stub keeps a slot fact only when that slot
  is a root of the op's recovery recipe and already holds the recipe's
  value. The stub saves the register inputs to those homes, the
  helper may relocate them, and the fast path writes nothing.
- The outputs of full-clobber operations are not facts. The emitter
  can hand a call's primary result straight to its register
  (X64-RESULT-REGISTERS) without storing the home that the verifier
  models. An earlier version trusted that store and miscompiled
  %OBJECT-TEXT. Another seeded the entry with its argument homes and
  miscompiled an automatically promoted %GETHASH-UNLOCKED.

VERIFY-ASSIGNMENT starts each block from the same entry facts and
still checks every use, recovery recipe and edge contract.

Elision applies to unguided bodies, both release images and runtime
promotion. Bodies with entry checks, OSR entries or inlined origins are
excluded. The allocator trusts register outputs and the mandatory home
store of a linked function-cell load. It discards facts for a copy made
just before a call because X64-READER-TRANSFERS can skip the home store
when a guarded reader hits. Before that rule, an
automatically promoted %GETHASH-UNLOCKED read a stale home in
tests/asdf/default-promotion.py (bliss-dxpnq.13).

To debug a suspected bad fact, set `*check-held-moves*` in
assign.lisp. Each elided store becomes `cmp [slot],reg; jne ud2`
with the check number in R11, and `*print-held-checks*` prints the
function, edge, slot and source for each number. A release image built
this way loaded ASDF and passed the library tests with about 45,000
checks and no traps.

The original host-built %SORT experiment removed 29 of 170 frame
stores and 212 code bytes. Later changes packed the frame and
forwarded primary call results to registers.

## Register preferences and definition spills (eg2-xl8b)

The x86-64 release linker enables the same register preferences as the
runtime compiler. These complement the copy coalescing pass from #1620.
Remaining copies and two-address operations can share a register when
their live ranges do not overlap. A copy feeding only
a return has no register demand of its own. After coloring, it can
reuse its input's register if that register is free for the result.

Blocks containing only labels, jumps or returns can carry a register
through a join when every incoming edge supplies the same register.
This runs in reverse postorder after coloring. Unassigned backedges,
forced homes and interfering ranges prevent reuse. Extending this
rule through a second branch can duplicate a store on both exits.

When every outgoing edge needs the same register saved to the same
stack slot, `spill-shared-homes` can save it immediately after its
definition. The register must remain live in the same fragment through
the block exit, and the next instruction must have a free move slot.
Home facts then prove each edge store redundant. A store needed on
only one arm stays conditional.

Since #1613, a value live across a call can occupy a colored spill
slot. Different SSA names can reuse that slot at different times.
Before moving a store to the definition, `spill-slot-free-p` checks
that no other name occupies the slot between the proposed store and
the block exit. If the slot is busy, the allocator can still move a
store to the value's canonical home if every edge needs that store.
The usual restrictions on home elision apply.

If a value occupies an entire block but loses its register, the
allocator can use its canonical home as the spill slot. It first
checks that no other definition in the block uses the same home.
This lets the edge resolver reuse a value saved by a preceding call
without copying it into the spill area. Shorter fragments retain
the usual spill coloring.

An x86-64 fixnum literal local to one segment can also be reconstructed
at copies and register-only returns. Each use must accept an immediate
or be a recovery use. Full clobbers and canonical segments still require
homes. The verifier checks both the value and its defining site.

## Unconditional edge moves on x86-64 (eg2-zyrl)

An unconditional jump has one successor and reads no operands.
`schedule-assignment` can therefore emit its edge moves at the jump
site, after any input splits. Conditional transfers still use separate
stubs for taken-edge moves. Profiled bodies and forced exits keep the
original schedule so a forced Before exit sees the split locations.

When a conditional branch targets a label that immediately jumps
elsewhere, the layout pass can branch directly to that destination
and let the other arm fall through after its moves. This requires
the fall-through destination to follow the intervening jump, no
moves on the bypassed label or jump, and no return barriers. The
original label and jump remain out of line for other predecessors
and retain their recovery site IDs.

## Simple-vector stores on x86-64

The `SVSTORE` leaf from #1611 supersedes the earlier eg2-p9ik
experiment. It places the value in RDX before checking the vector in
RAX and the index in R11. This preserves all three operands for the
error helper. The write barriers use RCX and RSI. Other allocated
registers can survive the store. A proven literal index allows a
direct displacement.

If the innermost loop containing the store also has an operation that
clobbers every register, `demote-barrier-loop-stores` selects the
template store. This applies to the [SORT merge loop](../../bench/sort/README.md),
where the predicate call clobbers all registers. Keeping extra values
in registers until that call can add spills and reloads on every trip.

## Further decisions to test

**Direct assignment, eg2-vh7w.** For phases after placement, compare a
single ordered merge of uses and pieces per name against repeated searches.
For U sorted uses and F pieces that merge costs O(U + F). Store results by
operand occurrence, including repeated inputs, snapshot slots and phi
edge identity. Include definitions and implicit uses separately. Keep an
independent lookup for verifier queries and OSR. Measure extra allocation
because the existing live-use record lacks an operand ordinal.

**Generated code, eg2-0qai.** [Selection](../../compiler/select.lisp)
defaults many operations to templates with an all-register clobber.
[Splitting](../../compiler/assign.lisp) reserves their input through output
window. Even an ideal spill heuristic must respect that constraint.
Count dynamic spills, reloads, fixed shuffles and edge copies separately.
Identify the hottest avoidable barrier and expose its actual reads,
early clobbers, temporaries, ties and late outputs on each ISA. Keep the
conservative contract until the emitted instruction paths, including
errors and allocation slow paths, prove a narrower one. Preserve the
managed caller-saved ABI and register argument/result conventions.

**Allocation quality, eg2-5s1.** Today's occupied register positions
only grow. [LLVM greedy](https://github.com/llvm/llvm-project/blob/main/llvm/lib/CodeGen/RegAllocGreedy.cpp)
and Ion suggest a bounded second chance when a profitable piece loses.
Compare the weighted cost of moving the conflicting pieces with spilling
the incoming piece. Protect fixed reservations. Require progress, cap
retries and splits, and keep the existing legal placement as a fallback.
Prefer cuts outside hot loops and legal rematerialization of cheap
constants. Measure JIT latency tails and memory alongside runtime gains.
Avoid paying for global backtracking in the T1 emitter.

## Evidence required before adoption

Keep lookup-only and code-changing experiments separate. Compare lookup
answers with the original list oracle on random orders, gaps, adjacent
endpoints, backward edges, equal points and invalid requests. Require
identical deterministic object bytes, spill slots, moves and recovery
recipes for a lookup-only change. Record per-function fragment counts,
query counts by phase, peak temporary bytes, GC, compilation CPU and
p50/p95/max time in self-hosted builds. Start with a measured subset
and record progress per definition before repeating a full dump.

For changed placement, retain the independent symbolic replay in
VERIFY-ASSIGNMENT. [Cranelift's checker](https://github.com/bytecodealliance/regalloc2/blob/main/src/checker.rs)
and [focused fuzzing experience](https://cfallin.org/blog/2021/03/15/cranelift-isel-3/)
suggest generating pressure, parallel-copy cycles and rare control-flow
edges. Force a moving collection, OSR and deopt at legal sites. Test
before and after snapshots separately, stale copies after relocation,
packet depth, overflow arguments, multiple values and non-local exits.
Recovery-only inputs remain live even when their register priority is
zero. Keep [GC and reconstruction contracts](tiering.md) distinct.

Evaluate small kernels, large functions, closure-heavy and generic Lisp,
and the resident compiler. Report both instruction counts and paired
times across code placements. Use actual hardware for performance
claims on each ISA. Cached Babel remains a regression check.
