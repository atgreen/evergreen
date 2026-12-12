# Speculative SSA, deoptimization and on-stack replacement

All three capabilities are required for Tier 2. Promotion changes future calls. OSR changes the current invocation at a loop boundary. Deoptimization resumes the same logical computation in Tier 1. All three destinations are native. The [ordinary ABI](abi.md) remains independent of compilation policy.

## Shared contract from Tier 1

Assign stable operation, block, lexical binding and loop IDs in shared core before optimization. A resume key is (definition identity, semantic revision, core operation, phase, incoming edge). Code version is separate. Never resume a redefined function using its new source. Pin the original core, baseline and literal pool until all dependents retire.

| Phase | Exact state on entry |
|---|---|
| Before operation | Operands evaluated in order, including pending outer operands. The operation has not executed. |
| After operation | Effects committed once. Result count and live values available. Continue at the successor. |
| Loop header | Incoming edge selected and parallel assignments completed. Next iteration's test and body have not run. |
| After call | Normal return consumed into homes, including any needed result packet. A transfer instead follows the existing exceptional edge. |

Tier 1 emits a compact index from resume keys to canonical tagged homes and native labels. Include loop headers and every potential guard, call continuation and invalidation poll selected by core lowering. Use cold landing stubs to reload the template register cache. Normal execution does not construct packets for deoptimization. A later pass may introduce a guard only if it can prove equivalence to an indexed state. Otherwise keep generic code. Compress shared layouts and measure the baseline cost.

## Speculation and recovery metadata

Collect bounded per-site histograms for tags, callable identities, layouts and misses. Profiles suggest hypotheses. Guards or verified dependencies establish correctness. Start with fixnum arithmetic plus overflow checks, monomorphic calls and simple array layout checks. Keep bounds checks unless proven redundant. Guard the actual resolved function at the semantic call point, preserving evaluated arguments. A miss after resolution retains that callable if selection has committed. Guard generic dispatch against method and class changes. Respect NOTINLINE. Do not carry assumptions about mutable array storage across calls or polls without revalidation.

Attach immutable, shareable FrameState nodes to guards, invalidation polls, OSR entries and suspended call continuations. Each node contains the resume key, effect position, parent inline state, callable and closure, live bindings and temporaries, pending evaluated operands, result context and exact packet when live, dynamic-chain anchor, control tokens and suspended cleanup state. Model signaling and potential non-local transfer as effects. Never move a guard across a visible effect unless its new state describes that exact position.

FrameState inputs are real SSA uses. Dead-code elimination preserves recovery-only values. After register allocation lower each input to a tagged register or slot, raw typed location, literal handle, alias or bounded pure reconstruction recipe. Raw numeric values need exact boxing semantics. Preserve float bits. For virtual objects allocate once per identity, root all shells, then fill fields so aliases and cycles survive. Initially forbid virtualization of escaping objects, dynamic records and captured mutable cells. Never replay loads from mutable storage, calls, user allocation hooks or conditions. Reject missing inputs, invalid PC ranges, cyclic recipes, incompatible shapes and unmapped tagged roots. GC maps identify roots. Recovery maps additionally describe how to rebuild logical frames.

## Transition protocol

1. A backedge poll or optimized cold exit spills into mapped homes. Pin both code owners. Link a per-execution transition descriptor with source PC, target key, phase, live-location map and rooted staging storage. Collector and debugger can observe the source and staged roots during preparation.
2. Validate revision, target label, dynamic prefix, stack capacity, dependency epochs and all conversions. Stage parallel moves before overwriting any source. Collection during boxing updates writable homes. Reserve mandatory recovery space before entering optimized code, including worst-case suspended inline continuations and materialization. Decline optimization when recovery cannot be bounded. Failed OSR admission simply continues baseline. An invalid optimized assumption may never resume unchecked code.
3. Commit in a bounded no-poll window using the [private jump convention](abi.md). Install destination homes, change the active map and body, then release staging roots. No allocation, user code, condition delivery or lock acquisition during commit. Preserve the original return address, physical caller, pending transfers, handlers, restarts, special bindings and catch identities. Transition alone runs no entry defaults, cleanup or exit hooks.
4. For an inlined chain, stage caller continuations from outermost to innermost. Enter the outer baseline resume stub. Use real native calls to private resume stubs for nested inline frames, building proper return PCs and maps. The innermost resumes at its exact key. On return each parent consumes values or propagates transfer status at its saved call continuation. Preflight all frames before commit. Initially reject inlining that would require relocating an address-exposed dynamic record. Keep such calls ordinary and fully optimizable inside their own bodies.

## On-stack replacement

At a hot backedge queue a job keyed by definition, revision, loop ID, entry shape and dependencies. Continue baseline during compilation. Poll for a ready target at subsequent bounded backedges, including a single invocation with no further calls. Compile an extra SSA predecessor supplying loop-carried phi inputs from the baseline header state. Recheck every assumption that normal entry dominates but this predecessor bypasses. Import pending expression operands, closure cells and current dynamic context. If a check fails, continue at that same header without incrementing or repeating an iteration. Background workers operate on immutable snapshots and never inspect a running stack.

Install a loop target separately from ordinary entry. OSR replaces the current frame suffix. A matching deopt restores it without adding another physical caller. Repeated round trips must use bounded stack and staging memory. Exercise loops inside handlers and protected forms. Defer admission during an active transfer or incomplete entry. Record explicit refusal reasons.

## Invalidation and feedback

On guard failure, jump to exact baseline recovery or a verified generic slow edge for a local miss. Require real deoptimization paths even when local repairs are available. A fixnum overflow resumes before generic addition with original operands, never with the wrapped result. A type failure following a side-effecting call resumes after the call.

Publish only after rechecking definition and dependency versions under the installation lock. For assumptions elided across operations, request a cooperative rendezvous before exposing an incompatible mutation. Revoke ordinary and loop entries, mark affected active frames and suspended callers, then publish the change. Resume active frames through deoptimization and suspended callers through mapped return barriers before stale assumptions can be used. Never wait for a rendezvous holding the installation lock. Preserve exceptional returns. For assumptions that cannot be protected by this protocol, guard each use. Redefinition changes subsequent global lookups while existing invocations and captured functions retain their own definitions.

Log definition, code version, loop, site, reason, source and destination keys, bytes reconstructed and elapsed time. Count misses by site and assumption. As an initial policy double the heat threshold on repeated exits, disable that speculation after three consecutive failures in a revision and keep generic optimization available. Reset on new revision. Cap logs and compilation queues. Expose forced entry, forced OSR, forced deopt and disabled modes for deterministic tests.

## Profile-guided optimization and inlining

Use shared aligned 32-bit approximate heat per definition revision and loop, independent of workers and fibers. Keep it in a nearby nonmoving writable data page. Increment by relaxed atomic load and relaxed atomic store. Concurrent bumps can be lost. No ordinary Rust data races, locked increments or per-fiber allocation. For x86-64 budget MOV from RIP-relative slot, ADD, MOV back, CMP and JAE to cold handling. For Arm budget ADRP, LDR, ADD, STR, CMP and B.HS. Check the threshold in the slow path, claim the queued state with a separate CAS, reset the interval and back off if full. Saturate before wrap. A stale bump affects sampling only. Neither correctness nor version publication depends on heat. Test shared hot sites spread across many fibers and measure cache-line contention against no instrumentation.

Assign stable site IDs before lowering. Collect detailed profiles only on sampled slow paths for edges, loop trips, type pairs, call targets, closure code identity and effective method versions. Sample hot sites into four-entry histograms plus other. Merge sampled batches at epoch boundaries, decay counts by halving and freeze a revision-keyed snapshot for each compiler job. Use weak identity tokens. No profile data keeps arbitrary closures alive. Record profile age, decisions and decline reasons. Replay snapshots in deterministic tests.

Use edge frequencies for block layout, cold splitting and register priorities. Initially consider dynamic inlining after 256 samples and 95% dominance. Try a two-way guarded chain if two targets cover 98% and the combined site passes the budget. Always keep a generic miss. Start with depth four, 64 core operations per candidate, no recursive expansion and 25% caller growth with a minimum allowance of 16 operations. Charge guards, slow paths and recovery metadata. Tune against code size, instruction misses and total elapsed time.

Inline direct lexical bodies and guarded named calls. For closures guard code identity and pass the actual live environment. For generic calls guard applicable class layout and effective method version including method combination. Preserve CALL-NEXT-METHOD context or decline. For sequence functions specialize a known traversal with a profiled closure, retaining evaluation order, termination and element semantics. Materialize each inlined frame in debugger scopes and recovery metadata. Compare disabled, static-only and profile-guided builds under stable, bimorphic and phase-changing distributions. Require redefinition and type-shift tests to miss or deopt correctly.

## First SSA implementation

[The bootstrap optimizer](../compiler/optimize.lisp) versions each tagged
home and a separate effect chain. Joins link incoming edges after graph
construction so backedges and forward branches use the same representation.
A failing checked addition contributes the pre-write home and effect to the
slow edge. A successful call captures the result home and advanced effect.

The first allocator assigns each value the baseline slot of its original
home. This coalesces join inputs without moves and retains every home at
recovery sites. It favors verifiability over register pressure. Live SSA
definitions feed the same low-level templates as baseline. Only proven
in-range integer additions of known constants fold. Test inputs and
negative recovery cases are in [tests/ssa.lisp](../tests/ssa.lisp).
Native tier transitions are separate from this construction test.

## Split register allocation

[The split allocator](../compiler/regalloc.lisp) computes live-in sets to a
fixed point. Each instruction has input and result locations, a pre-commit
recovery map, and separate normal and branch moves. A value can have
register, stack and rematerialized fragments. A hole consumes no register.
When pressure forces eviction the allocator spills the farthest next use in
the block. Copies can reuse dying inputs. Each join has a common incoming
layout. Serialize parallel assignments with a reserved cycle temporary.
The symbolic verifier checks use locations and edge moves before emission.
Arbitrary core fixtures retain all recovery homes by default. The restricted
source subset retains continuation inputs using liveness, without support
for extra debugger-visible locals yet.

The first [x86-64 selector](../compiler/x64.lisp) reserves RAX for results
and R11 for cycle moves. Ordinary calls force live values into tagged homes
before argument shuffle. Returning results enter the designated home before
any use. Poll requests and failed speculation use cold blocks that restore
the baseline homes, preserving the caller frame and return PC. EGC1 fixup
4 resolves an operation to the matching baseline definition, revision and
frame. Fixups 5 and 6 compare a current binding to a pinned identity from
an observed revision-one body. The first inliner accepts only complete
two-argument arithmetic bodies. A guard miss resumes the original operation
with its already evaluated operands. The bootstrap window retains both
bodies for its lifetime and uses a counter in the execution prefix to
observe exits. This subset does not handle inlined frames with pending
effects, asynchronous invalidation or OSR.

Run `cargo test --offline --test templates`. The allocator checks both
target masks. Native split execution is currently x86-64 only. Stress with
two allocatable registers, a suspended caller whose sole live list moves
during the call, and a guard miss after allocation. The helper must allocate
exactly once. The unspecialized template path remains available.

### Speculative loop facts

The [flow pass](../compiler/facts.lisp) propagates inclusive fixnum
intervals and minimum simple-vector lengths. In a loop, trace copies and
phi inputs to suggest argument guards. Only a successful test establishes
a fact. Entry checks run with canonical homes and failures resume before
the first operation, so a short vector can still support a legal traversal
of a prefix. Zero-trip loops preserve their original behavior.

Join facts by home, widen expanding intervals on backedges and forget
overwritten destinations. A successful less-than fallthrough constrains
the induction variable. A nonnegative LOGAND mask bounds the index. Drop
the bounds check only when the entire index interval fits the established
minimum length. The vector layout and length are immutable in this subset.
Always reload mutable elements and validate the named binding at each
guarded inline site.

The selector uses signed immediate operands when their tagged bits fit.
A proven nonoverflowing operation may write its destination directly.
For checked addition and subtraction with the destination in the first
operand register and a distinct second operand, the cold overflow path
undoes the operation modulo 2^64 before reconstructing baseline homes.
Aliased inputs and other checked cases retain scratch until success.

### Counted loop layout

The x86-64 selector rotates a single straight-line loop ending at its
own exit label. The initial shuffle runs once and a jump reaches the
bottom poll and comparison before any iteration. A call-free body of
at most 16 Core operations from the arithmetic, copy, constant and AREF
subset can be duplicated four times. Every cycle crosses a poll. Each
copy replays the register moves and retains its operand guards. A miss
restores the homes for the current iteration at the original operation.

When the tested induction home is incremented exactly once by one and
the limit is invariant, compare the unsigned remaining distance after a
signed exhaustion check. Enter the first copy for a full group and the
last copy for one remainder iteration. Other steps retain each individual
trip test. The [paired experiments](../bench/arithmetic/README.md)
separate loop layout, overflow recovery, placement and polling frequency.

### Remaining allocation work

Track FP and SIMD banks, aliasing subregisters, multi-result constraints,
frequency-weighted split costs, slot reuse and allocation latency in
eg2-5s1. Preserve fixed operand interference, writable root maps and
reconstructible states through every added register class. Test forced
shortages and randomized legal move cycles against the symbolic verifier.

### Bootstrap declaration subset

The seed front end accepts TYPE declarations for FIXNUM, closed integer
intervals within the target fixnum domain and fixed-size SIMPLE-VECTOR.
It records types by home. Only argument types seed speculative guards.
A declared vector size provides a minimum length after the runtime check.
Integer endpoints outside the immediate encoding range retain only the
fixnum guard. Local declarations and single-value THE do not justify guard
elimination on their own. General lexical type checking, safety policies
and multiple-value THE remain open in eg2-mhi.
