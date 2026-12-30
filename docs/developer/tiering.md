# Speculative SSA, deoptimization and on-stack replacement

All three capabilities are required for T2. Promotion changes future calls. OSR changes the current invocation at a loop boundary. Deoptimization resumes the same logical computation in T1. All three destinations are native. The [ordinary ABI](abi.md) remains independent of compilation policy.

## Shared contract from T1

Assign stable operation, block, lexical binding and loop IDs in shared core before optimization. A resume key is (definition identity, semantic revision, core operation, phase, incoming edge). Code version is separate. Never resume a redefined function using its new source. Pin the original core, baseline and literal pool until all dependents retire.

| Phase | Exact state on entry |
|---|---|
| Before operation | Operands evaluated in order, including pending outer operands. The operation has not executed. |
| After operation | Effects committed once. Result count and live values available. Continue at the successor. |
| Loop header | Incoming edge selected and parallel assignments completed. Next iteration's test and body have not run. |
| After poll | Collector updates committed and transfer status checked. On an allocation slow path the bump and object stores have yet to execute. |
| After call | Normal return consumed into homes, including any needed result packet. A transfer instead follows the existing exceptional edge. |

T1 emits a compact index from resume keys to canonical tagged homes and native labels. Include loop headers and every potential guard, call continuation and invalidation poll selected by core lowering. Use cold landing stubs to reload the template register cache. Normal execution does not construct packets for deoptimization. A later pass may introduce a guard only if it can prove equivalence to an indexed state. Otherwise keep generic code. Compress shared layouts and measure the baseline cost.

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

### Forced x86-64 and AArch64 paths

The x86-64 preview pairs a fixed or ranged T1 body with a separately
installed assigned T2 body. The AArch64 harness installs both bodies
together using [target-specific records](targets.md). Both support
optional and rest arguments. Each natural loop gets an alternate edge from tagged
T1 homes to the header parameter assignments. The compiler checks
backedge variable identities and the header recovery recipe. Seed every
importable header as reachable with unknown parameter ranges. These
synthetic inputs participate in both widening and narrowing, including
when the ordinary entry cannot reach the header. A checked comparison
and a new literal in the loop can prove a safe increment. A literal
imported from a bypassed preheader cannot justify folding an addition.
Keep checked arithmetic wherever the combined proof is insufficient.

On x86-64, EGC1 resume kinds 3 and 4 identify a T1 header checkpoint and a T2
import stub by Core operation. Installation pairs the original body,
home count and saved packet depth. The loader checks the frame adjustment,
spill initialization, disjoint import destinations and final jump to the
same operation's before-state. The compiler owns the SSA value mapping.

A ranged entry reserves an untraced count word at the bottom of the
frame. Both the import stub and the reverse transfer load that word
from the current stack pointer before resizing relative to the frame
pointer and store it at the new stack pointer before any spills or polls.
Use RSP and RBP on x86-64, SP and X29 on AArch64. Require the same sequence even for
equally padded frame sizes. The object verifier checks both moves and
the size against the destination's tagged extent plus the raw word.
The stack walker uses the count to skip incoming stack arguments or
the one packed vector slot.

The forced route collects before reading imports. The CLI selects the
outer invocation. The runtime can also select a callee by its managed
caller count. The validated stack walk provides this count at the T1
entry checkpoint (operation zero) and again at the loop. Entry captures
the frame pointer and computes inherited packet depth before executing
the function body. A rest prologue has already saved one local packet.
Subtract it from the observed depth so a switch can occur either inside
rest-list construction or after that packet has been consumed.
Admission requires the same frame at the selected depth and compares
only the local packet suffix with the SSA recipe. Visits restart on each
selected activation, including reuse of the same native stack address.

A T1 caller may own catches, saved results and cleanup records. An
active transfer or one suspended in a cleanup defers entry. A later
call can still enter T2 after the transfer finishes. The diagnostic
retains the last refusal across retries. The same optimized frame can own
the catch and cleanup surrounding an OSR loop.

Admission also checks revocation and the stack extent already touched
by the callback. After the callback returns, the stub extends the frame below the same FP, initializes the
spill suffix and copies the relocated values without polling. The
existing guard exit shrinks the frame on recovery. No suspended Rust
callback or extra native caller accumulates across retries. Background
compilation and adaptive retry policy remain separate from this test.

## Invalidation and feedback

On guard failure, jump to exact baseline recovery or a verified generic slow edge for a local miss. Require real deoptimization paths even when local repairs are available. A fixnum overflow resumes before generic addition with original operands, never with the wrapped result. A type failure following a side-effecting call resumes after the call.

Publish only after rechecking definition and dependency versions under the installation lock. For assumptions elided across operations, request a cooperative rendezvous before exposing an incompatible mutation. Revoke ordinary and loop entries, mark affected active frames and suspended callers, then publish the change. Resume active frames through deoptimization and suspended callers through mapped return barriers before stale assumptions can be used. Never wait for a rendezvous holding the installation lock. Preserve exceptional returns. For assumptions that cannot be protected by this protocol, guard each use. Redefinition changes subsequent global lookups while existing invocations and captured functions retain their own definitions.

Log definition, code version, loop, site, reason, source and destination keys, bytes reconstructed and elapsed time. Count misses by site and assumption. As an initial policy double the heat threshold on repeated exits, disable that speculation after three consecutive failures in a revision and keep generic optimization available. Reset on new revision. Cap logs and compilation queues. Expose forced entry, forced OSR, forced deopt and disabled modes for deterministic tests.

### Publication in the single-mutator window

The [publication API](../../runtime/src/code/publication.rs) separates
installing immutable text and maps from selecting an entry. A
`Compilation` ticket captures the window identity, the canonical T1
body index and entry generation, and each observed slot's body index
and binding epoch. Indices are stable while the window retains all
versions. A worker can hold the ticket without accessing the heap,
callable addresses or executable pages. Capturing the ticket belongs
at observation time. The forced CLI links the whole unit first and
uses the same API synchronously.

The x86-64 installer checks freshness before allocating space.
Direct and queued x86-64 installation share one frame check. A candidate
with no transfers to T1 may reserve its own spill slots. Check every
transfer independently. Legacy jumps retain SP and require identical
frame size and tagged extent. Shrinking exits and inline reconstruction
must restore the exact T1 extent. OSR imports must match the original
operation, home count and packet depth.

Both targets check again at promotion, under exclusive window access.
The candidate must name the exact baseline and cover its inline
identity guards and revocable linkage dependencies with the ticket.
A change followed by restoration still advances the slot epoch.
Competing promotions advance the callable generation even when the
binding stays fixed. A stale job cannot publish. Unrelated changes
and promoting a guarded callee preserve its callable identity.

Promotion release-stores the registered entry into the original
callable. Redefinition revokes each affected body before publishing
the new binding. The fallback always names the original T1 text.
Only a callable still pointing to the revoked body is redirected.
A retired dependency cannot evict a newer independent version.

The owner can also demote an individual candidate at a managed boundary.
It compares the original callable's entry with the installed address of
that exact candidate before restoring T1. Success advances the generation
and invalidates pending tickets. A stale request leaves the current entry
unchanged. Demotion preserves the old text and maps for stack walks.
Per-use guards continue to check the current slot at each lookup.

This is an owner-mediated protocol. The window stays on its owner
thread. The worker interleaving test passes a ticket across a channel
while the owner rebinds a dependency. The compiler queue and a
rendezvous across multiple mutators remain separate milestones.

## Profile-guided optimization and inlining

Use shared aligned 32-bit approximate heat per definition revision and loop, independent of workers and fibers. Keep it in a nearby nonmoving writable data page. Increment by relaxed atomic load and relaxed atomic store. Concurrent bumps can be lost. No ordinary Rust data races, locked increments or per-fiber allocation. For x86-64 budget MOV from RIP-relative slot, ADD, MOV back, CMP and JAE to cold handling. For Arm budget ADRP, LDR, ADD, STR, CMP and B.HS. Check the threshold in the slow path, claim the queued state with a separate CAS, reset the interval and back off if full. Saturate before wrap. A stale bump affects sampling only. Neither correctness nor version publication depends on heat. Test shared hot sites spread across many fibers and measure cache-line contention against no instrumentation.

Assign stable site IDs before lowering. Collect detailed profiles only on sampled slow paths for edges, loop trips, type pairs, call targets, closure code identity and effective method versions. Sample hot sites into four-entry histograms plus other. Merge sampled batches at epoch boundaries, decay counts by halving and freeze a revision-keyed snapshot for each compiler job. Use weak identity tokens. No profile data keeps arbitrary closures alive. Record profile age, decisions and decline reasons. Replay snapshots in deterministic tests.

Use edge frequencies for block layout, cold splitting and register priorities. Initially consider dynamic inlining after 256 samples and 95% dominance. Try a two-way guarded chain if two targets cover 98% and the combined site passes the budget. Always keep a generic miss. Start with depth four, 64 core operations per candidate, no recursive expansion and 25% caller growth with a minimum allowance of 16 operations. Charge guards, slow paths and recovery metadata. Tune against code size, instruction misses and total elapsed time.

Inline direct lexical bodies and guarded named calls. For closures guard code identity and pass the actual live environment. For generic calls guard applicable class layout and effective method version including method combination. Preserve CALL-NEXT-METHOD context or decline. For sequence functions specialize a known traversal with a profiled closure, retaining evaluation order, termination and element semantics. Materialize each inlined frame in debugger scopes and recovery metadata. Compare disabled, static-only and profile-guided builds under stable, bimorphic and phase-changing distributions. Require redefinition and type-shift tests to miss or deopt correctly.

### Saved ASDF application profiles

On Linux x86-64 or AArch64, build an instrumented REPL and run the probes with

```sh
compiler/bootstrap/build-cold.sh --bundle --profile --preload tests/asdf/loop-worker.lisp
python3 tests/asdf/profile.py
python3 tests/asdf/auto.py
python3 tests/asdf/tags.py
python3 tests/asdf/linked-core.py
python3 tests/asdf/ssa.py
python3 tests/asdf/range-limits.py
python3 tests/asdf/ssa.py --ranges
python3 tests/asdf/ssa.py --select
python3 tests/asdf/ssa.py --assign
```

`target/release/egcl` counts entries and loop backedges in
the linked T1 unit, including ASDF, UIOP and the resident compiler.
Transient helpers and subsequently loaded bodies are outside this unit.
The profile bundle also samples operand tags at T1 addition, subtraction
and rational product sites. To inspect one definition at exit, use

```sh
EGCL_PROFILE_TAGS='UIOP/LAUNCH-PROGRAM::%SIGNAL-TO-EXIT-CODE' target/release/egcl
```

The extra `T1-tags` row contains the quoted name and a versioned
`:egcl-profile` batch. Each site records the definition, revision, Core
operation, kind 15, executions, unclassified samples and (token count)
pairs. Subtract one from a token to get the two four-bit tags, left
operand first. An integer pair encodes as 1 when both are fixnums.
Reading this snapshot leaves call and backedge counters intact.

Each process links fresh counters. On return the runtime prints nonzero
sites to stderr in tab-separated columns (T1, definition, revision, Core
operation, kind, count, quoted name). Compare counts within one build.
Run `compiler/bootstrap/build-cold.sh` again to replace the instrumented
`egcl` with the ordinary build.

The probe starts a fresh process per row, loads the system definition
once, calls LOAD-SYSTEM and checks the two-file system returns 42. Only
the first row compiles the files. One local run measured these entries.

| LOAD-SYSTEM calls | ASDF/COMPONENT::FIND-COMPONENT | ASDF/SESSION::SESSION-CACHE | EGCL.XC::SESSION-WORLD |
| --- | ---: | ---: | ---: |
| One cold | 435 | 312 | 6,266 |
| One warm | 464 | 306 | 3,516 |
| Five warm | 1,708 | 1,082 | 4,036 |

At 1,024 entries or 16,384 visits to a single backedge, neither single
load crossed a threshold in ASDF or UIOP. Five warm loads crossed it in
both ASDF functions above. FIND-COMPONENT counts the generic entry across
methods. The probe replays those candidates on cold and warm loads in
fresh processes. It checks the answer, compilation log, published slots
and absence of further entries to the original T1 bodies.

To force those two functions into T2 before the REPL starts, run

```sh
EGCL_FORCE_T2='ASDF/COMPONENT::FIND-COMPONENT,ASDF/SESSION::SESSION-CACHE' \
  target/release/egcl
```

This diagnostic takes comma-separated exact linked names. Each name must
resolve uniquely. After restore, the window owner captures the binding
and generation, calls the resident Lisp compiler and copies its returned
object before reentering managed code. The loader verifies the bytes,
checks the job against the original binding and publishes the new entry
through the original callable. A T2 line on stderr records definition,
revision, mode and name. Compiler counts are cleared before application
entry. Unknown names or absent Core stop startup. The ordinary REPL
omits Core. Both builds default to T1.

The profile build keeps linked Core in the traced literal graph, after
call forwarding and home packing. It shares the nine FASL Core fields
and stores each operation as a length followed by its original ID, opcode
and operands. References to labels share their original symbol identity.
Literal and linkage indices refer to this same unit. The resident
`EGCL.XC::LINKED-CORE` decoder takes a one-based definition ID and revision,
checks operand contracts and returns fresh operation lists. Only revision
one of the original linked unit is available. Check the current binding
and revision before using a body for promotion.

The offline round-trip test restores the application, re-emits every
T1 object and compares its complete bytes against the executable. Before
adding SSA, keeping Core increased the profile executable from 28,385,968
to 49,813,360 bytes on Linux x86-64. The ordinary build omits this archive.

The resident compiler includes the same CFG and pruned SSA passes used
by the hosted compiler. The SSA probe restores the application offline,
builds a graph for each linked definition and checks the entry count of
each analysis and verification pass against the unit header. In the first
Linux x86-64 build this covered 5,043 graphs and 209,146 blocks, including
529 definitions with more than 62 homes. The range probe also normalizes
loop entries, discovers natural loops and propagates fixnum intervals.
The selection probe runs both selectors on every graph, emits x86-64
objects with stack allocation and checks each with the runtime verifier.
The assignment probe runs liveness, live-range splitting and register
allocation on each graph and installs each emitted object for verification.
It counts fragments assigned to registers and includes wide frames.
Forced and automatic resident T2 use this x86-64 register allocator.
The resident allocator uses ordinary vectors for occupancy until packed
bit vectors are available. It compares weights per live position by
cross multiplication, preserving exact priority and stable tie order.

### Default REPL promotion

In the default Linux x86-64 REPL, try these forms as separate inputs.

```lisp
(defun foo (x) (* x 5))
(dotimes (i 400000) (foo i))
(egcl-ext:function-tier 'foo)
(disassemble 'foo)
```

A result of 1 means T1 is still installed. Repeat the DOTIMES and
FUNCTION-TIER forms at separate prompts. The worker may still be
compiling, or the scheduler may have skipped an idle candidate.
Before submission the scheduler ignores functions whose counters have
not changed in 250 ms. A tier query alone adds no calls to FOO.
A result of 2 means DISASSEMBLE can show the installed T2 version.
For a function that remains at 1, use
`(egcl-ext:explain-optimization 'foo)`. The `--next` option controls
separate calls in script mode.

On Linux AArch64, the ordinary bundle promotes hot named functions
at input boundaries and during long inputs such as `--load`. Every
16,384 calls a profiled T1 entry with fixed or optional arguments
can exchange a job with the worker. The worker compiles the original
Core with the AArch64 register allocator. Sampled generic dispatchers
also exchange jobs once they have saved the incoming count and rest
arguments. Use `EGCL_AUTO_T2=0` for a T1 control.
`tests/asdf/batch-promotion.py` checks the tier during loading and
calls the function again after a full collection.

For fixed-arity primary methods, the dispatcher samples the selected
callable after the tag check. The worker considers a direct receiver
line covering at least 95% of 256 or more calls and requires at least
16 matching samples covering 95% of the invocation site. It can inline
a short return of up to three values, or a fixnum addition or subtraction
by a constant. A guard checks the selected callable's arena identity.
A different method, a non-fixnum or arithmetic overflow takes the
original call with its arguments intact. Run
`python3 tests/asdf/default-promotion.py --primary` on the ordinary bundle
to check invocation counts, collection, multiple values and redefinition.

A fixed-arity AArch64 function with no local saved packets can also
switch tiers during a long loop. Every 16,384 backedges the T1 loop
checks for a compiled body. The checkpoint returns 24 bytes past the
header, immediately after `BLR X16`. The T2 entry imports the live
values from T1 frame slots and jumps into the loop. The same entry
stub serves forced OSR and the background worker.
`tests/asdf/helper-osr.py` checks that caller-owned multiple values
survive a full GC after the switch. `tests/asdf/script-osr.py` checks
a loop called by MAIN and the two ways of forcing T1.

On Linux x86-64, plain `make` starts the saved image in T1. Named
functions defined in the REPL or loaded from FASLs have
entry and backedge counters. With `EGCL_AUTO_T2` unset, the owner
feeds those counters to the [adaptive scheduler](#experimental-adaptive-scheduling)
between inputs. Its unscaled thresholds are 1,024 calls, 16,384 total
backedges, or at least 128 calls with 16,384 combined events. The
ordinary bundle also retains Core and entry and backedge counters
for selected library helpers. The builder selects small structure
accessors, dispatch and table operations, stream functions with a
character store and package functions that read a symbol value cell.
Small fixed-arity sequence helpers with a CDR, an identity branch
and a jump are also eligible, up to 64 Core operations. This includes
the default RASSOC scan for characters, fixnums and other nonnumeric
objects. A non-NIL key or a supplied test retains the general path.
Each selected body has at most 192 Core operations.
A saved CLOS helper needs at least 65,536 events at one site. Other
saved helpers need 1,048,576 to avoid starting the worker for routine
package lookup, FASL loading or short bursts of output.
For selected helpers and x86-64 REPL and FASL definitions with more
than 16 frame slots, the compiler reuses slots for temporaries with
disjoint lifetimes before emitting T1 and saving Core. This includes
nested bodies once capture lifting has fixed their arguments. A smaller
frame can put every live root within reach of a 64-bit return mask,
avoiding a full frame clear at entry. T2 uses the same slot numbers
for recovery. Arguments, the environment and
typed locals keep separate slots. A temporary read before its first
write in any label region also keeps its own slot.
Unselected saved definitions retain their original slot numbers and share
packed executable pages between instrumented bodies. Only the full
profile build adds saved arithmetic observations
and live OSR checkpoints.
Use `EGCL_AUTO_T2=0` for a T1 control.

The first eligible job starts a single worker. During a long input,
sampled entries can submit work and collect replies for saved library
helpers and named REPL and FASL functions. Only subsequent calls use
the new entry. The current call finishes in T1. For saved functions
the worker looks up Core by definition number and revision.

For application functions without a rest argument, the installer copies
a snapshot of up to 4,096 Core words and 64 KiB of encoded metadata.
This allows larger functions to tier up during a single long input.
The limit for a lifted local leaf remains 32 words.
It keeps the relocation indices of the original T1 slots. Once the
entry count reaches 65,536, the owner can send the snapshot and operand
counts to the worker at a non-collecting checkpoint. The counter address
identifies the callable even when separate FASLs reuse object numbers.
Replies must match the arena body, revision and generation. The owner
verifies the code and reuses the traced T1 slots, including named
bindings. For a profiled named call it can also send a wrapper and
its callee, each with up to 4 KiB of encoded Core, even after either
reaches T2. Each call needs at least 256 samples and 95% agreement.
The worker respects NOTINLINE at both sites and applies the ordinary
inline size and frame budgets to the whole path. The owner checks
both generations and bindings before publication. The high bit on a
nested guard selects the wrapper's import table, so identical local
slot numbers in separate files still refer to independent bindings.
Each guard reads its binding on every execution.

On Linux x86-64 the live worker also gets the original image definition
numbers for the caller's resolved imports. The owner keeps the addresses
and checks the binding again when the compiled body arrives. This allows
the same guarded library operations during a long invocation as between
REPL inputs. An unknown import has definition number zero.

A partial inline can avoid copying the cold part of a large callee.
For example, the stream optimization requires the exact Core prefix
that probes a character buffer and immediately returns on success.
It skips NOTINLINE sites and expands at most three such sites per body.
It depends on that checked shape and binding identity, so it needs no
call histogram. The probe checks the stream, buffer, cursor and bounds
before any mutation. On a miss, the original call gets its evaluated
arguments and retains its return map. On a hit, saved and forwarded
calls also receive the single-value count. Neither path replays I/O.

A short caller with a single named call can collect a target profile
even if it uses its own literal pool for an argument or type check.
The inlined callee still has to pass the separate import and frame
checks. A caller's literal slots cannot stand in for a callee's.

At a profiled FUNCALL the worker can also inline a lifted closure
that reads a captured cell or adds or subtracts a single argument.
The owner retains a compact copy of the leaf's Core under its pinned
body ID. The worker receives no environment pointers. The generated
code checks the closure shape and definition and follows the current
environment and cell on each hit. A guard miss invokes the original
callable with its arguments intact.

The application reserves recovery space before entering managed code.
Straight-line arithmetic leaves without calls or polls initialize dead
T1 homes on recovery, after restoring the live operands. Other paths
retain the ordinary frame initialization. New imports, deeper paths
and method selection still use the input boundary path.

If a boundary job finishes while an input is running, the owner can
keep its reply with the original compilation ticket until a boundary
and use the free worker for a live entry. Only one compilation runs
at a time. A failed compilation leaves T1 active.
An environment write joins the worker before changing libc state.
An unpublished job can be retried at a subsequent boundary. The
worker has its own heap and floating-point trap settings. The
application keeps its trap settings across inputs.

Run `python3 tests/asdf/default-promotion.py` on a normal bundle.
The separate profile build below additionally instruments saved
definitions and provides explicit modes for tracing and live OSR.

### Automatic promotion in the saved REPL

Build the profile bundle above and start it with
`EGCL_AUTO_T2=1 target/release/egcl`. This mode and `EGCL_FORCE_T2`
are mutually exclusive. Ordinary saved applications retain their
zero-argument entry and never use this protocol.

The REPL yields to the window owner after a complete input line.
An incomplete form stays in the reader. At this boundary the owner
snapshots hot sites without clearing counters. The thresholds are
1,024 T1 entries or 16,384 backedges at one site. The owner tries at
most one new definition per boundary, choosing the highest count.
In background mode, a definition with observed arithmetic waits until
one arithmetic site has 256 samples or the triggering counter reaches
16,384. This limits the wait for rarely taken arithmetic paths. These
observations guide selection but do not prove operand types.
Only package-qualified names from the saved unit are eligible.
Names beginning with `EGCL-` or `EGCL.` normally stay in T1. The background
worker may select a saved `EGCL-CLOS::` function at an owner boundary once
one entry or backedge reaches 65,536 hits. This keeps brief library loads
from competing for the worker. Synchronous and live checkpoint selection
retain the exclusion. A failed attempt leaves T1 active and is not retried
in this session.

The same compiler, verifier and publication checks serve forced and
automatic mode. A T2 trace row records definition, revision, trigger
(`auto-entry` or `auto-backedge`), count and quoted name. A promotion
changes the entry of the existing callable. The T1 invocation counter
therefore stops increasing even for calls through a saved reference.
The reader resumes without rerunning startup hooks or resetting the
current package and REPL history.

[The automatic probe](../../tests/asdf/auto.py) checks the threshold on
ASDF-VERSION, a hot UIOP loop, redefinition and a repeated ASDF load.
The value `1` compiles synchronously for deterministic measurements.

Use `EGCL_AUTO_T2=background target/release/egcl` with the same profile
bundle to compile on the native `egcl-t2` thread. The worker restores
a second copy of the embedded image with a private heap and code window.
It skips application startup and never reads REPL input. This costs
additional memory and image restore work. Process environment writes
are disabled while using this mode because libc can read the environment
on another thread.

The owner retains the publication ticket and sends the definition,
revision and sampled arithmetic counts. While one job is outstanding, each complete input checks
for a result without blocking. The owner verifies the returned object
bytes and checks the captured generation and bindings before publishing.
A redefinition while the job was pending leaves the old reference on T1
and the new binding intact. Successful rows use `background-entry` or
`background-backedge`. On exit the owner disconnects and joins the worker,
discarding unpublished results. The automatic probe exercises both
outcomes followed by a second job on the same thread.

The fixed modes do not interrupt a running loop. Both worker modes consider
named functions defined at the REPL or loaded from a FASL. Their entry
and backedge counters are keyed by helper arena body number. Helper
object definition numbers can repeat, so the owner keeps a separate
set of attempted helper IDs. One hot helper can be submitted per input
boundary, sharing the same single outstanding job with saved functions.

Interactive DEFUN and FASL installation both register Core under the
exact T1 callable. The resident compiler can retrieve a fresh copy of
the operations with `loaded-core` and emit assigned T2 against the
original pools of call targets, symbols, strings and literals. A second
DEFUN with the same name gets a separate record. The REPL test compiles
the first definition after replacement and checks both the result and
the identity of an uninterned symbol. This explicit compilation creates
a separate callable.

Automatic promotion instead preserves the callable and changes its
entry point. The owner checks the current function binding and sends
the worker a metadata graph containing only the packed Core fields.
The worker reconstructs the graph in its own world and runs assigned
T2 without speculative type hints. Unsupported metadata, unavailable
packages or unsupported lowering leave the baseline in place. On return
the owner verifies the object, checks the ticket generation and binding
again, and relinks against the original pools after any GC. No heap
address crosses the channel. The helper linker accepts only ordinary
pool and local relocations plus counters. This path has no speculative
exits. Diagnostic rows identify helper-entry or helper-backedge.
The automatic test covers both REPL and FASL publication and stale
results when DEFUN intervenes before the next input boundary.

Temporary evaluation helpers have no such record. The registry strongly
retains published definitions for the image lifetime, including older
versions that application code might still hold.

### Worker startup on Linux x86-64 (eg2-xa8m)

Both background policies default to `EGCL_WORKER_START=lazy`.
The owner opens the executable and creates the compiler thread before
entering managed code. That thread waits on a separate one-shot channel
before loading its private code window and heap. A boundary submission,
eligible live entry or OSR checkpoint wakes it once. An entry waits for
a later checkpoint to submit work after restore. OSR and boundary jobs
can queue immediately. Closing the channel at EOF without sending lets
the thread exit without loading the image. The existing job channel,
identity checks and join protocol still apply.

Session setup alone accounted for over 500,000 %EQL calls on a profiled
image with empty input. The stepped REPL yields after initialization,
before reading the first form, using the same resume value as an input
boundary. It cannot yield with an active thread team. Lazy mode skips
live promotion during that setup invocation. No ordinary boundary job
is submitted at this first yield. On that first return, reset entry and
backedge heat in the saved image and helper arena. This restarts the
generated checkpoint cadence as well as the boundary thresholds. The
word at byte 4 in each unsampled counter stores prior heat. Sampled sites
still use that word for their next sample. Tag feedback is retained.
FUNCTION-INVOKE-COUNT and final T1 diagnostics include initialization
and saturate at the same 32-bit limit. Use `EGCL_WORKER_START=eager` for a prestarted
worker, including live admission during setup. Unprofiled release builds
do not use this worker.

Run the following on a profiled bundle with the loop-worker preload
and the pinned Babel ports. Each trial starts a fresh process.

```sh
taskset -c 6,7 python3 bench/fasl/worker_start.py target/release/egcl --babel
```

With `EGCL_TRACE_ENTRY_COST=1`, restore-us measures time from the
wake request (or eager spawn) through readiness. On Linux with readable
thread schedstat, restore-cpu-us measures running time on the worker
alone. It excludes descheduling. The benchmark also records total child
CPU through shutdown, non-owner CPU during LOAD including compilation,
and the iteration count reached in T1 before a cold OSR transfer.

[Two batches of six trials](../../bench/fasl/worker-start.csv) rotated
the mode order on CPUs 6 and 7. These are pooled medians in ms. Answer
includes startup for tiny and loop cases. For Babel it measures only
LOAD on the same 51 cached files within each batch. Total includes
shutdown. CPU includes both threads. The second batch also sampled
non-owner CPU within LOAD, including compilation. Timing varied widely
between processes, with worker restores sometimes taking about half
the median CPU time. Small timing differences are inconclusive.

| Workload | Mode | Answer | Total | CPU | Restore wall | Restore CPU |
|---|---|---:|---:|---:|---:|---:|
| (+ 3 4) | T1 | 534 | 623 | 613 | — | — |
| | Eager | 530 | 1103 | 1148 | 474 | 468 |
| | Lazy | 528 | 621 | 610 | — | — |
| 100M trips | T1 | 1503 | 1577 | 1562 | — | — |
| | Eager | 1260 | 1437 | 1884 | 476 | 470 |
| | Lazy | 1290 | 1470 | 1927 | 488 | 471 |
| Cached Babel | T1 | 888 | 1531 | 1515 | — | — |
| | Eager | 903 | 1648 | 2226 | 487 | 478 |
| | Lazy | 927 | 1676 | 2287 | 495 | 488 |

For tiny inputs the saving comes at shutdown. All adaptive loop trials
entered T2, but the cold median transfer moved from 44.9M to 49.4M
backedges. Prewarm when first-loop latency matters. Both policies
restored the worker on Babel. Its CPU time was close to restore wall
time, so scheduling delay alone cannot explain the cost. No Babel
speedup is established.

### Experimental adaptive scheduling

Use `EGCL_AUTO_T2=adaptive` with the same profiled bundle. This runs
the background worker and keeps the original `background` policy
available as a control. Both sample at complete input boundaries.
Adaptive mode also checks hot entries and live loops during evaluation.

The owner groups counters by arena, definition and revision, summing
all backedges with saturation. At normal pressure it accepts any of
these conditions.

* At least 1,024 calls.
* At least 16,384 backedges.
* At least 128 calls and at least 16,384 calls and backedges together.

The combined case reports `helper-combined` or `background-combined`.
The normal arithmetic sample requirement still applies to saved bodies.
Rank both arenas together by the most recent change in weighted counts
per elapsed second. Weight one entry like 16 backedges so that the two
original thresholds contribute equally. Use at least 1 ms per sample.
Reduce a previous rate by dividing by one plus the age in 50 ms units.
Ignore bodies with no new activity for 250 ms until their counts change.
This discards idle candidates before submission. It does not cancel
an in-flight compilation. A single large burst can still win immediately.

While the compiler is occupied, count other eligible bodies and scale
all thresholds at the next boundary by one plus that count, capped at
four. Halve the scale at each available boundary down to one. This is
an experiment with one outstanding job. These constants are tuning
parameters, not performance claims. Time at the REPL includes input
waits, and the rate estimates neither machine cycles nor compile cost.

Run `python3 tests/asdf/adaptive.py` to compare the two policies on a
function with 800 calls and 16,000 backedges. Run
`python3 bench/fasl/promotion.py target/release/egcl` with the pinned
Babel ports to time profiled T1 and both worker policies. Each uses its
own cache, checks the same 51 files and executes a UTF-8 round trip.
Total elapsed time includes startup and joining the worker. Publication
counts alone cannot establish that the optimized code ran during LOAD.

### Live entry promotion on x86-64

Every 16,384 calls, a profiled T1 prologue with fixed or bounded
optional arity can notify the owner after spilling arguments. Optional
entries also save the actual count before the checkpoint. New calls
enter T2 through the full arity check and evaluate defaults exactly
once. Rest entries and ranged OSR remain excluded from this path.
An odd second argument to the
checkpoint callback identifies a pinned entry counter plus one. The
third argument holds the definition number. This path never walks the
stack, collects or calls Lisp. Ordinary checkpoints pass an aligned
frame pointer. A helper with the same definition number cannot qualify
because the counter address must also match the saved body.

The first notification in each invocation records activity. On a later
one the adaptive owner can submit retained Core to the background
compiler, including EGCL library functions. Wait for the worker to finish
restoring before admitting these jobs. This keeps startup lookups from
occupying the only queue slot when a short first input qualifies for
boundary promotion. The worker uses its own
heap and compiles without arithmetic observations. Subsequent visits
of that definition can install a verified result if the epoch, callable,
T1 entry and signature still match. Resolve linked identity guards
against the original revision-one callable. The live linker accepts
mapped before-operation recovery into the baseline with matching
frame extent. An active T1 frame finishes in T1. Only future calls use
the new entry. This separate trigger does not use the boundary ranking.

Without an explicit entry profile, internal EGCL- checkpoints rank
other internal entries observed during worker restore or compilation.
Keep the most recent request per definition for less than 50 ms and
clear the queue at the input boundary. Estimate work as cumulative
T1 calls times the smaller of T1 text length and 8192 bytes. This
discounts tiny accessors and caps the weight of large cold branches.
The estimate uses existing counters and body metadata. It adds no
instructions to generated code. Remove a candidate on submission.
Only a matching checkpoint can install its result. Application entry
and OSR requests keep their direct path, and explicit entry profiles
retain their own workload forecasts.

Keep new maps visible to GC and diagnostics while the main body table
is borrowed. Append them in placement order on return. Allow up to
24 live entry installations per invocation. The first 16 slots are
shared. Reserve the final eight for non-internal names. A successful
OSR ends admission for that invocation.
Only one compilation runs at a time. Any eligible sampled site can
collect a completed reply and submit its own job. If the reply belongs
to a different site, keep it on the owner until that site returns.
Match the definition, revision, binding epoch and operation exactly
before handing the bytes to the verifier. An entry request has no
operation and cannot consume a loop reply. Keep up to eight unlinked
replies, evict the oldest first and clear them at the input boundary.
Eviction leaves the caller in T1 and allows a later retry.

Run `python3 tests/asdf/live-entry.py` against the profiled ASDF bundle
for two switches inside one form and unbinding during compilation.
The Babel benchmark records Linux per-thread running time around LOAD,
including any overlapping worker startup. Its live count includes
publications through completion of LOAD, before the UTF-8 check.

#### Babel measurement on Linux x86-64

Build with `compiler/bootstrap/build-cold.sh --bundle --profile --preload
tests/asdf/loop-worker.lisp`. Run the promotion benchmark above with
`--samples 6`. On this machine CPUs 6 and 7 are Atom cores. With both
threads confined to that pair, the following are medians in milliseconds
over six fresh processes per policy, rotating the order. The single cold
run includes compilation. Total includes startup, the UTF-8 check and exit.

| Mode | Cold load | Cached load | Owner CPU during cached load | Other CPU | Cached total | Live entries by load |
|---|---:|---:|---:|---:|---:|---:|
| Profiled T1 | 13688 | 506 | 503 | 0 | 848 | 0 |
| Background | 13786 | 521 | 515 | 197 | 951 | 0 |
| Adaptive | 13903 | 521 | 516 | 268 | 969 | 5 |

There were no reported declines, backoffs or OSR transitions. Adaptive
installed eight entries during cold load. No speedup is demonstrated.
These timings preceded the live perf address correction, with perf off.

For a separate attribution run, point `TREE/native` at the checkout and
run `taskset -c 6,7 python3 bench/fasl/request_samples.py TREE --adaptive
--event cpu_atom/cycles/u --samples 5`. The perf control pipe brackets
LOAD. Across five cached processes, 119 of 19,624 owner samples landed
in newly published T2 ranges. Of these, 99 hit %EQL, 14 %TABLE-CAPACITY
and six %TABLE-BUCKETS. Another 4,737 samples belonged to the worker.
This measures exclusive sampled execution after publication. It excludes
callees and cannot estimate time saved. Frequent tiny accessors account
for very little CPU even when they cross the threshold many times.

### Ranking live entries by remaining work (eg2-u2y2)

A single worker can spend the entire useful part of a short request
compiling a function that has already cooled. These policies informed
the experiment.

* [HotSpot](https://github.com/openjdk/jdk/blob/master/src/hotspot/share/compiler/compilationPolicy.cpp)
  weights queued methods by recent event rate, invocations and loop trips,
  checks for stale work, and relates queue length to compiler capacity.
  EGCL can retain several observations while its sole worker is busy.
* [V8](https://github.com/v8/v8/blob/main/src/execution/tiering-manager.cc)
  scales interrupt budgets by bytecode length and adjusts tiering after
  inline cache changes. EGCL uses a native T1 and can sample its own
  instruction addresses directly. The live entry path has no equivalent
  stability evidence for arbitrary calls.
* [JavaScriptCore](https://github.com/WebKit/WebKit/blob/main/Source/JavaScriptCore/bytecode/CodeBlock.cpp)
  scales its optimization threshold with code cost. [CoreCLR](https://github.com/dotnet/runtime/blob/main/src/coreclr/vm/tieredcompilation.cpp)
  can delay call counting during startup. Here the owner can observe
  candidates during worker restore, but keeps admission closed until
  the worker is ready.

The experiment targets repeated runs of the same workload and profiled
image. Generate a profile with Linux perf. Use an event appropriate for
the pinned CPUs. On this host the Atom pair is 6 and 7.

```sh
compiler/bootstrap/build-cold.sh --bundle --profile --preload tests/asdf/loop-worker.lisp
taskset -c 6,7 python3 bench/fasl/train_entries.py target/release/egcl \
  --event cpu_atom/cycles/u --samples 4 >build/entries.tsv
taskset -c 6,7 python3 bench/fasl/promotion.py target/release/egcl \
  --entry-profile build/entries.tsv --samples 12
EGCL_AUTO_T2=adaptive EGCL_ENTRY_PROFILE=build/entries.tsv target/release/egcl
```

Only adaptive live entries consult this file. Omit it for ordinary
first-eligible admission. Fixed background scheduling, boundary
promotions and OSR keep their existing rules. This is a closed set of
candidates for a particular workload. A missing name, mismatched
definition or revision, or exhausted call forecast gives no live entry
job. Retrain after changing the image or workload.

The EGCL-ENTRY-2 header precedes tab-separated definition, revision,
mean T1 entries, summed exclusive samples, summed inclusive samples and
qualified name. Regenerate old EGCL-ENTRY-1 files with train_entries.py.
Those forecasts included setup calls and are incompatible with the new
counter origin. The trainer uses EGCL_PROFILE_WORKLOAD=2 in a T1-only
profiled REPL. This one-based index selects a complete input boundary.
The second input loads Babel. The readiness check and final UTF-8 test
contribute no calls to the T1-work rows. Perf is enabled around LOAD
only. During normal adaptive use, counts accumulate from the end of
setup, so other user inputs before LOAD can still affect the forecast.
Exclusive samples charge the interrupted PC. Inclusive samples also
count each named caller at most once per stack, limited by frame-pointer
coverage. Ambiguous names are skipped. Only exclusive samples drive
ranking, as callees may stay in T1.

After the second 16,384-call notification, keep the latest observation
per candidate for up to 50 ms within this invocation. Forecast calls
spent in the queue and compiler from the last checkpoint interval and
the latest empty-feedback entry compilation's elapsed time. Round up to
the next checkpoint, the earliest opportunity to install. With only one
observation assume one more interval. Rank by the fraction of calls left
after publication times exclusive samples. This estimates available work,
not the speedup of T2 or the cost of this particular compilation.

An unrelated entry can submit the winner when a job finishes. A loop
checkpoint still submits its own OSR job first. Only a later matching
checkpoint can publish a completed entry, subject to the normal live
identity, epoch, binding and verifier checks. No profile data supplies
code, addresses or binding authority. Set EGCL_TRACE_ENTRY_COST=1 to
log worker restore and entry compilation wall times in microseconds.

#### Cached Babel experiment on Linux x86-64

Four profiled T1 training processes on CPUs 6 and 7 used a period of
500,003 cycles and frame-pointer call chains. The same saved definitions
were used in the instrumented build. Across training runs, %FIND-ENTRY
had 478 exclusive and 739 inclusive samples at 251,669 calls per process.
%EQL had 88 of each at 804,289 calls. A call threshold alone favored
the cheaper function.

[Measured runs](../../bench/fasl/entry-cost.csv) used 12 new processes per
mode, rotating adaptive, ranked and profiled T1 on the same warmed
51-file cache. Each checked the Babel UTF-8 round trip. Values below are
medians in ms. Restore spans worker spawn through readiness and overlaps
the owner. The last column sums timed empty-feedback compilations per
process. Neither duration should be added to LOAD.

| Policy | LOAD | Process elapsed | Owner CPU in LOAD | Other CPU in LOAD | Restore | Compile |
|---|---:|---:|---:|---:|---:|---:|
| Profiled T1 | 1044 | 1873 | 925 | 0 | — | — |
| Adaptive | 1371 | 2300 | 968 | 600 | 812 | 365 |
| Ranked | 1389 | 2344 | 963 | 631 | 868 | 435 |

Both worker modes published eight live entries per load at the median.
%FIND-ENTRY (7806) appeared in 3 of 12 adaptive and 11 of 12 ranked
loads. In four separate perf runs per mode, newly installed code accounted
for 143/12,553 (1.14%) owner samples under adaptive admission and
487/12,640 (3.85%) with ranking. More time in T2 can also reflect slower
T2 code. The median paired ranked/adaptive LOAD ratio was 1.002 with
a 95% percentile bootstrap interval of [0.903, 1.086] (10,000 paired
resamples). There is no demonstrated elapsed-time gain. Leave this
experiment opt-in. Worker startup is tracked separately in eg2-xa8m.

To interpret that percentage, the denominator is all owner-thread
user CPU samples during LOAD, including runtime code. It is neither
a percentage of functions compiled nor a measurement of the regular
release image. In a separate four-process repeat on 93375cd with
ranked admission, resolving all named ranges from EGCL_PERF_MAP and
the remaining PCs by executable or shared library gave these counts.

| Owner sample location | Samples | Share |
|---|---:|---:|
| T1 | 6021 | 50.1% |
| Runtime executable | 4674 | 38.9% |
| Shared libraries | 893 | 7.4% |
| T2 | 307 | 2.6% |
| Unresolved | 116 | 1.0% |

This corresponds to 4.9% of the samples in identified Lisp bodies
running in T2. The largest runtime symbol was Objects::write with
868 samples. Neither the time spent restoring the compiler on its own
thread nor the cost of application startup appears in these shares.
The worker can still affect coverage by finishing too late to promote
an entry while it is useful.

#### Workload-only call counts (eg2-n4lj)

Compare d19605d38 and the updated profiled bundle on Linux x86-64
CPUs 6 and 7. Train each separately on four cached loads and alternate
the order across ten [pairs](../../bench/fasl/workload-heat.csv). Each
binary used its own 51-file cache and passed the UTF-8 round trip.
The figures below are calls per process in the old training profile,
calls per LOAD in the new one and total exclusive samples in the new
profile. The benchmark uses a private HOME and a minimal environment.
The startup counts from an interactive checkout need not match it.

| Function | Process | LOAD | Samples |
|---|---:|---:|---:|
| %FIND-ENTRY | 251669 | 204816 | 394 |
| %EQUAL-HASH | 162314 | 122761 | 269 |
| %EQL | 803056 | 696652 | 83 |
| CHECK-FASL-CORE | 779 | 779 | 294 |
| MATERIALIZE-LITERAL | 779 | 779 | 150 |
| DECODE-METADATA | 779 | 779 | 137 |

The ranked live entry path excludes EGCL.* names (891 of 5365
exclusive samples in the training rows). A further 1726 samples
belonged to functions with at most 49,152 calls. Even with an idle
worker, a request at the second notification needs a third notification
to publish and another call to benefit. These are limits on live
entry promotion alone. OSR is a separate mechanism. The three loader
functions above are tracked in eg2-2sg2.

Median cached LOAD went from 416.08 to 413.50 ms. Median paired
new/old ratio was 0.989 with a 95% percentile bootstrap interval of
[0.985, 1.003] over 10,000 paired resamples. Four separate perf runs
per version attributed 184/12,296 and 190/12,336 owner samples to live
T2. Neither speed nor T2 coverage improved convincingly.

### Resident OSR target generation

The saved compiler includes `compile-linked-osr`. It reconstructs the
requested Core revision and emits an assigned x86-64 body with alternate
entries for natural loops, without regenerating T1. Every such header is
an unknown entry for range analysis. The importer takes loop-carried
values from the original T1 homes and initializes spills before reaching
any safepoint. The resident loop-worker probe compares this result with
the paired emitter, then verifies both the T1 and T2 objects. This checks
code generation.

### Live OSR on Linux x86-64 and AArch64

In the ordinary bundle, retained named functions defined in the
REPL, by LOAD or in a FASL can transfer to T2 in the middle of one call.
The owner requires repeated loop samples with the same entry count.
If the worker has not started, the samples must span at least 20 ms in
the current input. This avoids restoring an entire compiler for a short
loop. A helper that already reached 16,384 backedges at a recent
input boundary uses the same delay even with a warm worker. This gives
entry compilation a chance to use the call and operand profiles across
short invocations. A single sustained invocation still qualifies for OSR.

The worker receives copied Core and compiles an alternate entry
for each natural loop. The owner checks the current body generation,
frame extent, home layout and operation, and resolves imports through
the original helper slots. A declined import leaves ordinary entry
promotion available. EGCL_AUTO_T2=0 disables both paths.

In an arithmetic-profiled saved unit, T1 finds backward jumps to
labels in fixed-arity bodies without local packet pushes. These headers
have zero local packet depth. Caller packets remain rooted and untouched.
The common path tests the low 14 bits of the updated backedge count.
Every 16,384 trips it visits a mapped checkpoint before the next loop
test. Initial fallthrough bypasses the checkpoint.

With `EGCL_AUTO_T2=adaptive`, the first eligible checkpoint submits
the saved definition, revision and header operation to the same worker.
The owner records the binding epoch. Later visits check for completion
without waiting. The caller continues in T1 if another job is outstanding,
if the activation ends early or if the source, binding epoch, pending
transfer state, target architecture, frame extent or header mismatches.
The worker reconstructs retained Core in its own image. No managed
references or live stack addresses cross the channel.

The owner verifies and links into the unused page-aligned suffix of
the current window. This path accepts ordinary pool references, local
jumps and checked frame exits to T1 before an operation. It rejects
inlining dependencies and return barriers. The new range becomes
executable only after the write phase. A separate frame map extends
the GC walk while the original registry is borrowed. The checkpoint
returns a landing address and generated code jumps there after the
Rust frame has returned. At the outer adapter return, append the body
to the registry and promote future calls only if there was no deopt
and the binding still matches. One live OSR admission is possible per
adapter invocation. Dynamic helpers use the separate helper path above.

Build the profiled loop-worker bundle above and run
`python3 tests/asdf/live-osr.py`. The test stops calling an entry candidate
immediately after its second sample, then demands OSR in another
function within the same input. It checks partial T1 heat,
one entry side effect, inherited values, float deoptimization and
a moving GC during the imported loop. The default test requires zero heap bytes for the
borrowed pair on both Linux targets. With `--heap-pair`, the caller also
stores the pair in a global variable. This case requires one 16-byte
allocation and checks that both arguments and the global still refer
to the same pair after GC. AArch64 runs both cases in CI.

On AArch64 the owner checks a fixed-arity wrapper that constructs one
pair from arguments or NIL and forwards it to a reader in two to six
register arguments. It checks every borrowed argument for escape with
the same analysis as x86-64. The emitted entry guard pins the call to
the checked binding. On a hit the aligned fields occupy two mapped
stack slots and every alias receives the same tagged address. On a miss
the original wrapper allocates on the heap. Run
`python3 tests/asdf/shared_pair.py` with the same bundle to check
callbacks, full GC, nonlocal exits, publication and redefinition.

`python3 bench/arithmetic/osr.py`
times a single long call per process after worker startup where enabled.
It runs all six orderings of profiled T1, fixed and adaptive modes.
Check the OSR trace and T1 count, and measure elapsed time and per-thread
Linux scheduler CPU time over the invocation. These measurements exclude
worker startup, and fixed-policy compilation can finish after the timed
call ends.

### Speculative arithmetic in the background worker

For each observed arithmetic operation, the owner freezes three integers
at submission. They identify the Core operation, the number of sampled
fixnum pairs and the total sample count including overflow bins.
The worker builds a local vector and applies the hosted selector's
dominance rule. With at least 256 samples and 95% fixnum pairs, an
addition or subtraction can become guarded arithmetic. Mixed pairs stay
generic. The guard checks and recovery recipe are part of register
allocation. Only proved facts may remove a check.

The Linux AArch64 and x86-64 profiled bundles both apply this rule to
saved definitions. The `live-osr.py` regression trains an optional
argument function on fixnums, then overflows the addition and checks
that recovery evaluates the default once. A second function trained
on both integer and float operands must stay in T2 for both types.

The owner records T1 arithmetic counters at publication so that calls
made during compilation cannot look like guard failures. After a deopt,
a guard that resumed at its T1 operation advances the corresponding
function's counters. At the next complete input boundary the owner
demotes those versions, leaving other optimized functions installed.
The session's single-attempt policy prevents immediate re-promotion.
This is function-level feedback. Repeated misses within one input can
still deopt before the boundary, and saturated counters can hide a miss.
`T2-guards` reports frame exits at installation and `T2-backoff` records
successful demotion.

For a small example from UIOP, train the worker on the following form
and evaluate another input after compilation finishes.

```lisp
(loop repeat 16384 do (uiop/launch-program::%signal-to-exit-code 7))
(egcl-ext:function-tier 'uiop/launch-program::%signal-to-exit-code)
(uiop/launch-program::%signal-to-exit-code 1.5)
```

This function adds 128. With integer training on Linux x86-64, the
installed T2 text in the perf jitdump was 152 bytes with one tag test,
an overflow branch and no calls. The float returned 129.5 via T1.
With half integer and half single-float training, the installed text
was 263 bytes with two tag tests and two call sites. It stayed in T2.


Run `python3 bench/arithmetic/resident.py` on a profile build for a
paired timing check. It trains separate processes, checks the installed
tier and guard trace, then measures a T1 caller that passes the result
of each call to the next one. Timings include the loop and call overhead.
On one Linux x86-64 machine the median paired guarded/generic ratios
were 1.001 and 0.993 across two eight-pair runs. Neither run establishes
a speedup.

### Guarded structure reads in linked x86-64 T2 (eg2-hv72)

An ordinary single-result call can bypass a reader when the original
linked Core consists of exactly a structure read of argument zero and
a return of that result. Require one fixed argument, one layout, and
a tagged slot. Skip NOTINLINE sites, multiple-value calls, raw fields,
setters and readers with additional effects. Check the packed first
opcode before decoding a potential callee.

The caller stages the object in RDI as usual. For a second tagged
slot the successful path looks like this (Intel syntax).

```asm
mov  r11, [rip + binding]
cmp  r11, [rip + original_callable]
jne  miss
lea  eax, [rdi - 5]
test al, 15
jne  miss
cmp  dword ptr [rdi - 5], layout_id
jne  miss
mov  rax, [rdi + 11]
jmp  result
```

The tag check precedes any dereference. A miss sets the argument count
and runs the original named call, retaining its GC map and nonlocal
transfer check. A hit rejoins at the normal result move. Neither path
repeats argument evaluation. The original callable identity stays
valid when the reader promotes. Redefinition changes the binding and
the fallback observes the replacement. This path uses no speculative
frame reconstruction and keeps the ordinary call's register clobbers.

### Speculative resident structure accesses on x86-64

For resident helpers, the owner can pin generated readers and
writers of the same structure layout. On the first compilation, T2
can replace repeated accesses with checked field operations before
register allocation. Each operation keeps the original call's site
and arguments. A hit reads or writes the field directly and leaves
other live registers intact. Each site checks its current binding.
Accesses that trace back to the same entry value can share a guard
on its exact layout. For repeated writers, the entry guard also checks
the minimum word count needed for the highest slot. The signed size
comparison rejects a mixed instance with a raw suffix. A collection
can move the object while preserving its layout and size. Each writer
uses the current receiver and checks the old field at the store.

A writer checks that the slot is tagged and both the old and new
values are fixnums. This rules out both a deleted pointer and a new
pointer. A proven input range can discharge the new value's type and
bounds checks. On success, the result inherits the writer's bounds.
A subsequent field read still needs its own type evidence.

For an unrestricted tagged slot, T2 tries this path when a sampled
addition or subtraction feeds the writer directly or through copies.
At least 95% of 256 or more operand pairs must be fixnums. Only a
successful guard or a static proof can establish the result tag. Even
when the new value is known, the old field still needs its tag check
for the GC deletion barrier.

Every miss occurs before mutation. T2 restores the frame and resumes
T1 before the original call, so earlier writes stay committed. A shared
entry miss resumes at entry. After eight misses the retry uses mapped
accessor calls with local guards, allowing inherited layouts and
redefined accessors to run without repeatedly leaving T2.

### Preloading a caller and checking loop guards

Build an instrumented application with one additional trusted Lisp file.
The builder reads the file in CL-USER after ASDF and before the REPL,
then saves its definitions in the same linked unit. Use a named package
for the functions to be promoted. The file path is relative to the
repository root unless absolute. Building replaces the release REPL.

```sh
compiler/bootstrap/build-cold.sh --bundle --profile --preload tests/asdf/loop-worker.lisp
python3 tests/asdf/loop-worker.py
python3 bench/arithmetic/resident.py --saved-caller
python3 bench/arithmetic/resident.py
```

On Linux, run `python3 bench/arithmetic/links.py [binary]` with that
same profiled image to compare T1 call costs. Pass `--background` to
warm all four callers and the UIOP callee and require T2 before and
after the timed rounds. Each process times a saved
caller, a REPL caller using the UIOP function by name, a REPL caller
given the function as an argument, and local addition. The script pins
one CPU, shuffles the order, and reports median main-thread CPU time
after one warmup round. The FDEFINITION count shows whether named calls
still run the general name lookup on every iteration. Reading the
function cell directly still observes redefinitions. Passing a function
object explicitly instead keeps the original function.

A sampled arithmetic operation dominated by the loop's body successor
can justify considering its signed exit test for optimization. This
decision only estimates traffic. The compiler separately traverses
all incoming SSA values, including backedges. For a fixed-arity
function it can check initial arguments before the first effect and
rely on successful checked arithmetic for subsequent iterations.
Entry failure resumes T1 before any effect. The object verifier and
liveness checks still cover the overflow exits.

The Linux x86-64 probe reads actual T2 code from a perf jitdump using
GNU objdump. It checks for a poll and overflow branch and rejects
repeated tag tests in the accumulation loop. A float input must compute
the right sum with exactly one counter increment. A second loop checks
that both its caller and its UIOP callee reach T2.

The timing script reports wall time and main-thread CPU time from Linux
schedstat. The saved caller can promote alongside its callee. The
default caller is defined at the REPL, where the caller stays in T1
and uses different linkage. Keep those comparisons separate. On one
busy machine, eight paired runs of the saved loop gave a median
guarded/generic CPU ratio of 0.997 and guarded/instrumented-T1 ratio
of 0.806. The first ratio provides no clear evidence for a benefit
from speculation alone.

### Native profile collection

On Linux x86-64, run a T1 training job with

```sh
target/release/egcl --profile --script tests/preview/sum.lisp 20000
```

The result is 199990000. Standard error receives two readable forms.
The first begins with `(:egcl-profile 1 ...)`. Its rows contain definition,
revision, Core operation, kind, heat, overflow count and up to four
`(token count)` pairs. The second begins with `:egcl-decisions` and
reports branch samples, tag hints, call candidates, sample age and
remaining growth allowance. A cold or declined site has no inline target.
The preview uses definition numbers local to one linked unit. Never
apply a batch to a different unit just because those numbers match.

The host retains that unit until it receives the sample batch. It builds
the pruned SSA graph directly from the retained Core, without reading
the source again. The general T2 decoder decides which bodies it can
compile, including computed calls and dynamic control. Inlining has
separate restrictions on the caller and callee. A T1-only operation
still yields a decline with its Core site and operation name.
Only compiler-produced numeric data passes back over
the pipe. No Lisp object or machine address crosses it. This diagnostic
mode builds an assigned general T2 machine function after the invocation.
It reports selected guards under `:GUARDS`. It leaves the installed code
unchanged and executes the source only once.

Branch samples weight live ranges before allocation. For ADD and SUB,
constant folding and proven fixnum operations take precedence. Otherwise
a site needs at least 256 samples with at least 95% fixnum pairs, including
overflow bins in the denominator. The selected guard checks both operands
and arithmetic overflow before committing a result. A miss resumes T1 at
that operation. Cold, mixed below threshold and mismatched revision sites
keep the generic template. In the example, ADD gets a guard at site 1
while MAIN's loop increment has a static proof at site 12.

For an indirect call example on Linux x86-64 run

```sh
target/release/egcl --profile --script tests/preview/profile-indirect.lisp 20000
```

The result is 200010000. In full T1 profiling mode, INVOKE and
SAVE-INVOKE sample the resolved callable after the tag check. A symbol
lookup rejoins before sampling. Relocation kind 29 records the pinned
body's definition and revision in the same four-bin format as a named
call. The example reports token 12884901889 (definition 3, revision 1).
Closures sharing code contribute to one bin even when their environments
differ. No managed address enters the histogram. The decoder requires
the sampler between the invoke guard and the original dispatch.

The planner reports `:INDIRECT` for stable live candidates and `:STALE`
for an unresolved revision. Neither consumes the named inline budget.
The ordinary x86-64 helper worker has a separate, bounded path for
REPL and FASL functions. In functions containing a loop, T1 samples
primary-value INVOKE sites with zero or one argument for the first
16,384 visits. NOTINLINE sites are excluded. The owner selects at most
one site per job by target hits, resolves the immutable pinned body,
and checks its full version. Lisp requires at least 256 samples and a
95% majority including overflow. Only a lifted local body with at most
five Core operations can cross to the worker. It receives the numeric
identity and serialized Core. The original environment stays on the owner.

For x86-64 resident code, a local function whose body captures nothing
has a known identity as soon as the compiler installs it. Later siblings
and nested bodies link that same function into their own import tables.
Primary calls use CALL directly. Calls that pass on multiple values use
SAVE-INVOKE so an eligible tail call keeps its poll and jump. A forward
reference, recursive reference or captured environment still uses the
lexical binding. Recompiling the enclosing definition creates new links
without changing the ones held by older callers.

Different helper compilations can both use object definition 1. The
runtime sets bit 31 of the callable definition word for x86-64 helper
bodies and uses the one-based arena index in the other bits. Primary
definitions cannot use this bit. Each replacement has a new index,
and promoting an existing body preserves its identity. Image restore
reconstructs closure versions from their relocated pinned bodies.

T2 recognizes a captured cell read or checked fixnum addition or
subtraction using the captured value. It emits at most 128 extra bytes.
The hit checks for a five-word callable of the expected identity and
reads the current environment and cell. On a miss the original mapped
call still owns argument checking, allocation, errors and multiple
values. The inline prefix has no observable effects or safepoints.
Larger closures and calls with arbitrary effects stay generic. The
[CLOS dispatcher](../user/runtime-tools.md) also samples SAVE-INVOKE for
direct primary methods.

### Named calls in the x86-64 background worker

For live REPL and FASL definitions with a jump, T1 can also sample
CALL and SAVE-CALL sites with the same bounded counter and NOTINLINE
exclusion. Small wrappers with one named call and at most 16 Core
operations can supply samples even without a loop. A sample records
the version of the callable loaded from
the binding slot. Recovery skips the sampler and uses the original
mapped call instruction. The verifier checks the entire sequence for
both the full and bounded encodings.

The owner selects one named path or indirect target per job. Each named
candidate needs at least 256 samples and 95% dominance, including
overflow. The owner checks that the current named binding still points
to that pinned version. Only the caller's local slot, the numeric
version and Core cross to the worker. Publication checks the binding
again before patching the guard. A stale job can never silently attach
its compiled arithmetic to a different definition.

The worker uses the shared SSA inliner. It renames homes and labels,
joins returns and assigns registers across the combined graph. The
path supports a caller, an optional wrapper with one named call and
a leaf, each with fixed arity up to six. The combined child budget is
one quarter of the caller's operation count, clamped to 16 through 64
operations. The leaf also has to fit the wrapper's own budget. All
recovery frames must fit. Other child calls, heap reads needing imported
pools, dynamic bindings and unsupported control effects are excluded.

The two call sites can both use local import zero for different
symbols. The owner resolves the wrapper's import in its own pools and
keeps its arena slot and pinned identity on the compilation ticket.
Only the worker copy uses private guard index #x80000000 with definition
zero. The owner checks both bindings before installation. A replacement
after installation misses the guard at the corresponding depth.

When SAVE-CALL immediately precedes BIND-VALUES, each inlined return
copies its results directly into the caller's binding homes before
the join. A short return fills missing bindings with NIL. Extra values
stay live through the return for recovery. The child's homes are
disjoint from the caller's, so these copies cannot overwrite another
source. The fast path skips the original binder and needs no runtime
values packet. On a miss, T1 still executes the original binding
sequence with its normal multiple-value convention.

The hot path checks the live binding before entering the child. A
binding miss resumes T1 before the original call. A failed arithmetic
guard inside the child reconstructs all active T1 frames, including the
parent return PCs, and resumes at the failing child operation. Recovery
uses the pinned arena version for child lookups because two independent
objects can share definition 1. The executing window owns the staging
buffer. Eight misses retire the speculative entry. These exits have
no caller-local arithmetic profile for a generic retry.

For a named call example run

```sh
target/release/egcl --profile --script tests/preview/profile-calls.lisp 20000
```

The result is 200010000. STEP-SUM selects SUM-PAIR and reports
`:INLINE-PATH (2 3)` with `:INLINE-BYTES` counting the complete emitted
x86-64 object, including metadata. This diagnostic discards the object.
The native tests install bodies selected by the same planner from
replayed batches on both architectures.

The planner follows one monomorphic chain of fixed-arity bodies with
branches, loops and early returns. It accepts named primary and saved
packet calls, checks arity, NOTINLINE, ancestry, depth, frame extent and
a shared growth budget, and requires revision one for the current inline
descriptors. Each selected call checks the current callable identity at
the original lookup. A replacement resumes T1 before that lookup. No
assumption about a global binding survives unguarded across a call or
poll. After cloning, operand samples come from the innermost original
definition and operation ID. A cold addition in a hot child still uses
generic arithmetic. Bimorphic sites and newer revisions keep ordinary
calls in this path. Decline jobs whose homes and allocated spills exceed
the backend frame limit.

Each cloned body gets private labels and homes. A branch that skips the
call also skips the guard. Each child return publishes the packet or
copies the primary value (NIL for zero values) before joining the caller
continuation. Rebuild SSA over that graph. For a primary consumer,
`inline-keep` records the remaining return operands as uses without
emitting an instruction. The original T1 child still reads those values
if a preceding guard fails. They need recovery locations and must remain
roots at any intervening poll.

For layout feedback run

```sh
target/release/egcl --profile --script tests/preview/profile-array.lisp 20000
```

The result is 5100000. The x86-64 sampler uses optional relocation 24
for AREF. A non-heap argument records token one. A heap argument records
one plus its unsigned 32-bit layout, leaving zero available for an empty
bin. No address is recorded. A monomorphic site meeting the arithmetic
sample thresholds selects `:GUARD-AREF` for a simple vector, packed
octet vector or one of the three packed string widths. Other sites retain
the generic read. Writes keep the existing store and barrier protocol.

On x86-64 a direct two-argument CL:ELT call also has a fast path in
both tiers unless declared NOTINLINE. The compiler evaluates the
sequence and index once in order. A probe checks the exact plain
octet layout and tests the tagged fixnum index against the current
length using an unsigned comparison. A successful read returns a
fixnum from 0 through 255. Zero is true in Lisp, so NIL can signal
a miss. The miss calls ELT with the saved arguments. This also
handles lists, displaced storage, fill pointers and index errors.
The probe never unwraps a descriptor, since the backing vector can
extend past the logical end of the sequence. The merged result has
no byte guarantee because the ordinary ELT call can return any object.

For a local guard both native backends check the heap tag, require
the exact layout and compare the tagged fixnum index against the current
tagged length as unsigned. A mismatch resumes before AREF with the original
operands, including when the destination aliases the owner. Each read
checks again after any poll or call. The payload address exists only
during the load. AArch64 tests replay layout samples and exercise the
generic recovery path under QEMU. Native sampling is currently x86-64 only.

For the entry guard diagnostic run

```sh
target/release/egcl --profile --script tests/preview/profile-entry.lisp 20000
```

The result is 50000. ACCUMULATE reports `:ENTRY-CHECKS ((0 . 4) (1) (2))`.
Argument zero must be a simple vector of length at least four. The
trip limit and seed must be fixnums for this version. The decision
log describes a proposed compilation.
The [native fixtures](../../tests/targets/rotation.rs) actually run scalar
and grouped profiled code with these kinds of assumptions.

Only ordinary fixed-arity entry supports this optimization. Inline paths,
rotated jobs and OSR imports keep their previous checks. Before moving
arguments to allocated locations, test the original homes. A miss enters
T1 before its first operation, including when that operation has no
snapshot. No Lisp effects have run. This preserves zero-trip behavior,
early exits and the order of type and bounds errors. The x86-64 object
uses its existing first-operation resume relocation. AArch64 jumps into
the paired T1 body just past initialization with the canonical frame size.

A profiled simple vector read in a natural loop qualifies if its owner
is an entry argument through copies and its index has a proven nonnegative
fixnum range. Require the maximum of all necessary lengths for that owner.
Cap the tagged length at a positive signed 32-bit immediate. The layout
and length of a simple vector are immutable. Its contents and address
can change. Load each element through the current tagged owner, leaving
no payload pointer live across a poll.

For each guarded addition or subtraction, follow copies and all incoming
phi arguments. Every reachable source must be an entry fixnum check,
a proved fixnum result or the successful result of guarded arithmetic.
Otherwise retain the operand test. Overflow still exits at the exact
arithmetic operation. A mutable vector element always needs its own
type check. Profile frequency alone cannot justify removing a test.

A signed loop exit with at least 256 sampled fallthroughs can reuse
the same proof for each comparison operand. This threshold is a cost
heuristic. An index initialized to zero and advanced by a proved unit
addition needs no additional check. A bound from an argument requires
an entry check. If any backedge supplies an unchecked value such as a
mutable array element, keep the affected operand check at the comparison.
The move schedule carries a two-bit mask into both native emitters.
The signed comparison and exit remain in the loop. Cold comparisons,
T1 templates and OSR jobs still test both operands.

Native entry and backward jump sites count visits. Named calls observe
the actual callable version loaded for dispatch. Conditional branches
sample taken and fallthrough outcomes. ADD and SUB sample low tag pairs
with even nibbles normalized to fixnum. The first visit samples, then a
deterministic per-site generator selects intervals of 16–47 visits.
For branch outcomes on both ISAs, use 8–15 visits while the site's
epoch heat is below 16,384. This supplies at least 1,093 observations
for an uninterrupted 16,384-visit test in the single-owner window.
Then return to the ordinary interval. Independent trip counts keep
one long run from justifying grouping in mostly short invocations.
The compiler still requires 1,024 observed outcomes and all existing
trip, side-exit and code-size checks. An early drain or an infrequently
visited branch can still leave the first compilation undersampled.
Individual samples can miss rare behavior. A zero edge count never
proves that an edge is unreachable.

For DOTIMES and LOOP forms lowered to DOTIMES, the front end marks a test
only when the body leaves its zero-based counter alone. A nested write
to the same home disqualifies the outer test. The x86-64 and standalone
AArch64 T1 samplers use the frame's tagged counter at the taken exit.
Kind 25 uses the test's operation ID and records one heat event per
normal completion. Sample keys 1 through 4 represent zero, 1–3, 4–15
and at least 16 completed iterations. Recursion and suspended callers
need no shared current count. Early transfers supply no exhaustion
sample, so retain independent branch and side-exit evidence.

Full x86-64 profiling also recognizes DO, LOOP and TAGBODY loops when
the first decision after the header poll exits on >= or EQ. The compiler
follows copies in SSA to prove a constant fixnum seed and one
backedge with a nonzero constant integer step. It skips alternate entries,
unproven updates and thresholds outside the fixnum range. On the taken
exit T1 reloads the counter from its frame because a generic comparison
can leave an ordering in the result register. Only the sampled exit
compares the counter against `seed + step * n` for n equal to 1, 4 and 16.
Signed comparisons count thresholds reached in the direction of the step.
A bignum counter has passed all three thresholds. Sites with the same
thresholds in a function share the sampling code. Inlined copies
inherit both branch and completion observations from the original site.
Ordinary T1 and bounded sampling skip this graph analysis.

The window drains its non-executable counters between invocations.
The [Lisp policy](../../compiler/profiles.lisp) halves the prior epoch once,
merges batches, sorts by descending count then token and retains four
keys. Overflow remains in the denominator. Each new snapshot owns its
bins. The resolver rejects retired revisions. A call costs one shared
slow path plus each candidate's Core length, guard and two recovery
points. These are preliminary operation estimates. The future machine
selector must also account for actual text and metadata sizes.

The [cost experiment](../../bench/calls/README.md#profiling-cost) keeps
instrumentation opt-in. The preview has a single mutator. Closure and method tokens, worker contention and
threshold-triggered enqueue are outside this measurement.

## From the preview to a general optimizer

The following is the migration design. The [current implementation](#first-ssa-implementation)
covers only the seed subset. Keep three independently testable paths during
the migration. Templates define executable recovery points. Canonical-home
SSA remains a differential test oracle. The production optimizer builds
a control-flow graph, optimizes it and selects target instructions before
allocating registers. It must be possible to disable each transformation
in a compiler job without changing any other job.

| Current code | Keep | Replace |
|---|---|---|
| [Core](../../compiler/front.lisp) | Ordered effects, source operation IDs and value contexts | Fixed home limit and implicit single-result assumptions |
| SSA builder (optimize.lisp, deleted) | Explicit effects, recovery uses and join edges | Linear label scan with a phi per home at every label |
| [Facts](../../compiler/facts.lisp) | Checked interval arithmetic and widening | Facts indexed by mutable home and inferred from loop shape |
| Inliner (x64.lisp, deleted) | Binding guard, exact argument order and ordinary miss | Callee opcode matching and supplied slot observations |
| Allocator (regalloc.lisp, deleted) | Split locations, edge copies, cycle breaking and symbolic checking | Single register bank, block-local victim heuristic and permanent home slots |
| Selection (x64.lisp, deleted) | Instruction encodings and versioned fixups | Loop recognition during emission and global tuning variables |

### Migration boundaries

The preview T2 is frozen for language feature work. Correctness fixes and
measurement controls still apply. Put new language semantics in Lisp, in
the shared front end and Core operations. T1 must be able to execute and
resume each operation. A T2 job lacking support for an operation must
decline before publication, record the reason and leave T1 installed.
Count declines separately from successful native T2 executions and
guard exits. A decline fails a parity test. Do not add a second lowering
to the preview just to satisfy a test.

The Beads graph under eg2-dik defines the cutover. The mixed-call
investigation (eg2-1ay) precedes the shared operation contract
(eg2-dik.10). From that contract the profile collector (eg2-dik.6) and
pruned SSA builder (eg2-dik.11) can proceed independently. Profiles are
captured by running the program, keyed by definition revision and stable
Core site. Supplied observations remain test inputs only.

Graph verification precedes recovery (eg2-dik.2) and the facts, loop
and instruction-selection passes (eg2-dik.12). Global splitting
(eg2-dik.13) uses those selected instructions. Specialization (eg2-dik.4)
joins allocation, recovery and profiles. Inlining (eg2-dik.7) clones
callee graphs with renamed values and nested recovery states, independent
of any caller/callee opcode match.

Removal of the preview paths (eg2-dik.14) requires inlining, OSR,
multi-bank allocation and the broader call matrix (eg2-dik.9). Keep
the canonical-home oracle isolated from production selection. Before
removal, exercise opt-in heat-triggered promotion (eg2-pcr), require
[preview performance parity](validation.md#preview-t2-retirement) and
resolve the independent transition review findings. Default automatic
promotion (eg2-dik.5) remains downstream of removal.

### Local transfer edges

The general graph propagates a stack of dynamic owners through reachable
blocks. Joins must agree on the owners and which cleanup is running.
A synthetic dispatch splits a potentially transferring operation from
its successful definitions. The unwind edges carry the old values of
homes, including a call destination that the callee never filled. Tags
are dynamic, so each enclosing catch is a candidate up to the first
armed cleanup. A running cleanup cannot reenter itself. A second throw
can supersede the first before the original transfer resumes.

The graph resolves a direct lexical exit by the unique writer of its
active token home. Copied tokens, calls and resumption after cleanup
can require several candidate edges. The runtime checks the actual
token, target kind and tag index. RETURN-FROM consumes the block
record. GO restores the packet prefix without adding a result and
reinstalls the TAGBODY record for another transfer. Each GO edge has
a separate delivery block so a backward jump enters the source label
even when the first visit also comes through GO. Unreachable labels
retain their original indices in the native landing table.

Delivery establishes a fresh effect. A block exit, catch or cleanup
also receives one packet above the saved prefix. Normal completion,
RETURN-FROM and THROW each provide one
packet, which can hold zero or more values. Before arming a cleanup,
the runtime reserves space for an empty packet so an error or GO can
enter at the same depth without allocating during unwind. Resuming
that transfer removes the placeholder.

The allocator conservatively keeps the dispatch, protected operation,
delivery and landing blocks in canonical homes. These edges require no
register shuffle after the unwinder clobbers registers. Narrowing the
constraint requires preserving every exceptional live value at each
transfer, including values dead on the successful path.

### Graph and inference

The [CFG builder](../../compiler/cfg.lisp) and [pruned SSA
builder](../../compiler/pruned.lisp) implement the first graph path for the
current recoverable Core subset. Each block has one parameter per live
incoming variable. Edges carry values in increasing variable order.
A parameter needs a phi only at a live iterated dominance frontier.
Every other parameter must be identical on every incoming edge. Tagged
homes, the ordered effect and the live packet stack get distinct names.
Checked arithmetic commits its output and effect on the success edge.
The miss retains the old definitions. Terminal transfer edges leave the
activation. Local catch and cleanup transfers also have successors
within the current function.

Liveness and phi sets use a nonnegative fixnum for the low 62 variables.
Wider sets pair that word with an immutable higher set. Dropping the last
high bit collapses the pair to its low word, so structural equality detects
convergence and zero denotes the empty set. NIL means no recovery state.
This also covers effect and packet variables beyond the last tagged home.

The verifier checks the renamed graph against block liveness, packet
depths, definition order, dominator intervals and recovery keys. Before
and after-call snapshots reference live names. A packet token records
the version of the stack whose depth accompanies the snapshot. Physical
packet locations and nested inline frames belong to recovery lowering.

[Native comparison tests](../../tests/cfg.lisp) give each tagged name a
separate home and materialize edge copies with T1 templates. The test
projection covers branches and arithmetic. It is independent of the
preview T2 emitter. Forced T2 builds and verifies the graph for each
body. The preview backend still compiles user and provider bodies in
`--tier T2` mode. Linked library bodies use general T2 with register
assignment so they can use the full Core call and control inventory.
`--tier allocated` uses general T2 throughout. T1 startup omits these
optimizer sources from the host script.

[Loop normalization](../../compiler/loops.lisp) runs for profile jobs and
graph verification. A backedge has a target that dominates its source.
Group latches by target and route outside entries through a dedicated
preheader before placing phis. Recompute dominance after splitting.
Reverse traversal stops at the header and includes every latch. Record
nested regions and all outgoing edges, including exceptional transfers.
A cycle with no dominating header receives no natural-loop transforms.

Assigned T2 can request rotation with `:rotate t`. The pass follows
copies from a header phi through a single latch, looking for addition
or subtraction of a constant and a bound that dominates the preheader.
A positive stride describes successful updates only. Arithmetic guards
and overflow recovery remain necessary.

For a contiguous label, poll and >= exit test with a jump immediately
before the exit label, reuse the jump to enter the test and let the body
fall through to it. A signed < branch now returns to a fresh body label.
The first poll and comparison still execute on a zero-trip loop. Side
exits bypass the latch as before. Rebuild SSA on a private Core copy
with original operation IDs and reverse the branch edges when applying
profile counts and range constraints. T1 keeps its original order.

[Native tests](../../tests/targets/rotation.rs) compare T1 and both T2
layouts on x86-64 and AArch64 under moving GC. Rotation stays opt-in
given the [mixed timing results](../../bench/arithmetic/README.md#ssa-rotation).
The preview emitter still handles its own rotation and grouping.

### Four-way grouping in general T2

With `:group t`, assigned T2 tries to put three copies before the
original scalar body. The copies and the scalar body share one poll.
Require a single latch, a unit stride, an invariant bound and at most
16 operations drawn from constants, copies, arithmetic, LOGAND, AREF
and equality branches to the same exit. On x86-64 a flattened body
may also contain inline identity guards. No internal labels, calls or
polls are allowed. The first signed comparison proves both tags and
I < N. Compare the tagged difference N-I as an unsigned word against
eight. Even across the full signed fixnum range that difference fits.
Each copy retains the side exits in source order.

With the original layout, SHORT-GROUP branches to the scalar body
when fewer than four iterations remain. With rotation, the initial
jump enters the header below the body. The last copy falls through to
the header poll. FULL-GROUP branches back to the first copy when at
least four elements remain. A short remainder jumps to the scalar
copy. On x86-64 the full body starts on a 16-byte boundary for aligned
entries. The initial jump and backedges skip the padding.
Automatic non-inline promotion uses `:rotate :groups` so that
loops declined for grouping retain their original order. Explicit
`:rotate t` also tries scalar rotation when no group was formed.

After rebuilding SSA, refine only the full edge (SHORT-GROUP
fallthrough or FULL-GROUP taken). Require that the distance test's
sole predecessor falls through a signed I ≥ N exit
on the identical pair of SSA inputs. Without that ordering, unsigned
subtraction can wrap. On the full-group path, intersect the upper
bound of I with max(N) − 4 and the lower bound of N with min(I) + 4.
The first three unit increments leave at least one step available.
The short path reaches the scalar join with the original I < N fact.
Both incoming intervals therefore justify the final unit increment.
Use normal range propagation for the actual arithmetic in each copy,
so the proof leaves unrelated accumulator checks intact.

Rebuild SSA with fresh IDs and check each cloned snapshot against the
original live mask and packet depth. On x86-64 each failed guard moves
its values to T1 homes and jumps locally to the original operation's
frame exit. This keeps one verified resume relocation per original
guard. AArch64 uses each clone's own move recipe and the corresponding
landing label in a baseline built from the unmodified Core. Neither
target needs a new object format. Grouped jobs currently use ordinary
entry without OSR imports. The x86-64 profiled inliner transfers both
branch observations and completed trip counts from the original
caller. Each grouped copy checks the current callable. An inline miss
uses the clone's physical allocation and the source site's logical
frames to resume the caller or child. AArch64 keeps inline loops
ungrouped.

The profiled builder accepts the same opt-in switch with additional
filters. Require a current header sample of at least 1,024 observations
and at least 16 body entries per observed exit, counting at least one
exit. Also require a current completion histogram with a strict majority
in the longest bin. This rejects a skewed workload where a few large
invocations account for most backedges. Each side exit needs at least
256 current samples with 99% or more
fallthrough. Charge three extra bodies and two control operations
(four with rotation) to an experimental per-job budget of 50 Core
operations on x86-64 or 38 on AArch64. Rotation admits bodies up to
15 or 11 operations respectively. The original layout admits 16 or 12.
Copies share operand and layout evidence with their
source. Branch counts stay attached to the original site. These are
experimental selection limits. The x86-64 `--profile` report runs this
policy on the retained unit and emits an assigned candidate when grouping
succeeds. `:grouped-loops` counts the distance tests in the transformed
Core and `:grouped-bytes` counts the complete relocatable object, including
metadata. The invocation has already returned from T1. Reporting compiles
the candidate without publishing it or rerunning the program.

### SSA verification and range analysis

Split blocks at transfers, resumable continuations and handler entries.
Build a dominator tree and insert phis on iterated dominance frontiers
for live bindings. Rename along the tree. Captured mutable bindings have
shared cells. Keep ordinary values, value packets and effect tokens
distinct. A signaling operation consumes an effect and has an exceptional
successor. Include nonlocal targets and cleanup edges in reachability.
Intern snapshots by semantic resume key and parent inline state. The
baseline home is a recovery destination, never the identity of an SSA
definition. Verify dominance, phi arity, effect continuity and snapshot
availability after each graph rewrite.

The x86-64 REPL helper compiler can request checked counters. For
a loop with a NIL exit, one backedge, a nonnegative literal initial
value and an increment by one, record the exact SSA update before
range propagation. A normal checked ADD continuation can only return
a fixnum. When its inputs are nonnegative it can only return a
nonnegative fixnum. Keep the overflow exit unless the ordinary range
proof independently shows the addition is safe. OSR imports do not
receive these assumptions.

For generic LENGTH the list counter and successful vector length
therefore agree on the result range at the join. The vector operation
still reads the current logical length, including any fill pointer.
A dotted tail follows the ordinary CDR condition path. On counter
overflow restore the original operands and already advanced cursor
and resume at the T1 ADD. Only a promoted helper can use this
before-operation exit, and the restored frame must match the T1
owner's tagged extent. The linker also resolves the operation against
that owner's actual resume table.

Assigned x86-64 SVREF can also use the relationship between a loop
index and the length of the vector. Under a successful layout check,
that relationship proves both the index tag and its bounds. The owner
must be the same SSA entry argument through
copies. At a length join every incoming edge must supply that owner's
size or be dominated by the successful LIST test of that same owner.
The latter path cannot pass the simple-vector layout check, which
must dominate the read. No assumption about a mutable fill
pointer, displaced array, or initial contents is needed.

The induction variable starts at a nonnegative constant and increases
by a positive constant on its single backedge. The seed and step must
both fit 30 unsigned bits. An equality exit additionally requires a
zero start and unit step. The continuing edge of the comparison must
dominate both the read and the latch. Consequently each read has
0 <= index < length, and even the last increment fits in a fixnum.
The allocator verifier checks the claimed proof before the emitter
uses the tagged index directly at scale four. Grouped loops and OSR
imports retain their bounds checks.

When an entry guard establishes the layout before the loop, T2 can
also reuse the induction proof at the comparison and the increment.
A local guard at the read comes too late to justify either change.
For the ordered test both operands are fixnums even on a zero-trip
entry and after the last step overshoots the bound. Use the assigned
register comparison in place of the generic real comparison.

Fold the tagged positive step into the ADD only when the continuing
edge also dominates the instruction computing the next index. Checking
the backedge alone would miss an eagerly computed update before the
test. Rebuild the evidence from the guarded access, loop edges and SSA
operands during allocation verification. Check the exact counter name
and tagged immediate. This proof says nothing about the sum of the
elements, which still needs its own overflow handling.

At a join, assigned x86-64 code can also use successful SVREFs from
different arms. For example, after `(if flag (svref v 2) (svref v 1))`
returns, `(svref v 0)` needs only a load. Index 2 still needs a bounds
check. The proof follows the chosen vector through copies and maps
each phi to its argument on that edge. A dynamic index proves only
the layout. Take the smallest guaranteed upper index across all paths.
Never reuse element contents, which can change between reads.

The search shares a budget of 16 predecessor visits. A missing witness,
an exhausted budget, a backedge or an unsupported control edge retains
the checks. OSR and inlined bodies skip this analysis.

[Fixnum analysis](../../compiler/ranges.lisp) carries inclusive intervals on
SSA edge arguments. Missing edges are unreachable. Unknown arguments
start at top. Successful EXIT-GE comparisons constrain both operands
independently on each successor. Transfer edges retain their original
facts. Widen expanding bounds on non-forward edges, including irreducible
cycles, then perform two narrowing sweeps. Check the resulting bounds
against every propagated edge before using arithmetic proofs. An unknown
generic sum may return a non-fixnum. Sampled tags provide no proof.

After a successful indexed vector or string read or write, the
subscript is between zero and one less than the tagged length. Even
at the largest fixnum length, adding one to that subscript cannot
overflow. T2 carries this range along the normal edge to unchanged
copies. In `(setf (aref v i) x)` followed by `(1+ i)`, the increment
needs no tag test, overflow branch or generic addition. A path that
bypasses the access, including an OSR entry, needs its own proof.
For displaced arrays the fact describes the original logical index.

A successful `CHAR-CODE` produces an integer from 0 through #x10ffff.
String hashing masks the initial length and each subsequent hash to
32 bits. The compiler can therefore prove that 137 times the hash plus
the next character code fits in a fixnum. An OSR entry after the
conversion must establish its own bounds before using this proof.

For a local call lowered to bindings, a successful integer test
applies to every unchanged copy of the tested value. For example,

```lisp
(defun bounded (x)
  (flet ((step-up (y)
           (let ((ok (typep y '(integer 0 100))))
             (if ok (+ x 1) 0))))
    (step-up x)))
```

T2 follows the saved predicate back to the test and the parameter
back to the original argument. On the true branch it can increment X
without another tag or overflow check. It stops at a phi, where paths
can disagree. When compiling with OSR imports, it follows only copies
and tests in the branch's own block. Imported homes may hold unrelated
values even when the ordinary entry would have made them equal.

The selector distinguishes a proven fixnum tag from a proven interval.
In a typed local loop, adding a counter in 0 through 100 to an
accumulator in 0 through 5050 yields a fixnum in 0 through 5150.
On the next iteration the accumulator declaration still requires
the narrower limit. A fused x86-64 zero-based small interval test
can skip the tag branch and compare the tagged value directly with
10100. The unsigned comparison also rejects negative fixnums. Only
a proof of the entire interval permits removing the range check.

Guarded addition, subtraction and multiplication establish a fixnum on their
normal continuation. After dataflow converges, the allocator verifies
the input tag fact at each affected FIXNUM-TEST. For a declaration
covering the entire fixnum range this discharges the test. A narrower
declaration retains the value comparison. If the arithmetic overflows,
execution resumes in T1 where the original declaration is still
checked. Generic arithmetic can return a bignum or float and supplies
no such fact. Joins require evidence on every incoming path, including
any alternate entry.

After a guarded array access succeeds, the exact subscript is a
fixnum. An octet store also proves the stored value and its returned
value are fixnums. A general vector store gives no evidence about
the value. A later access can reuse the subscript tag proof while
checking its own bounds. Within a block, copies share the proof for
their SSA source. A later assignment to the same home creates a
different value.

On x86-64 a positive constant ASH count from 1 through 61 lowers to
an integer product by the corresponding power of two. A range proof
can select an unchecked shift. Otherwise a sampled fixnum product
with a signed 32-bit factor can use an overflow guard. Doubling a
dying register in place uses ADD. On overflow, RCR restores the
original high bit from carry before the T1 frame is reconstructed.

For a profiled literal product, T2 can also infer an interval on the
successful edge of the overflow guard. Intersect the input range with
the fixnums that can be multiplied by the literal without overflow.
Multiply the surviving endpoints, reversing their order for a negative
factor. For example, doubling a nonnegative fixnum yields a nonnegative
fixnum on that edge. A type test after the multiply can reuse this fact.
If the product overflows, T1 computes the bignum and runs the original
test. A returning generic multiply cannot supply this proof.

For a short counted loop, T2 can also bound a shifted accumulator
across iterations. The counter starts at a literal, advances by one
on the sole backedge and passes an ordered test against a literal
limit on every trip. For at most 62 trips, propagate the interval of
the accumulator through its update expression and include the seed
and every intermediate result. For example, appending a masked bit
and doubling at most 15 times from zero gives a maximum of 65534.
A guarded packed load contributes its full element range on each
iteration. Starting from zero and doubling the sum of the accumulator
and a fresh 16-bit word at most 15 times gives an upper bound of
`65535 * (2^16 - 2)`. No assumption about the contents of the next
element is needed. Unknown terms outside a bounding mask can prevent
this proof. Independent OSR imports disable it.

For ASH-RIGHT with a proven fixnum dividend and a count interval
within 0 through 62, shift each endpoint by the count that makes
its bound conservative. For example, shifting -101 through -5 right
by one to three bits gives -51 through -1. A subsequent increment
cannot overflow. An unknown dividend or a possible negative count
leaves the result unbounded.

For a computed ASH count, x86-64 uses the same TRY-ASH probe in T1
and T2. The probe shifts tagged fixnums directly for counts from
−62 through 62. It clears the tag bit after an arithmetic right shift.
For a left shift it checks that shifting back recovers the original
operand, since the overflow flag is undefined for multi-bit shifts.
On failure the probe returns NIL and the caller runs the ordinary ASH
on the two already evaluated operands. T2 can omit an input tag check
when a dominating test proves that operand is a fixnum.
T2 uses the integer lengths of both signed endpoints to prove that
the largest possible left shift fits. An octet leaves 54 bits free.
For counts spanning both directions, let B be the maximum left shift.
Shift left by B, then arithmetic-shift right by B minus the actual
count and clear the tag bit. This needs a proof that the intermediate
fits and that the right shift never exceeds 63. For example, a 32-bit
unsigned word and counts from −32 through 7 need at most 39 bits and
a right shift of at most 39 places. Wider intervals retain the probe.

Loop widening keeps zero as a threshold, so adding a zero predecessor
to a positive interval can preserve its nonnegative lower bound.
Multiplication by a signed 32-bit constant can propagate both signed
endpoints and use an immediate IMUL when the operand and factor need
at most 61 bits in total. This leaves room for the positive product of
two negative powers of two.

When a shift takes an operand directly from a structure field or
from a loop variable initialized by that field, a writer for the same
layout and slot can suggest a range starting at zero. For a shift
count, T2 considers an upper bound of at most 62. A shifted value
can use a wider bound. For example, a guarded unsigned 32-bit field
and a count in [−32, 0] require only a right shift and retagging.
T2 checks the actual read in a scratch register before committing
the result. A second read requires its own evidence. A failed check resumes
T1 at the original accessor. Every incoming edge, including the
backedge, must support the interval used for a shift. An ordered real
comparison can narrow two known fixnum ranges through SSA copies.
An unknown real operand keeps the generic comparison semantics.

For an indexed loop, a sampled array access can suggest a similar
guard on the field that supplies the initial subscript. The type
`(and fixnum (integer 0 *))` specifies the interval from zero through
MOST-POSITIVE-FIXNUM. An unbounded INTEGER alone can include bignums.
When the setter for the same layout and slot checks the interval,
T2 can try it on the actual seed value. The guard covers the zero-trip
path. A successful array access bounds its index below the length,
so a unit increment still fits. A different backedge update has to
establish its own range before T2 can omit the final setter's check.

For example, if the count is nonnegative and less than a limit at
most 32, shifting an octet left fits in a fixnum. T2 untags the count
and shifts without an overflow probe. Even a zero result is true in
Lisp, so the NIL fallback cannot widen the result at the join. The
loop's final increment can still exceed the writer's declared range.

For example, warm this definition in a plain x86-64 REPL.

```lisp
(defun shifted (x) (+ 1 (ash (logand x 65535) -1)))
(dotimes (i 24000) (shifted 99))
```

The mask bounds the result to 0 through 65535, so the sum is at
most 32768. The installed T2 body in a Linux JIT dump shrank from
382 bytes at 221bec9ea to 238 bytes. After the shift, the old
register add and overflow branch became `add $0x2,%rdx` because
the tagged representation of one is two. The mask still has its
own fallback for an unknown input. T1 stayed at 679 bytes.

The resident compiler must calculate bounds within the same signed
63-bit domain as its inputs. Check the available distance to the relevant
limit before adding or subtracting an endpoint. If either endpoint
overflows, discard the result's fixnum fact. For a comparison with a
positive gap, an overflowing lower bound makes the edge unreachable.
The offline limits probe compares both gap sizes and both arithmetic
operations against exact integers and checks narrowing on a counted loop.

The profile report lists proven arithmetic sites under `:ARITHMETIC`
with either a constant result or a safe fixnum operation. The native
test projection consumes constant folds with an off switch.

[Instruction selection](../../compiler/select.lisp) runs before allocation
in `--tier ssa`. Each block retains its SSA operands and source operations.
Select a literal, proven arithmetic or a shared template. The
x86-64 arithmetic result is tied to the first operand and clobbers flags.
Use sign-extended immediates when the tagged value fits. AArch64 selects
independent results and unshifted 12-bit unsigned add/sub immediates.
Both backends consume the assigned graph. By default shared templates
require canonical homes and conservatively clobber all registers.
Selected comparisons, standalone polls and short returns have narrower
contracts.

The stack assignment coalesces all versions of a home, so synthetic
preheaders and edge moves emit no bytes. Original site IDs, polls and
resume keys pass through the shared object writer. The register-allocated
preview T2 still uses its own arithmetic analysis and instruction selection.

Propagate facts over executable edges to a fixed point. Start unreachable
edges at bottom and unknown arguments at top. Track unions of tag classes,
integer intervals, float widths, known constants, array rank, element
layout and length intervals. Limit union size by joining to a common
supertype. Refine success and failure edges of predicates independently.
At a loop header widen expanding bounds, then narrow using the exit test.
A declaration requiring a runtime check contributes a fact only on its
success edge. A sampled type justifies proposing a guard. Only a dominating
proof or successful guard permits unchecked code. For example, a vector
length bound proves an index safe without proving that a loaded element
is numeric. A call that may adjust an array invalidates its storage and
length facts. Keep immutable shape facts and kill mutable facts at unknown
writes, calls and invalidation points. Preserve guard dependencies through
common subexpression elimination and loop motion.

### Profile input and graph inlining

Use the [profile policy](#profile-guided-optimization-and-inlining) to
freeze a snapshot for a job. Key each site by defining revision and core
operation ID. Track the chain of caller sites on clones. Reject mismatched
revisions and dead weak targets. Use explicit feedback for cloned contexts
when available, otherwise discount the callee's aggregate counts. Keep
manual observations as replay fixtures. Publish only after revalidating
dependencies. A changing profile can affect profitability without
invalidating a correct body.

Split a call block **after** evaluating the operator and arguments once.
Check the callee identity there. Clone eligible callee blocks into the hit
edge with fresh value IDs, map parameters to evaluated operands, thread
the incoming effect through argument binding and give every snapshot the
caller continuation as parent. Execute optional defaults in the callee
context. Remap local exits and preserve outward transfers. Merge normal
returns and the generic miss through phis for effects and result packets.
Apply the original consumer's value context at the join. A failed guard
before callee effects can take the original call. A miss inside the clone
must reconstruct the active callee and its callers at their exact resume
keys. Until those states are representable, decline the inline. Re-run
inference and dead-code elimination after cloning. Charge the resulting
graph and all recovery states against the job budget.

### Reusing pure values in loops

REUSE-LOOP-VALUES in `compiler/front.lisp` runs on Core, before either
tier. Lowering records the operation span of each expression built only
from numbers, characters, lexical variables and the functions in
`*PURE-FUNCTIONS*`, with its total cost there. When the cost exceeds that
of the reuse test, the pass finds the outermost loop that does not change
the span's inputs and guards the span with a pending flag:

```text
  constant result 0
  constant pending 1
head:
  ...
  branch-nil pending done
  <span, which writes RESULT>
  tag-test simple V true :heap    # once per LENGTH variable V
  branch-nil simple done
  nil pending
done:
```

Nothing is speculated. A loop with no iterations computes nothing, and
an error is signaled where the original span would signal it. A transfer
out of the span leaves the flag set, so a later iteration tries again.
Both tiers compile the same Core and need no recovery descriptors.

The length of a simple vector never changes. That of a list or an
adjustable vector can, so the tag test keeps the flag set for those and
every pass reads the length again.

A loop qualifies only when it is entered by falling through its header.
A span qualifies only when it holds no operation outside the list in
PURE-P, no other operation reads its temporaries or writes any of its
homes, and no transfer enters it from outside. In particular, a :CAR in
a span reads a variable that a closure can set.

A loop does not change an input when it never writes that home, or when
one pure operation or one recorded span of unchanged inputs is its only
writer in the loop, and every path from the header to the use runs that
writer first. The path rule matters: after `(when (> i 1) (setq x a))`,
X still holds an older value on the first passes. Copies made by LET,
expressions split over several variables and literals in variables all
qualify through this rule, so the pass needs no copy propagation before
it.

The values of a MULTIPLE-VALUE-BIND are one span with several results. It
covers both the inline division and the call for other operands.

A function within 64 homes of the frame limit is left alone, since more
homes could keep it out of T2.

Structure slots and special variables are not reused. A loop may wait
for another thread or an interrupt to change one.

To cover another function, add it to `*PURE-FUNCTIONS*`. Its value must
depend only on its arguments and must not have an identity: no fresh
strings, lists or arrays. Bind `*REUSE-LOOP-VALUES*` to NIL to compile
without the pass.

### Loop transforms and allocation

Find natural loops from dominance backedges. Normalize preheaders, latches
and exits before deriving induction strides from phis. Leave irreducible
regions in ordinary control flow. Require invariant bounds, safe arithmetic,
preserved exit effects and a bounded poll distance for grouping. Choose a
factor from expected trip counts, code growth and target costs. Keep the
current four-copy loop as a regression case. Never infer profitability
from source syntax alone.

Lower to machine operations with virtual operands, register classes,
fixed inputs, tied results, clobbers and early definitions. Number use
and definition positions separately. Compute live segments including
snapshot uses and phi uses on predecessor edges. Split at bank conflicts,
fixed-register uses, calls, pressure peaks and hot/cold boundaries. Weight
spill and reload costs by edge frequency and next use, discounting safe
rematerialization. Coalesce compatible moves and color disjoint spill
ranges within the same root class. Resolve critical-edge moves after
allocation. Verify physical aliases, stack maps and all recovery recipes
against the allocated machine graph before publication.

### Evidence for replacing the preview paths

Compare templates, canonical SSA and allocated code on diamonds, nested
loops with multiple exits, closures, optional arguments, multiple values
and cleanup transfers. Force misses before and after visible writes,
move objects at polls and rebind a nested callee during execution. Compare
results, ordered effects, transfer destinations and reconstructed frames.
Replay stable, bimorphic and phase-changing profiles on both ISAs. Report
compilation time, text and metadata bytes, spills, moves and deopts
alongside application timings. The arithmetic experiment alone cannot
qualify this pipeline.

## First SSA implementation

This section and the next describe the first specialized T2. It was
deleted in eg2-xj59.11, and `--tier T2` now selects assigned T2. Git
history keeps the code.

The bootstrap optimizer (compiler/optimize.lisp) versions each tagged
home and a separate effect chain. Joins link incoming edges after graph
construction so backedges and forward branches use the same representation.
A failing checked addition contributes the pre-write home and effect to the
slow edge. A successful call captures the result home and advanced effect.

The first allocator assigns each value the baseline slot of its original
home. This coalesces join inputs without moves and retains every home at
recovery sites. It favors verifiability over register pressure. Live SSA
definitions feed the same low-level templates as baseline. Only proven
in-range integer additions of known constants fold. Test inputs and
negative recovery cases were in tests/ssa.lisp.
Native tier transitions are separate from this construction test.

## Split register allocation

### General T2 live intervals

[Live interval construction](../../compiler/live.lisp) runs on selected
instructions for `--tier ssa` and graph verification. A tagged SSA
definition owns a sequence of half-open segments in reverse postorder.
Block boundaries remain explicit even when consecutive segments touch.
Number inputs, clobbers and results separately. Before snapshots consume
the original values even if selection folded their operation. After-call
snapshots consume the committed result. A phi uses one incoming name on
each predecessor edge. Effect and packet tokens remain in recovery state
outside the tagged register bank.

The reverse verifier starts with outgoing arguments, checks the last
use and definition of every segment, and checks clobber positions.
Observed edge counts weight operand and phi uses when available.
Use both outcomes to weight the branch itself. In reverse postorder,
carry counts through a unique normal continuation, including across
polls. Sum incoming counts at a join only when all are known. A missing
backedge or an unmeasured split leaves loop depth as the fallback.
Keep inferred costs local to allocation. Only measured counts may drive
speculative policy. A zero count still gets weight one. Values
carried unchanged through a loop with a call and used only for recovery
or exit are marked to stay in their homes.

### Single-float register assignment

The general allocator assigns unboxed binary32 copies to XMM2–15 on
x86-64 and S2–31 on AArch64. Each scalar reserves its entire vector
register. Registers 0 and 1 in each vector bank are temporary inputs.
Across a straight-line sequence of single ADD and MUL operations, track
the next use of each SSA input and result. A two-bit mask requests a
tag check and extraction for each missing operand. Load directly into
a persistent register when the value has another use and space permits.
Repeated operands share one check even with only temporary registers.
Keep both operands available until the instruction reads them. The
verifier checks both reads after applying all loads, clearing temporary
registers at each instruction. Reuse dying operands, then evict the
value whose next use is farthest away, including the new value among
the candidates. On x86-64 commute these operations when the destination
reuses the second input. Keep separate arithmetic instructions.

A selected integer operation can preserve these registers on its fast
path. A label, branch, poll, call or unknown template ends the sequence.
Each result also has a tagged assignment for recovery and for uses
outside that sequence. Only the tagged assignment enters root maps.
Eviction drops the raw copy. A later use extracts the payload from the
tagged value. The verifier replays vector register writes independently
of the tagged assignment and checks the reaching SSA name on every read.

### General T2 tagged assignment

[The global allocator](../../compiler/assign.lisp) cuts live segments at
shared template boundaries. A template with a full clobber mask needs
all live names in their canonical slots from its first input through
result commit. A selected arithmetic input creates register demand.
Build connected components of tagged SSA names by linking each phi
to its reaching arguments. The pruned SSA verifier requires these to
represent the same Core variable. Separate definitions of a reused
home remain independent unless connected by a phi. Traverse components
in interval order to keep allocation deterministic across builds.

Walk register demand backward through each component. A live block
parameter can request the unique reaching piece at each predecessor
exit. Stop at a definition or a forced home window. A phi used only
for recovery or by a full-clobber template creates no demand. Check
that active pieces in a component have disjoint half-open intervals.
Rank components by weighted uses per live position. Prefer one register
for all active pieces, then try each piece separately if pressure
requires splitting. Each SSA name still owns its recovery locations
and each edge keeps its parallel copies. OSR imports the final header
assignment.

Coloring processes register requests by priority, so the allocator
indexes each used register with a bit per live position. A request
checks the half-open range of each fragment, leaving gaps available to
other values. The spill pass processes requests by increasing start
position. Its latest end per slot suffices to decide availability.
At equal starts, give incoming values first choice of their previous
slots. The verifier still sorts all assigned intervals by physical
location and start and checks for overlap independently. See the
[assignment measurements](../../bench/allocator/README.md#register-occupancy-and-spill-reuse).

A terminal RETURN of up to three values consumes allocated locations
directly. Its parallel move may read the same value more than once.
A return alone contributes no ordinary register demand. After coloring,
try spare secondary and tertiary result registers for computed values
with no other demand or forced homes, then any free register for the
whole range. Keep the primary register reserved for legalization. If
no register fits, load from the existing home. The verifier replays the
shuffle from the assigned sources. A longer return can call a helper to
grow the tail, so all sources must still occupy canonical homes there.
Saved packets and inline publication keep their own full clobbers.

The optional `*prefer-ties*` policy considers register-demanding copies,
two-address operands and guarded x86-64 arithmetic with distinct inputs.
Connect the left input and result components only if every pair of active
ranges across the two components is disjoint. When the highest-priority
member comes up, try a register free for the entire chain. If none fits,
fall back to the original component order. The policy never merges SSA
names or recovery records. When an in-place guarded operation overflows,
the cold path reverses it before restoring the pre-commit inputs. The resident
x86-64 compiler enables this preference in the general linked T2 path.
Other callers retain their own policy. See the [automatic loop
measurements](../../bench/arithmetic/README.md#automatic-loop-register-reuse).

Color spills in a separate tagged pool.
At each block entry, first give carried names their incoming slots
when those slots are available. Only already colored predecessors
participate. Assign remaining pieces the first nonoverlapping slot.
This avoids rotating live values through the stack when a new result
takes the slot of a dying operand.

### Loop tests and standalone polls

Assigned comparisons consume the current operand locations. Equality
compares tagged words directly. Signed exits still reject non-fixnums.
The grouped tail test computes the unsigned tagged distance in scratch
after the signed bounds check. All three preserve live registers. This
matters at the loop header where the tests immediately follow a poll.

Explicit polls in optimized or guarded jobs keep the current allocation
on the disabled edge. The verifier checks the before-state against every
live tagged interval and discards stale locations in its symbolic state.
On the helper edge, save each register in its unique canonical slot.
Tagged spills remain in the traced frame suffix. Recovery-only fixnum
constants require no root. The helper target is already in RAX or X9,
so saves must go directly from a managed register to the frame.
The mapped return checks for a transfer before any reload.

On AArch64 the loader derives the save count from the instruction stream,
checks distinct permitted registers and aligned home offsets, and requires
matching reloads and a CBZ spanning the complete slow path. Reload before
the common continuation checks revocation.

In x86-64 assigned loop bodies the ordinary request-byte check branches
on a pending request. A clear byte falls through to the next edge moves.
The slow path lives after the terminal transfer, saves roots, calls the
runtime, checks transfer status and reloads before jumping back. Keep
Before on the comparison and AfterPoll at the slow call's checked
continuation. The two records can be separated by other operations.
The loader checks the local branch targets, distinct register and home
pairs, matching reloads and rejoin PC. If several eliminated operations
share the test PC, the last Before record owns the poll. Calls and
resume records remain in increasing PC order, allowing ties for resumes.

Polls with pre-test moves and bodies with revocation barriers, forced
exits, inline recovery or OSR entries retain the inline slow path.
Here the disabled branch skips the entire helper continuation.
The revocation check, when present,
must begin at the exact mapped resume position. It reads saved register
values from collector-updated slots on an exit. Reload registers only on
the valid continuation. T1 and allocation helpers retain their original
canonical frame contracts.

### Copies and recovery

Optimized jobs select Core copies and fixnum constants directly.
Neither consumes the full template clobber window. A constant used
only by recovery in one segment can use an `(:immediate value site)`
location. Both this value and a selected literal hold the mathematical
fixnum until emission. A tagged 64-bit word may exceed the compiler's
fixnum range. Arithmetic instruction immediates are tagged during
selection after checking their untagged bounds. The site distinguishes
equal constants with separate SSA definitions. Reject this location
for any real operand, edge, home constraint or overlapping template
barrier. Verify the literal against its defining instruction and emit
it only on an exit where T1 needs the value. Forced recovery tests
cover an addition with both inputs folded away. OSR jobs use the same
selection rules after accounting for every alternate entry. Unoptimized
jobs keep their canonical template behavior.

Each split and CFG edge has a parallel move schedule. Replay assignments
symbolically from each block entry, dropping stale copies at clobbers.
Check all operand and recovery reads, require complete disjoint coverage
of every segment, and prove outgoing moves establish the successor's
parameter locations. The allocated path builds one frame recipe for
each reachable SSA snapshot. Its key is definition, revision, Core site
and phase. It records the machine position, pending packet depth and a
physical source for each live tagged T1 home. Read all sources before
overwriting any destination. The effect token orders commits and has
no physical word. Packet payloads stay on the traced packet stack.
The verifier stages each recipe against simulated registers and slots
and checks both SSA identity and current location. The recipe stays
in the compiler. For an enabled exit it becomes a sequence of physical
copies followed by a phase-specific relocation.
The `--tier ssa` mode emits the fixed-home reference path.

[Assigned x86-64 emission](../../compiler/assigned-x64.lisp) runs under
`--tier allocated`. It uses the destination register for two-address
arithmetic when the old right operand survives the initial move. Otherwise
it computes in reserved RAX. R11 holds parallel-copy cycle temporaries,
leaving RAX available for memory-to-memory moves. Spills extend the
initialized tagged portion of the EGC1 frame and count toward the home
limit. Dense maps trace that entire area. Before emission the allocator schedules argument and return
register moves from tagged homes. The verifier replays these copies,
checks the count register and tail homes, and checks primary publication
on normal return. Shared x86-64 templates still emit overflow words,
counts, dispatch, transfer checks and polls.

For fixed-arity x86-64 helpers promoted from T1, a proved same-owner
SVREF loop can move the simple-vector layout check to function entry.
An entry contract of (argument . 0) requires the vector layout with
no minimum length. The loop proof checks the actual length separately.
A miss resumes T1 before the first operation, with arguments still in
their original homes. For example, a zero-trip loop over NIL or an
empty string can still succeed. Side effects execute exactly once.
Only the successful path may use a direct element load. Verify both
the entry contract and the loop proof before emission. An OSR entry
cannot bypass the contract. The check establishes a stable layout,
never a stable address, so the tagged owner remains a GC root.

After the entry guard proves a simple vector access safe, read directly
into the assigned destination. On x86-64 use the tagged index at scale
four and a displacement of 16 minus the heap tag. On AArch64 use a
shifted ADD into X0 followed by LDUR. Neither path carries a derived
address through a poll. Unproven accesses retain the full guard.

Fallthrough copies follow the normal continuation, including any
after-call resume point. A taken branch with moves targets a separate
stub which copies its arguments before jumping to the destination.
Synthetic preheaders concatenate the incoming and outgoing sequences.
The allocated CLI path currently requires Linux x86-64.
The AArch64 target tests exercise these schedules through both a
freestanding harness and the Linux runtime under QEMU.

### Assigned AArch64 frame exits

Guarded arithmetic uses the assigned inputs directly, reserving X0 and
X9 for spills and scratch. Test any unproven tags before arithmetic.
If ADDS or SUBS reuses a dying operand, branch on no overflow. On
overflow, undo the operation modulo word size before recovery. For a
right-hand destination in A − B, reconstruct B as A − (A − B). Use
scratch if both inputs alias the destination or the destination holds
an unrelated snapshot value. A tag miss skips the undo. A miss
restores the before-state using the shared parallel move scheduler
and drops spill space by setting SP relative to X29. The static linker
resolves a local landing by definition, revision, site and phase in
a second body generated from the same Core with optimization disabled
and all values in canonical homes. Both bodies share the saved FP and
LR. The fallback calls the noncollecting execution arithmetic helper.

Optional return barriers read a per-version revocation word after
committing a primary result. Transfers skip the barrier. The QEMU
probe revokes the caller inside the callee and checks exactly one
invocation, result publication, stack extent and pending transfers.
The freestanding test substitutes a numeric helper. The runtime test
installs both bodies in one window with separate frame maps, forces
a ratio miss and collects across the recovered frame. A poll barrier
uses the incoming canonical homes after GC rewrites them and resumes
after the successful poll. The tests exercise replacement in a child
and at an active poll with aliased register and stack arguments.
Fixed-arity callers may reserve a traced packet before a call. On
normal return they capture X0–X2, X6 and the scratch tail before the
revocation test. A transfer skips capture. A forwarding call leaves
the count and result locations intact. A consumer either restores
the complete packet or binds selected positions with NIL padding.
The compiler compares packet depth at each exit with the corresponding
canonical snapshot. Recovery preserves the execution's packet stack.
The installed probes include 130 results, a guard failure with a live
packet, nested packets and a moving object rooted only in a saved tail.
The direct T1 emitter also accepts Core bodies with dynamic landing
blocks. It walks source operations without SSA reachability pruning,
so exceptional successors remain available. X29 identifies the owner
of each control record across a same-frame exit. A transfer discards
outgoing stack arguments before calling the shared unwinder. Only
frames with local obligations dispatch to landing numbers. Other
frames propagate X8 and the pending token. The tests force a lexical
return through a recovered caller that shadows a special binding.
The T1 owner then runs cleanup and delivers the saved values. Separate
source tests exercise a cleanup that replaces the original throw,
normal cleanup, RETURN-FROM and GO. The shared lexical loop tests a
moving argument and a protected backward GO followed by RETURN-FROM
in the same frame across repeated OSR and guard failures.

### Forced inline recovery on AArch64

Both backends check the flattened recovery recipe against the original
SSA snapshots. Each parent contributes its after-call live values
except the result that T1 will commit. The leaf contributes its
before-state. Packet depths add across these logical frames.

On Arm the reserved gaps between consecutive slices of tagged homes
become the saved X29 and X30 pairs. Restore live homes in parallel,
keeping SP below the entire flattened frame. For each parent, ADR sets
X9 to a local child stub. Branch to the original T1 BLR X9 instruction
so X30 gets the existing mapped return PC. The stub writes the saved
pair in the gap and advances X29. Only the last stub sets SP to the
canonical leaf extent and branches to the failing operation. No helper,
poll or allocation intervenes. Returning from the leaf now runs each
original T1 result consumer in turn.

The Linux musl QEMU tests use explicit and profile-selected paths with distinct
revision-one bodies, up to six arguments and at most 32 total words
including spills. They rebind each callee and replace the leaf while
the reconstructed callers are suspended. Physical Arm validation
remains open under eg2-n1l. The native feedback test trains T1 callers
and a looping child, compiles the observed paths, then checks early
returns, moving collection, prior special writes and redefinition.

### Sparse suspended callers on Linux x86-64

For fixed or bounded optional entries with ordinary named calls, the assigned backend
can omit clearing local homes on entry. It uses the same barrier point
as assignment verification. A tagged SSA segment spanning the call
clobber must survive in its canonical home. Set that bit in the
[return mask](abi.md#roots-host-calls-and-lifetime). An argument dying
at the call belongs to the callee. The result has yet to arrive. For
recursive Fibonacci the first call retains N in slot 0 and the second
retains the first result in slot 4.

A terminal forwarding call needs no caller roots. The callee owns the
arguments and only the epilogue follows. Optional entries still save
the raw count for stack walking and initialize omitted arguments to
tagged zero. A single optional register argument uses CMOVA to select
the supplied value before storing it once. Stack arguments still use
branches so an absent argument is never read. Rest entries stay dense.

Require that only arguments are live at entry and every emitted call
and poll has an SSA block. At a standalone poll use the verified
before-state recipe. Register values are saved into their canonical
homes on the slow path. Spill values remain in their assigned slots
after the Core homes. Both locations must be updated by a moving GC.
A packet call uses the same all-register clobber as a primary call.
BIND-VALUES consumes its results before any further poll.

Restrict operations to supported arithmetic, simple data moves, symbol
and NIL loads, SVREF, branches, polls, calls, packet binds and returns.
Single-key hashing also qualifies. The heap-key helper may update
identity metadata but cannot collect or call Lisp. Other key helper
modes keep dense frames.
Keep dense frames for other operations, inline frames, OSR, forced exits,
return barriers and profiling instrumentation. Entry guards that require
canonical homes also keep dense frames. Eligible reader and fixnum guards
can restore those homes on a cold exit. A guard miss first repairs
any destructive arithmetic and restores live recipe sources. Only then may it zero all
remaining T1 homes before switching to a dense scan. Spills outside the
resumed frame disappear when the frame is resized. At this point the
recipe no longer needs XMM0. Zero it once and use MOVUPS for adjacent
dead homes and MOVLPS for an isolated word. The stack grows downward,
so a pair at indices i and i+1 begins at RBP − 8(i+2). Neither store
can cross a live home or the end of the resumed frame.

The same proof applies when the eligible body has no normal calls.
An empty root table tells the emitter to skip clearing unused homes at
entry and clear holes on recovery. If there are no emitted calls the
object still uses the ordinary zero-call header. A cold numeric or
SVREF failure that calls a handler emits a zero mask. The callee owns
the arguments and the caller has no continuation that reads locals.
Check the highest live physical slot at each site. Use wide maps
when a poll is present or an ordinary call needs slots 32 through 63.
Any higher slot forces dense initialization and scanning for the
entire function. The packet return epilogue left after a DEFUN
with explicit returns does not need a map. RESTORE reads the saved
packet without a safepoint. See the [linked leaf measurements](../../bench/arithmetic/README.md#linked-arithmetic-leaves).

### Incoming arguments on Linux x86-64

When register ties are enabled, prefer an argument's incoming register
if it belongs to the allocation bank and is free for the whole group.
Sparse frames with at most six arguments can also bypass the initial
store and reload. Require a verified entry shuffle consisting entirely
of register loads from distinct argument slots. Rebuild it as parallel
moves from the ABI registers, keeping a store for each argument without
a load. Schedule cycles with the existing scratch register. A value
already in its destination requires no instruction.

The resulting locations must match the verified schedule at the first
operation. As with other sparse homes, a skipped slot is unavailable
until materialized. The assignment still spills values live across a
call, and guard recovery reconstructs T1 homes from assigned locations.

### Register results on Linux x86-64

After assignment verification, a fixed primary store and its only
immediate reload on the normal edge can become one register move.
Allow dense and sparse callers. Require a canonical result home, a unique register
destination and an edge made entirely of independent home-to-register
copies. Emit the move from RAX after the transfer check and remove
that reload from the edge. A callee returning multiple values still
supplies its primary in RAX. Packet consumers retain their publication
sequence. A result needed across another call must reach its canonical
home before that call's GC map takes effect.

The [register record](abi.md#roots-host-calls-and-lifetime) describes
the location at the normal continuation. No asynchronous scan occurs
there. A later guard uses its own assigned recipe to reconstruct T1
and can resume before the guarded operation without replaying the call.

### Register-only returns on Linux x86-64

Assigned T2 can recognize a leading fixnum literal, a comparison
against a register argument, and a fallthrough return of one register
argument. For one to six fixed arguments, check RCX, the argument tag
and the signed comparison before allocating a frame. A hit puts the
chosen argument in RAX, sets the result count to one if necessary,
clears carry and returns. On every miss all registers and the stack
are intact at the usual prologue. The full path repeats the arity
check and handles numeric fallback, including real comparison.

For the exact `:branch-real-ge` tested by the prefix, a fixnum reaching
the framed comparison must take the branch. Every smaller fixnum has
already returned. Retest only the argument tag and jump to the original
edge, including any scheduled moves. A non-fixnum
can take either edge, so this proof gives no type guarantee at the
branch target. Framed-only entries retain the full comparison.

The literal can move to the tag-miss path when the first two instructions
of the entry successor match the literal and comparison, the home is
dead on both outgoing edges, and no scheduled moves intervene. Live
homes include those needed for later frame reconstruction. Preserve both
before-PC records at the same offset in the absence of a literal store.
The helper receives the signed, tagged immediate in RDX. Otherwise emit
the ordinary literal definition and reload its home on a tag miss.

The verifier recognizes the exact 23-byte unary or 28-byte multi-argument
sequence. Both test and comparison must read the same supplied register.
The return register must also be supplied. All short branches target
the prologue. The arity must agree with the ordinary count check.
The prefix has no relocations, mapped calls, polls or resume points.
Managed stack walks still see only fully established frames at mapped
PCs. An asynchronous unwinder observing this prefix must use the
incoming stack pointer, with the return address at [RSP] and the
caller's RBP unchanged. The normal prologue rules begin after it.

### Frameless fixnum offsets on x86-64

A fixed unary body consisting of a fixnum literal in a separate home,
addition in either order or argument minus literal, and a single return
can use a 25-byte prefix. The signed tagged literal must fit 32 bits.
Check arity and the tag, copy RDI to RAX and use the accumulator form
of ADD or SUB. A successful return reuses RCX = 1 and clears carry.

The verifier checks the exact instructions, an even immediate and
all three branch destinations. All misses restart at the ordinary
prologue with RDI, RCX and the stack untouched. Overflow has changed
RAX, which carried the callable on entry. The three-operation shape
excludes any environment read. No observable action has taken place.
The framed path retains its normal recovery states and general arithmetic.
The same unwinding rules apply as for the comparison prefix.

### Guarded direct recursion on x86-64

For the automatic script driver, a named primary-value call is a
candidate if its slot denotes this definition, its dominant sampled
target matches the current definition and revision (at least 95% of
256 or more samples), and the call permits inlining. Require a fixed
arity matching the register prefix, with no stacked arguments. Exclude
OSR imports, cloned bodies, inline encoders and return barriers. Keep
the generic dispatch if argument setup could overwrite recovery inputs.

EGC1 relocation 28 loads the live callable from its normal slot. Compare
the entry field to the installed body start computed with RIP-relative
LEA. An equal entry admits a relative CALL with RAX still holding the
callable. The destination is byte zero unless the body starts with a
verified register-only return. In that case the caller has already
set ECX to the verified fixed argument count and the call targets byte
six, immediately after CMP/JNE. The identity check still uses byte
zero. The ordinary prologue, carry check, return map,
polls and result publication remain in force. A mismatch takes a cold
exit to T1 before dispatch. Both an in-place promotion and a replacement
binding are visible. Code and callable storage remain pinned throughout
this single-mutator window.

For a unary self call immediately after a guarded add or subtract, a
dead argument home can be bypassed. The producer must supply the same
SSA value, and the only intervening moves allowed are stores from
registers to other homes. Normally move RAX straight into RDI. On the miss
edge restore that argument from RDI before resizing the frame. The
normal path has no poll between the arithmetic and the call. The
object verifier checks both relative addresses, slot identity, arity,
call and carry sequence, and matching before and after-call states.
The native test rebinds the slot during a poll and checks the argument
received by the replacement and the number of exits.

An immediately preceding fixnum literal can supply a signed displacement
when it is the exact right-hand SSA operand, dies at the arithmetic
instruction, and no scheduled move intervenes. Require the verified
no-overflow proof and a register left operand. LEA cannot signal signed
overflow. Scale the offset by two for the fixnum tag, negate for SUB
and require a signed 32-bit displacement. Keep any remaining left tag
guard at its original operation and rematerialize the literal in the
guard's T1 recovery recipe. On success the fixed argument prefix emits
LEA into RDI after all intervening stores have read their registers.
At a subsequent entry mismatch the normal argument recovery from RDI
still applies. No call or safepoint separates these two recovery states.

### Assigned x86-64 frame exits

For unproven addition and subtraction the allocated CLI selects
guarded machine operations before live interval construction. As on
AArch64, check unproven tags before any destructive update and undo
aliased arithmetic only on overflow. Commute ADD when reusing the right
input. Use RAX for SUB when the destination aliases the right input.
R11 handles a spilled right input. Byte tests use REX to address SIL
and DIL correctly. A successful guard has no call clobbers. This is a
forced specialization policy for exercising recovery. The pressure
benchmarks continue to use their explicit non-speculative graphs.

The native pipeline tests force an exit by definition, revision, site
and phase. Before selected arithmetic, execute incoming splits first.
After a call, wait until the primary store or packet capture succeeds,
then exit before successor moves. A transfer bypasses the exit. Restore
live T1 homes with a parallel copy while the whole T2 frame is present.
Copy a ranged entry's raw argument count across the stack adjustment.
No safepoint, allocation or user call occurs in this interval. FP and
the caller's return address remain unchanged.

For a guarded x86-64 add or subtract with a local integer literal,
walk backwards from the use through copies and SSA edge arguments.
Every path must establish sufficient bounds by comparison with a
literal. Stop at unknown definitions, unsupported transfers, unproved
backedges or OSR imports. An interval inferred from a real comparison
only applies if the value passes its fixnum test. Keep it out of
unconditional type facts. The assignment verifier retraces the proof
for every omitted overflow branch. Keep the normal exit when only the
type remains uncertain. With both tags and the range proven, emit no
exit for the operation.

EGC1 relocation 18 selects the before key and 19 the after-call key.
For assigned x86-64 arithmetic the normal path falls through after
any remaining tests. The overflow target lies beyond the last resume
point. It undoes a destructive update, then joins tag failures at the home restores.
Neither repair nor restoration contains a relocation. For a standalone
exit the first relocation from that target must therefore identify the
before state of the operation containing the entire guard branch
(`JO` or a byte fixnum test followed by `JNE`).
Reject a different site, phase or a second overflow owner. Cloned
operations can instead jump to the original exit after their own
restores. Inlined operations use their logical frame descriptors.

The verifier checks the source PC against the operation and phase,
the adjustment sequence and its aligned displacement. The installer
checks the exact tagged extent against the T1 body, even when padding
would hide a mismatch. After-call publication must agree on primary
versus packet. Legacy relocation 4 still requires equal frames.

This path supports a synchronous top-frame exit with tagged values.
Both bodies remain resident in the same window. It uses the preview
counter marker in R11. It does not publish the general transition
descriptor or support asynchronous inspection during the copy,
unboxed materialization. Inline expansion uses a separate exit sequence.

### Reconstructing shared objects at an x86-64 guard

Consider a reader that returns a field of a nested object.

```lisp
(defun dig (box) (car (cdr (svref box 1))))
(defun package-values (x y)
  (let* ((child (cons x y))
         (pair (cons child child)))
    (dig (vector child pair))))
```

When the binding of DIG still matches its analyzed body, T2 can return
X directly. Redefining DIG to return BOX makes all three objects visible.
In particular, both halves of PAIR must be EQ to element zero of BOX.

The compiler's version 2 materialization recipe records tagged input
homes and a sequence of constructors and aliases in dependency order.
Each constructor defines a fresh home. Every copy reuses the existing
object. The compiler emits the recipe as native code on the failure
path, so the object format and the runtime stack walker stay unchanged.

On a miss, T2 restores the inputs to their mapped homes, builds CHILD,
then PAIR, then BOX. At each allocation poll, all completed objects are
already rooted. The next step reloads any references updated by GC.
The exit resumes T1 immediately before the original call to DIG.

This optimization requires an acyclic sequence of conses, copies and
simple vector literals or double-float construction ending in a proven
projection. The reader must reduce
to a tagged input through proven projections. Unknown effects, mutation,
out-of-bounds accesses and NOTINLINE decline the optimization. Explicit
OSR compilation can supply a resolver for the reader. The live worker
uses the retained revision-one Core. The owner checks each expected
callable against its original binding, seals the identity after the
native text and tracks the binding epoch. A live OSR target becomes
the entry for future calls only when the owner and dependency epochs
still match and the invocation had no deoptimizations. Published code
checks the current binding at each guarded use.

### Virtual double floats on x86-64

A WORDS-DOUBLE operation builds a boxed double from two unsigned
32-bit words. When a local DOUBLE-LOW or DOUBLE-HIGH operation or a
guarded reader extracts one of those words, T2 keeps the original
tagged words in assigned registers or spill slots. It checks both
words for a fixnum tag and range before returning the requested half.
The fast path does no floating-point conversion or heap allocation.

On a failed check the cold recipe uses the ordinary constructor and
its error path. A changed reader can observe a real double with the
original sign and NaN payload. Two references to one virtual double
reuse one reconstructed object.

### Double arithmetic and multiple values on x86-64

For a fixed-arity function, T2 can lower a pure prefix of up to seven
Core additions, subtractions, rational products or rational divisions
to scalar SSE2. Named calls such as a redefinable `*` stay calls.
For example, in

```lisp
(defun combine (x y)
  (let ((z (+ x y)))
    (values (+ z x) z z)))
```

the second addition reads the first result directly from an XMM
register. Each operation rounds separately. A failed type check or
enabled floating-point trap runs the original prefix with
its original failure handlers. Recovery occurs before any visible
effect. Neither calls nor packet operations are replayed.

A short straight-line suffix (up to 16 operations) can keep an
unobserved double live as two tagged fixnums across a call, a GC poll
or a multiple-value bind. Word projections read those fixnums directly.
An ordinary Lisp argument or return value still needs a box. The first
such use creates it and later aliases copy it. COMBINE returns three
values in two boxes. No raw bits appear in a GC map or change the ABI.

A resident helper can keep a double across a leading IF with one
arithmetic operation per arm, a shared arithmetic use and a direct
return. For example,

```lisp
(defun either-add (flag x y)
  (+ (if flag (+ x y) (- x y)) y))
```

T1 samples operand tags at the first shared ADD or SUB. T2 needs at
least 32 samples with at least 95% heap pairs to try the double path.
This local fallback can qualify before the 256th sample. Two heap tags
also match bignums, so the emitted code checks the actual double layouts.
The two arms write the same XMM register. Only the selected arm executes.
Identical operands can be loaded before the branch. For different inputs
the emitter keeps only layout checks and scratch-register contents valid
on both edges. A miss or hardware trap restores the floating-point state
and runs the original pure prefix. The integer-only case retains normal
T2 selection. [Benchmark and controls](../../bench/arithmetic/README.md).

The resident worker also samples the first ADD or SUB of a short body
that only copies, adds, subtracts, multiplies or divides its arguments
before it returns, such as `(+ (* x x) y)`. The implicit BLOCK landing
of a DEFUN stays in the original body when nothing jumps to it. With
at least 32 samples and 95% heap pairs, the same pure prefix keeps
each intermediate in an XMM register and boxes only the result.

For these sampled straight-line leaves the worker uses the installed
T1 body for fallback. The first T2 operation keeps the original entry
operation ID. On a tag or layout miss or a floating-point trap, T2
restores MXCSR, records the failed double assumption at the sampled
site, restores the T1 frame size and resumes before that first
operation. The arguments are still in their original homes. No
result has been boxed. Inlined calls, branches and longer suffixes
retain their local fallback. See the [polygon coverage measurements](../../bench/apps/polygon.md).

A counted DOTIMES loop with one argument accumulator, an invariant
argument operand and a single arithmetic update uses the same 256-step
chunks as vector reductions. For example,

```lisp
(defun repeat-add (n x y)
  (declare (type fixnum n) (type double-float x y))
  (dotimes (i n x) (incf x y)))
```

The resident worker keeps the entry checks and recognizes both a
direct assignment and the extra copy that INCF can introduce.
The first chunk checks for a positive fixnum bound and two boxed
doubles. XMM0 holds the accumulator and XMM1 the unchanged operand.
At a poll, two tagged words preserve the sum. The next chunk loads the
operand from its GC-updated home. The tagged index distinguishes
initial entry from a partial sum. A miss at index zero runs the original
loop on the original objects, preserving zero-trip identity. Later
misses materialize the accumulated double and resume the checked loop
at the failing index. This path does not add OSR entries.

### Sharing binding checks within a group on x86-64

In the single-mutator window, a successful binding check can cover
later copies of the same call site until another operation could
change the binding. After instruction selection, `redundant-binding-guards`
walks grouped Core in execution order. Only native moves, literals,
proven integer operations, direct vector reads and guarded operations
whose misses exit T2 carry the proof forward. Labels, polls, calls,
generic array templates and unknown operations clear it. Scheduling
that allows another mutator to rebind a function between these
instructions would require a new invalidation protocol.

For a group of four, the three cloned iterations share the first check.
The original iteration can also be entered directly for a short tail
and keeps its own check. Each arithmetic operation retains its type and
overflow checks and its own recovery state. The native grouped test
counts the emitted binding comparisons and exercises redefinition,
moving collection, short tails and recovery at each position.

### Forced inline recovery on x86-64

`compile-inline-path` takes an explicit chain of fixed-arity Core
bodies. Each body passes independent SSA checks before the
compiler combines their homes. A named call compares the current slot
with the observed callable before passing arguments. A mismatch resumes
T1 before that call. A multiple-value caller reserves its result packet
after the guard and before the child starts, just as T1 does.

On a failed arithmetic guard, parallel moves restore tagged homes and
the exit copies them into preallocated execution scratch. Spill offsets
still use the full physical frame. The copy ends at the last tagged
home of the innermost active function, so a binding miss before a call
skips the space reserved for that callee and its descendants. Relocation 22
returns to the original parent's indirect CALL with a temporary entry
point for the next frame. This pushes a real mapped return PC so the
existing T1 result consumer and transfer branch run unchanged. The last
stub uses relocation 23 to resume before the failing operation. The
installer checks the chain, pinned body revisions, frame sizes, arities
and packet consumers. No collection or scheduling is allowed until all
frames are in place.

The native tests force three frames and change each named callee
independently. This single-mutator experiment excludes local dynamic
records and uses explicitly selected sites. Profile-driven selection
and general control flow remain separate work under eg2-dik.7.

The optional `:return-barriers` mode adds EGC1 relocation 20 at each
normal after-call and after-poll continuation and at labels reached
by local unwind dispatch. Its R11 load checks one aligned writable
invalidation word per installed version. The loader checks coverage,
operation, phase, placement and the branch over the corresponding exit.
For a local catch, GO or cleanup, the unwinder first installs the
destination's dynamic state and packet. A revoked frame then resumes
at the corresponding T1 label, preserving both and consuming the
transfer only once. AArch64 also guards those labels and keeps the OSR
import address at the start of the guard when a loop header shares one.
A transfer to an outer frame continues unwinding. Forwarding has no
normal continuation.

Phase 2 labels the instruction after the poll status check. EGC1
relocation 21 resumes there. The loader requires a mapped return PC
eight bytes before that landing and verifies the test and transfer
branch. Explicit polls publish register roots as described above.
The CONS slow path retains every live name in its canonical tagged
home, with any moved references rewritten by the collector. The fast allocation path does not poll.
On a slow allocation T1 resumes by reloading the allocation cursor,
limit and operands. Repeating the poll could collect a second time.
The native probes check the number of nursery survivors and new pairs
in a branch that skips all subsequent named calls.

The single-mutator window indexes these versions by their referenced
linkage slots. A changed binding marks dependent versions, redirects
future entries to their own T1 bodies and then publishes the new
callable. Restoring an old binding cannot reactivate revoked code.
The walker uses immutable text addresses even after redirection.
`invoke_rebinding` exercises this same publication path after a
successful collection at a chosen body's first mapped poll.
The native tests cover two suspended callers, 130 packet values,
exceptional return and unrelated binding changes. No dependency
assumptions are elided in the CLI. These probes do not implement
concurrent rendezvous or reclaim old versions.

### Preview register allocator

The split allocator (compiler/regalloc.lisp) computed live-in sets to a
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

The first x86-64 selector (compiler/x64.lisp) reserves RAX for results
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

### Value numbering for assigned x86-64 arithmetic and vector reads

Before assigning registers, T2 gives each tagged SSA input a value
number. Copies inherit the number of their source. A proven fixnum
operation or an exiting ADD or SUB guard establishes a result number
on success. ADD and LOGAND use unordered operand numbers. SUB keeps
the original order. Generic arithmetic can return a float or bignum
from a helper and supplies no such proof.

An equal expression in a sibling branch can have the same number.
Reuse requires a name already available in this block, either a
reaching block parameter or an earlier result. SSA dominance and
the original edge arguments provide that evidence. A phi starts
with its own number. Replacing the operation with a machine copy
keeps its result home and original recovery snapshot. If the inputs
are now needed only for recovery, the allocator can retain their
incoming registers on a single edge when those registers are free.

For a checked SVREF leaf the key includes the vector, index and a
number representing the current memory state. A join inherits a
number only if every incoming edge has the same known number. An
unvisited backedge starts a new state. Any store can alias the vector.
Calls, polls, stores and unknown effects all start new states. A read
on just one branch cannot supply the result at the join. The first
read still checks the vector and index unless independently proven safe.

This pass skips OSR and grouped graphs. It does not reuse other memory
reads, assume two calls return the same object, or extend a dead
result through intervening blocks. An intervening call can preserve
a proven fixnum expression if its inputs and result still reach
the use. See the repeated sum in [the benchmarks](../../bench/arithmetic/README.md).

### Dead results before register allocation

Assigned x86-64 T2 walks each block backward after value numbering.
Outgoing edge arguments and recovery snapshots count as uses, even
when the normal continuation never reads a value. The sweep drops
unused copies, literal materializations and proven integer operations.
A dead operation keeps its site number so emission and recovery agree,
but requests no registers, inputs or destination. Dropping the last
use can remove an entire chain of copies.

CAR, CDR and SVREF must still reject bad inputs. Their leaf operations
retain the checks and omit the final field load and result store.
If a vector guard has already moved to entry and the loop proves the
bounds, no per-iteration load remains. The pass keeps generic arithmetic,
overflow guards, calls, multiple-value effects and heap writes. It
skips grouped and OSR graphs, and does not prune edge parameters.

An indexed SETF has two observable roles. It changes the array and
returns the assigned value. When nothing consumes that return, T2
still checks the owner, index and element, performs the mutation and
runs the required GC barrier. It skips reloading the value and writing
it to the expression's destination slot. The same rule applies when
a previous SVREF already proved a constant subscript was valid.
An outgoing argument or recovery use keeps the destination live.

In `(dotimes (i n v) (setf (svref v i) value))` the x86-64 worker
body shrank from 583 to 569 bytes. The indexed heap write remained.
Two seven-byte MOV instructions between the write and the next loop
iteration disappeared. In `(incf sum (setf (svref v i) i))` the sum
still consumes the returned value.

For example, in a plain worker-enabled session run the following
function until its tier reaches 2.

```lisp
(defun walk (n x)
  (dotimes (i n x)
    (let* ((a x) (b a) (c b))
      (declare (ignore c))
      (incf x i))))
(walk 20000 0)
```

Compared to c34fe535, the installed body shrank from 396 to 383
bytes. The loop no longer emitted `mov %rsi,%rdx` followed by
`mov %rdx,-0x40(%rbp)`. Its type and overflow checks remained.
This is a code-size observation only.

### Checked arithmetic calls on x86-64

A dominant named call can inline a single multiplication that returns
one value. The leaf may use arguments, constants, copies and supported
integer declarations. T1 also samples a direct call inside an array
loop even if the whole caller cannot be flattened. The worker replaces
only that call with a private `:word-inline` operation and retains the
other operand samples at their original sites. NOTINLINE still applies.

For callers that cannot be flattened, the same path can inline a
two-argument helper that returns the sum of its arguments. The binding
guard and fixnum checks precede a tagged ADD in a scratch register.
Overflow resumes the original call with both inputs intact, including
any value already read from a mutable array. Flattenable callers keep
their existing inlining and double-float specialization choices.

When setup or error handling introduces other calls, T1 can sample a
unary call that supplies an array index inside the loop. A bounded
integer leaf can compute the sum of a right shift and a masked low
part, then subtract a positive constant if the sum meets or exceeds
it. The worker checks both return paths and the declaration bounds.
The sum fits in a fixnum. A conditional move selects the original sum
if the subtraction borrowed. The live binding and argument guards
still precede the calculation.

The code tests the binding and any unproven argument types or ranges.
Multiplication by a signed 32-bit constant uses IMUL on a tagged value.
For two variable operands, untag one copy before IMUL. In both cases
the signed overflow flag tests whether the tagged result fits. Check
it before writing the destination. Any failed guard restores the caller
at the original CALL. T1 performs the lookup and handles bignums, mixed
numbers and conditions with the original arguments.

The existing low-bit arithmetic path still permits wrapping intermediates
under a final nonnegative mask. Only that path may truncate a multiplier
to the bits observed by the mask. Both paths prove a fixnum result on
success. The assignment verifier checks uses of this fact. See the
[image comparison](../../bench/apps/frame-error.md) for measurements.

### Reusing successful arithmetic guards in assigned T2

After instruction selection and entry guard placement, [live.lisp](../../compiler/live.lisp)
computes which SSA values must be fixnums at each block entry. A
successful guarded addition or subtraction establishes both input
types and the result type. A generic operation can return a ratio, so
its success provides no such evidence. Copies preserve known facts.
Reusing a frame slot for a new definition gives it a new identity.

An x86-64 promoted helper or forced assigned function can check an
unchanged counted-loop limit at ordinary fixed-arity entry. Follow
copies of the limit to an original argument. A phi, OSR entry or
synthetic kernel cannot supply this proof. Any miss resumes T1 before
the first operation. A negative bignum takes zero trips. A fractional
DOTIMES count signals TYPE-ERROR with the original datum and expected
type INTEGER. The direct LOOP FOR ... BELOW form uses the ordinary
real comparison when the bound is not known to be an integer. For
example, a bound of 1.5 admits both 0 and 1. An unprofiled limit
alone does not enable speculation on unrelated arithmetic.

For up to six register arguments, a live helper with only fixnum entry
checks tests the incoming registers before shuffling them. Its cold
branch fills any deferred argument and local homes before recording
the miss. This preserves the usual call-result registers, sparse root
maps and loop rotation on the successful path.

Map outgoing arguments to the successor's parameters before taking
the intersection at a join. Iterate until backedges stop changing
the result. An unseen predecessor is distinct from a reachable path
with no facts. Exceptional entries and every T1 OSR import start with
no fixnum assumptions. Only then set the bits for redundant tests.

[The assignment verifier](../../compiler/assign.lisp) treats each block's
input facts as a claim. It checks the entry guards, replays the checks
still present, and requires every edge to supply every claimed fact.
This also checks cyclic claims against the edges that enter the cycle.
Keep the overflow branch and the original pre-operation recovery recipe
even if both input tag tests disappear.

The [native chain test](../../runtime/tests/templates.rs) compares installed
versions of two successive additions using identical profile feedback
and placement. On Linux x86-64 the second addition went from 15 to 11
decoded instructions when both tag tests were removed. The test forces
a ratio on entry and an overflow at the second addition separately.
These counts include the recovery sequence and do not measure elapsed time.

### Speculative loop facts

The [flow pass](../../compiler/facts.lisp) propagates inclusive fixnum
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

### General T2 loop alignment

The machine layout pass keys padding requests by the stable label IDs
of innermost natural loops. The x86-64 stack path assumes a cache-line
aligned entry by default. For individually sealed helpers and T2 bodies,
the loader spreads entries across cache sets in 64-byte increments,
using only space left over from page rounding. Live linking includes
the inline guard data when computing that space. PC maps and OSR
landings are relative to the actual entry. The explicit placement API
still honors its supplied offset, including zero. An experiment with
a different alignment must supply the entry offset when planning
layout. If the first operation after the header label
is a poll, allow up to seven bytes of padding so its eight-byte compare
can fit on one cache line. This is a layout heuristic. Inserted moves
can still change the compare's position. Other natural headers retain
a one-byte budget. Emit padding before binding the label and
recording the resume PC. Passing a NIL layout disables padding per job.
The register preview accepts the same plan as a measurement control.
Its default remains unchanged during migration. The
[placement experiments](../../bench/calls/README.md#loop-header-alignment)
compare both callers with both tiers of callee.

### Counted loop layout

The assigned x86-64 backend can move a single unconditional backedge
to loop entry after register assignment. The entry jump skips the body
and reaches the original poll and test, so zero trips still work. For
a signed DOTIMES exit the inverted JL targets the body just before its
scheduled moves. The final jump retains the original exit target, which
may save the result in a stack home. Outlined equality exits instead
reuse the existing body label and invert JE to JNE. Neither form copies
a poll, moves its stack map to another instruction, or changes the SSA
graph. Keep the original layout for a redirected latch, incompatible
scheduled moves, or OSR entry code.

An ordered real comparison can use the same layout once T2 has
assigned a signed comparison and proved both fixnum tags. Move
the original poll, optional index copy and test together. The
initial jump skips the body. The backward JL enters the body
on success, and the exit jumps to its original target, including
any edge moves. TAGBODY may leave an unreachable BIND-VALUES
after the latch. Neither path falls through to it. An unproved
comparison keeps the generic real-number helper and original
control flow.

When the rotated body starts at most 126 bytes before the conditional
branch, encode the displacement from the end of the two-byte Jcc
directly. Both addresses move together at installation. Larger bodies
keep the six-byte Jcc and local rel32 fixup. This choice only applies
to the already bound targets of inverted loop tests.

The preview x86-64 selector rotates a single straight-line loop ending at its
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
trip test. The [paired experiments](../../bench/arithmetic/README.md)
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

## Binding multiple results in assigned x86-64 code

Keep results in the return registers and scratch through an adjacent
BIND-VALUES when neither side of the edge schedules moves. Exclude
inline expansion, forced exits and bind sites with a separate exit.
For a revocable call, every recovery value must already be in its T1
home. This makes invalidation a frame adjustment and a jump directly
to the T1 binder. See the kind 32 contract in [the ABI](abi.md).
Other calls use the saved packet so reconstruction can use scratch.

Run `cargo test --release --test templates bind_throughput -- --ignored --nocapture`
on Linux x86-64. Both tiers call one T1 producer in a two-million-step
loop and check all three results. A label separates call and bind for
the packet control. On one CPU pinned with taskset, discarding round
zero and rotating order for 16 rounds, median ns per iteration fell
from 5.34 to 1.37 in T1 and 5.29 to 1.47 in T2. The paired T2 speedup
ranged from 2.00x to 3.95x. This isolates the non-revocable loop at one
code placement. It does not measure application speed or promotion.

### Packed double arrays and x86-64 reductions

A rank-one double-float array stores a header, a tagged length and one
raw binary64 word per element. Layout 14 is a GC leaf. Tag version 5
moves the first ordinary instance layout to 15. Rebuild old images and
FASLs. AREF boxes the word for general Lisp use and SETF checks for a
double before writing its payload. Displaced vectors share this storage.

The x86-64 T2 compiler recognizes a counted reduction initialized with
a double constant and adding or subtracting either one array element
or the product of two elements. A resident DEFUN can retain the
implicit BLOCK landing after RETURN. Accept that exact suffix only
if no earlier instruction mentions the landing label. Keep the original
checked loop and landing for recovery. For example,

```lisp
(defun dot (a b)
  (declare (type (simple-array double-float (*)) a b))
  (let ((sum 0d0))
    (dotimes (i (length a) sum)
      (incf sum (* (aref a i) (aref b i))))))
```

Each chunk checks the input storage layouts and lengths, then runs
up to 256 elements between polls. T2 sets the execution's trap mask
once per chunk. The inner loop is MOVSD, MULSD, ADDSD, ADD, CMP, JB.
MULSD and ADDSD round separately. A one-input sum or difference
uses ADDSD or SUBSD with a memory operand directly. No extra multiply
is introduced. A fault leaves the destination
unchanged, so XMM0 still holds the previous sum and RDX the failing
index for either instruction. The recovery exit restores MXCSR and
runs the original checked loop from that index. It takes the same exit
before the first step when hardware traps are unavailable. GC sees
tagged halves and the index at chunk boundaries.
The successful path allocates only the boxed return value.
A DOTIMES without a result form, followed by a read of the
accumulator, stores NIL in a dead home before the return. The
recognizer accepts that store and keeps it on the slow path.

### Scalar double accumulators and named calls on x86-64

A counted loop can update a double accumulator on either side of a
binary operation. For `(setq x (- y x))`, T2 subtracts XMM0 from a copy
of the invariant Y and updates XMM0 only after the instruction succeeds.
The original operand order is visible if the subtraction traps.

When both operands refer to the accumulator, as in `(setq x (* x x))`,
the instruction reads XMM0 twice. After each poll the next chunk uses
the restored accumulator for both operands. If an operation traps,
the original loop resumes with the same boxed value in both positions.

For a loop such as the following, the resident compiler samples the
two argument tags at the call as well as the resolved callable.

```lisp
(defun sum-step (x y) (+ x y))
(defun sum-loop (n x y)
  (dotimes (i n x) (setq x (sum-step x y))))
```

With at least 32 samples and 95% agreement for each observation, the
worker can inline a fixed binary helper whose only operation adds or
subtracts its arguments and returns the result. NOTINLINE excludes the
call. The generated loop checks the actual double layouts at entry and
the current function binding on every iteration. A changed binding or
a trapped operation resumes the original loop at the failing index.
The completed prefix is boxed once when needed. Zero trips preserve
the original object and skip the call entirely.

Binary `*` and `/` in an accumulator loop use the same argument
sampling and recovery path. For these calls the owner compares the
actual imported function with the registered library function. Only
the operation and local slot number travel to the worker. The linker
checks the original definition and binds the guard to its live cell.
This also works in the default image without the library's Core.
NOTINLINE, unrelated functions and unsupported operand layouts keep
the ordinary call. For `(setq x (/ y x))`, a zero divisor or other
enabled trap leaves XMM0 unchanged for the original division, with Y
as the numerator. Exact rational division stays in the library.

A guarded binary call may feed an addition or subtraction before the
accumulator is stored. For example, the following loop rounds the
product before adding the offset.

```lisp
(defun affine (n x scale offset)
  (dotimes (i n x) (setq x (+ (* x scale) offset))))
```

For an invariant double offset, each chunk loads the argument into
XMM2. In `(setq x (+ (* x scale) x))`, the offset changes on every
iteration. ADDSD reads it directly from XMM0, which holds the previous
accumulator even on the first trip after a poll. Separate MULSD and
ADDSD instructions compute the next value in XMM3. Only then does
the loop replace XMM0. If ADDSD traps, the original iteration starts
from the old accumulator and recomputes the product so the condition
reports the correct operands.

### Adding and subtracting double vectors with SSE2

The x86-64 worker can process two consecutive indices together when
a counted loop reads two elements at the current index, adds or
subtracts them and stores the result at that same index.

```lisp
(defun add-array (out a b n)
  (dotimes (i n out)
    (setf (aref out i) (+ (aref a i) (aref b i)))))
```

Operand samples select the candidate. Each chunk checks that all
three arrays are simple double vectors with at least N elements.
Two such vectors either have separate storage or are the same object.
Both MOVUPD loads precede the store, so OUT may be either input.
Displaced arrays use the original scalar loop, where a write can
affect the next read.

The worker uses SSE2, part of the x86-64 baseline. Each chunk runs
at most 128 pairs under the caller's floating-point trap policy.
ADDPD or SUBPD completes before the store and index advance. On a
trap the scalar loop resumes at the first element of that pair.
If only the second lane faults, Lisp stores the first result before
signaling the condition. Earlier pairs are never repeated. Scalar
execution also handles an odd final element, short vectors, and
hosts where the runtime cannot establish hardware trap recovery.

The same loop also accepts a product of a double argument and the
first element, as in AXPY.

```lisp
(defun axpy (alpha x y)
  (declare (type (simple-array double-float (*)) x y))
  (dotimes (i (length x)) (setf (aref y i) (+ (* alpha (aref x i)) (aref y i))))
  y)
```

The bound can be the LENGTH of a declared argument vector. The chunk
checks that ALPHA is a boxed double and broadcasts it to both lanes.
MULPD rounds the products before a separate ADDPD or SUBPD, and the
factors keep their source order. Every element read and operation in
the body must feed the stored value. Otherwise the packed loop could
skip a read or step that signals.

### Double-vector loops on AArch64

The resident T1 compiler shares the Core checks for double-vector maps
and reductions with x86-64. AArch64 handles up to 256 elements between
polls. Each chunk checks the tagged bound, vector layouts, lengths and
optional double scale before accessing the data. Plain vectors can
alias. Both loads precede each store. A displaced array takes the
original scalar loop.

The emitter keeps the running sum in D0, computes a tentative result
in D4 and checks FPSR before updating D0 or writing the destination.
Separate FMUL and FADD or FSUB instructions preserve rounding and
operand order. The runtime masks hardware traps on Lisp entry. An
invalid operation, division by zero, overflow or underflow returns to
the original loop at the first uncommitted index, where Lisp applies
its trap policy. The chunk restores the incoming FPSR. Only the tagged
index and the two tagged halves of a reduction result need to survive
a poll.

Run `python3 tests/asdf/double-chunks.py` on the bundled executable.
It checks allocation over 4,097 elements, overflow after crossing a
chunk boundary, and aliased inputs and output.

### Summing octets with SSE2

The resident x86-64 worker recognizes a counted loop that returns
the sum of successive array elements. For example, the following
function can run the same compiled body on octets and other numbers.

```lisp
(defun byte-sum (a)
  (let ((s 0))
    (dotimes (i (length a) s)
      (incf s (aref a i)))))
```

The resident T1 compiler and the T2 worker can both emit this loop.
It must advance by one, with no stores or other effects, and only the
sum can escape. Each chunk checks for a simple octet vector and fixnum
operands, checks the bounds and reserves room for 256 additions of 255.
All prefix sums then fit because octets are nonnegative.

That proof also covers a full FIXNUM assertion on the running sum.
The initial assignment and scalar loop retain their declaration checks.
If a chunk might overflow, the scalar loop reports the first invalid
sum at the original assignment. A narrower declaration such as
`(integer 0 255)` still requires the scalar loop. Two bytes of value
255 already exceed that range.

SSE2 is part of the x86-64 baseline. MOVDQU loads 16 bytes, PSADBW
against zero sums two groups of eight and PADDQ accumulates both
lanes. The loop combines them and saves the tagged sum and next index
before polling. Each chunk covers at most 256 bytes. The original
scalar loop handles short tails and guard failures, starting at the
first unread element. No interior address crosses a poll.

### Comparing bounded octet ranges with SSE2

The x86-64 worker can recognize a loop that counts matching bytes at
two positions in the same vector. Both reads must have octet layout
evidence. The compiler traces one iteration through copies, tests and
jumps. It checks that the indices and count advance by one and that
each exit returns the count. The exits are a mismatch, a constant
limit of at most 512 bytes and a stop position for the first index.

The entry probe checks for a pending poll, verifies the actual vector
and checks the declared index intervals. Both ranges must fit without
wrap, including all 16 bytes of the last load and the scalar read at
the limit. If any check fails, ordinary entry still has the original
arguments. The scalar loop keeps its usual T1 resume points.

MOVDQU loads the two ranges. PCMPEQB and PMOVMSKB give one equality
bit per byte. Inverting those bits and finding the first set bit gives
the first mismatch. The result is capped by the limit and the distance
to the stop position. A stop behind the first index cannot be reached
without wrapping.

### Operand profiles for named x86-64 vector loops

For a named helper containing a jump, T1 samples the layout at each
AREF and can sample ADD or SUB immediately following SVREF or AREF
when it consumes the element. Other arithmetic still
uses the ordinary heat-only policy. In particular, a DOTIMES index
increment needs no operand samples. The bounds proof works even when
the vector contains a mixture of numbers.

For live definitions this requires background or adaptive promotion.
File compilation includes probes independently of the builder's mode.
Loading the FASL preserves them even if structure relocation requires
fresh code. A T1-only consumer of such a file still pays for probes.

Each helper site samples at the usual randomized spacing for its first
16,384 visits per profile epoch. Even a 47-visit gap leaves more than
256 samples in a full window. The gate then skips the counter write and
sampling call. This bounds writes, not the number of checks. Early
observations may become stale if the input changes, so mispredictions
must still recover through T1. Linked code retains continuous sampling.

At promotion the mutator copies six fields per helper site from
the helper's code arena and revision. The first field identifies the
Core operation and the third counts all samples. For arithmetic the
second, fourth and fifth fields count fixnum pairs, mixed fixnum and
single-float pairs in either order, and pairs with two heap tags.
The sixth field is zero. For array operations the same four counts
describe plain octet vectors, simple vectors, packed unsigned 16-bit
vectors and full-width strings.

Only AREF uses the string observation. With at least 256 samples and
95% agreement, x86-64 T2 checks the heap tag, layout and subscript
before loading a 32-bit character. A miss resumes at the original
AREF in T1, including on a compact string or displaced array. The
first retry suppresses only the failed layout at an array site.
Fresh samples can qualify another layout. A second retry suppresses
all four.
Linked bodies still use the first three fields for arithmetic.
The worker reconstructs a Lisp vector in its own heap.
It discards observations if double reduction lowering replaces the
Core body. With at least 256 samples and at least 95% fixnum pairs,
the shared selector can choose guarded arithmetic. A profile alone
never proves an operand type.

T1 also samples addition, subtraction and multiplication in lifted
local loops. In named loops T1 samples a product when the preceding
instruction supplies a signed 32-bit constant as its right operand.
On x86-64 a qualifying product with a signed 32-bit
literal on the right can multiply the tagged left operand directly
by the untagged constant. T2 checks the tag unless already proven
and checks signed overflow before writing the destination. Either
failure resumes in T1 at the multiplication with the original operands.
Earlier effects in the iteration stay committed. After repeated exits
the retry can keep this site generic and handle bignums in T2.

The same threshold selects a guarded AREF for plain octet vectors.
For a local guard, check
the heap tag, exact octet layout and unsigned bounds. Check the
index tag unless the SSA facts already prove it. A miss reconstructs
the frame before AREF and continues in T1. The only result reaching
the next T2 instruction is therefore in 0 through 255. This lets
the compiler remove the element tag check and prove that adding one
cannot overflow. For a running sum, retain overflow recovery unless
the entire accumulator range is proved. Descriptors, including those
with fill pointers, still use the original physical AREF semantics.

For a packed unsigned 16-bit vector the same guard proves that the
loaded element is a fixnum in [0, 65535]. On x86-64 the tagged index
is already a byte offset. A store checks the new value before writing
unless the SSA range is contained in [0, 65535]. A bounded index and
an entry layout and length check can then remove all local tests.
A failed guard resumes before the store with the original value.

For a forward copy between two sampled octet vectors, the x86-64
compiler traces the first and subsequent trips from poll to poll.
It requires two unit-stride fixnum indices, invariant limits, a single
byte read and write, and an exact account of every live value at the
backedge. The first trip uses the initial source index. Each later
trip increments it before reading.

The fast path checks both array layouts and ranges before touching
either payload. It copies bytes in increasing order, so overlapping
ranges can read bytes written earlier in the same copy. A pending
poll or a completed copy restores tagged indices and the first-trip
flag before rejoining the original poll. A failed precondition takes
the original scalar loop, preserving partial writes, error order and
the individual T1 recovery sites. A guarded store with an unused
result still performs the mutation and any required GC barriers.

For a masked index such as `(aref v (logand i 8191))`, a dominant
simple-vector profile also selects a guard. A successful LOGAND with
a nonnegative literal mask M produces an index in [0, M], including
when the other input is negative or a bignum. Require the tagged
minimum length M+1 to fit a signed 32-bit immediate. When the owner
traces to a fixed argument, check its exact layout and minimum length
at entry. This applies to all three sampled layouts. Reads continue to use
the current owner after polls and fetch the current element on every
iteration. A simple-vector element has no implied type. Keep arithmetic
guards and overflow recovery. A miss resumes T1 before the first
operation, so a short array can still complete a short loop.

A simple vector or packed 16-bit vector computed locally can be checked
on the fallthrough into a loop. The same SSA value must dominate the
preheader and be available in the loop poll's recovery frame. A live
copy suffices when both names trace through pure copies to the same
SSA definition. Stop at phis and use the live copy's location. Each
read needs a nonnegative index interval or a bounded induction. For
example, if `i` is in [0, 255], reads at `2*i` and `2*i+1` share a
single check for at least 512 elements. A miss counts against the
read requiring the largest length. A simple vector can contain any
value. A packed word load produces an integer in [0, 65535].

On x86-64 the tagged index already includes the two-byte element
stride. A proven shift by one, two or three can become the address
scale. A constant offset can join the header displacement if the sum
fits a signed byte. Keep the original intervals for the length guard.
Carry the unscaled index through the assigned copies only when all
uses of the changed values are covered loads or intermediate address
calculations. Stop at a poll, a possible exit or a control-flow join.
A live recovery home also requires the original value.

A separate octet array can use the same loop entry. When a trip counter
starts at zero and both it and the subscript advance by one on the sole
backedge, the initial subscript and trip limit bound the entire slice.
The continuing edge of the ordered test must dominate the read and the
backedge. Check the layout, both nonnegative fixnums and the unsigned
sum against the array length. Reload the current owner after collection.
Only the backedge can skip these guards. A miss resumes T1 before the
loop poll, so even an empty loop retains its original behavior.

Within the continuing branch, the updated subscript lies between one
and the exclusive slice endpoint, inclusive. For a range test on that
exact SSA value, T2 can check the endpoint against the declared upper
bound at loop entry if the lower bound admits one. The array length
alone cannot justify removing the test. The last byte may be in bounds
even when the increment after it violates the declaration.

On x86-64, a loop with both guards can batch a reflected table update
when its two 16-bit results implement the following 32-bit recurrence.

```
key = (state & 255) XOR octet
state = (state >> 8) XOR table[key]
```

T2 traces a successful trip from poll to poll. It requires adjacent
high and low table entries, unit increments for both indices and no
other live changes. Every range test on the path must follow from the
checked inputs, intermediate widths or guarded endpoint. An extra
effect, a different shift or another live copy of a modified register
prevents batching.

INSTALL-CODE mode 8 checks that the mapped value of zero is zero and
that adding each basis bit by XOR distributes over the previous span.
For a linear map the portable path derives eight slices in 8 KiB of
stack storage from the current array. This permits eight independent
table lookups per step.

On x86-64 with PCLMULQDQ, the helper first tests whether those eight
basis entries follow a reflected CRC recurrence. It uses entry 128 as
the feedback polynomial and verifies each successive bit step. If they
match, the helper derives the folding multipliers from the table and
processes four independent 16-byte blocks per iteration. It combines
the four lanes in byte order and finishes with the original table
for the last block and any partial block. Other linear maps still use
the portable path. Neither path assumes a particular polynomial or
function binding.

After each bounded block, generated code restores the tagged halves,
subscript and counter before checking for a poll request. A pending
poll or helper rejection enters the original loop at the first unread
byte. The usual guard exits and T1 recovery remain available.

In loops that also write simple vectors, each guarded argument has
its own layout check and miss site. Reads and writes can share the
largest required length for a wrapped induction or a bounded inline
integer helper. For example, if a nonnegative sum is at most S and
the helper subtracts L once for sums at least L, the result is at most
max(L−1, S−L). When S is below L, keep S. The helper's input guard
must succeed before that index reaches the access. An unbounded store
still checks its subscript and preserves all three operands for a T1
retry. A different owner needs its own layout evidence.

The store computes the slot address once and uses it through the
write without an intervening poll. It checks the old value for the
deletion barrier even when the new value is a proven fixnum. That
proof allows T2 to omit the card mark for the incoming value.

For an ordinary fixed-arity x86-64 helper, T2 can move the byte guard
to function entry. The owner must trace through copies to an argument.
For an ordered exit the index may start at a nonnegative literal and
advance by any positive literal step on the only backedge. Both literals
are capped at 2^30 − 1. Even adding the step to the last possible
physical vector index fits a fixnum. The loop may overshoot its limit
because the next comparison runs before another access. For an equality
exit require a zero start and unit step. The same induction proof applies
to SVREF under its simple-vector guard, even when generic LENGTH loses
the index tag fact at a join. It never proves the accumulator's type.

Select the bounded increment before propagating fixnum facts. A
`(declare (fixnum i))` assertion on the new index can then reuse the
result type of the selected ADD. A narrower declaration still needs
its range check because the last increment may overshoot the bound.

If the ordered test reads a same-block copy of the index, compare
the source directly. The pre-branch snapshot can still name both
T1 slots. Keep both destinations and read the current physical
location of the same SSA value for each. Only prune the temporary
when no other instruction, edge or snapshot needs it. The allocator
verifier checks the copy chain and both reconstructed homes.

When no register can hold a counted loop's invariant limit throughout
its live range, the x86-64 allocator can leave it in its tagged home
across blocks where the home is exclusive. A comparison of two proven
fixnums can read a nearby frame slot directly. This avoids shuffling
the bound through a series of temporary registers.

On x86-64 a real comparison whose operands are both proven fixnums
can also forward the left operand and compare against a tagged literal.
The allocator keeps the literal's defining site for recovery and
requires every use to support rematerialization. The tagged bound
must fit a signed 32-bit immediate. A returning real helper still
needs two registers. A conditional can bypass a jump to the exit
only if the skipped label and jump have no scheduled moves.

When every input to LOGAND, LOGIOR or LOGXOR is a fixnum, the
result fits too. The same holds for a fixnum shifted right by a
known nonnegative count. T2 can write into the assigned result
register when that leaves the right operand intact and omit the
numeric helper stub. A mask that only proves the result fits
does not authorize skipping the input check.

The continuing arm of the loop test must dominate the read and the
latch. T2 accepts an exit on greater-than-or-equal or equality, with
either operand order for equality. The compiler accepts two limits.

* For the length of the same vector, the exact plain layout makes the
  length immutable. No minimum length is needed.
* For a positive constant limit, entry checks that the tagged length
  covers the whole loop. The tagged minimum must fit a signed imm32.

For a repeated `(< i (length v))` test in a promoted x86-64 helper,
T2 can move the shared front end's LENGTH expansion before the loop
label. It recognizes the contiguous list/vector split after the poll
and optional index copy. The sole jump to the header must be the latch,
so all external paths execute the calculation. The input must be an
unmodified argument. Check the expansion's labels, live homes on entry
and at the test, and writes to the cached length. A private scratch
home can be reused later, after its value dies.

Rebuild SSA and the poll maps for a private Core order with the same
site identities. Install it only if assignment produces an entry check
for the same simple vector or sampled plain byte vector. Otherwise
compile the original order. A failed entry guard runs T1 before any
effects, so a list or adjustable array still gets the original LENGTH
test on every trip. The loop retains its poll. OSR and the shared T1
Core keep their original order. This handles one eligible loop per
helper and does not move arbitrary calls or general sequence reads.

For example, a recursive LABELS walk can stop at `(eq i limit)` where
`limit` was bound to `(length v)` before the walk. Generic LENGTH may
merge list and vector paths and lose its inferred range. On the guarded
vector path the limit is a nonnegative fixnum. Starting at zero, a
unit step reaches that limit before overflow, including an immediate
exit for an empty vector. This proves the index range independently
of the generic arithmetic facts. A step of two could skip the limit.

One entry guard covers reads of one owner, using the largest required
minimum and its sampled operation ID for backoff. A miss resumes the
original T1 function before any effects. A short vector can therefore
still succeed if execution skips the read. Existing SVREF entry checks
take precedence. Other owners and unproved paths retain local guards.
OSR imports, optional arguments and cloned loops cannot use this proof.

The allocator verifier reconstructs the loop proof and checks the
owner, layout, minimum and sampled site. The loop keeps the tagged
owner live at polls. Each read shifts a copy of the index, loads the
current byte with MOVZBL and tags it. A collection can relocate the
owner, and a write can change the next value.

For a zero-initialized sum the successful checked ADD closes the
induction proof for the accumulator. Test the new element and branch
on overflow. Either failure resumes T1 at the arithmetic operation
with its original operands, preserving the completed read and earlier
effects. Mixed sites retain generic arithmetic. The loop-worker test
checks both signs of overflow, a late float, and a side effect before
the addition.

### Backing off a speculative helper

On x86-64 the worker emits a noncollecting notification on cold entry
and arithmetic or array guard failures. The helper arena looks up the installed
body by PC in its append-only, address-ordered body table. Reject gaps,
out-of-window addresses and baseline bodies. Never charge an exit to
a function by name or by its original file-local definition number.

The initial policy allows eight cumulative misses per installed version.
The eighth miss attempts to redirect that callable to its original T1
entry using the same compare-and-exchange and generation change as
ordinary demotion. A newer entry wins. The existing frame resumes at
the failed operation even on a stale demotion attempt. The next call
through the callable sees the new entry, including inside a single
top-level form. No check is added to successful operations.

Successful calls do not replenish the budget, so even rare misses can
eventually cause demotion. An entry or other unsampled miss keeps the
demoted function in T1. Redefinition starts with a fresh budget.

The first exit lazily allocates space for eight pairs of operation ID
and failed assumption on the installed version. Zero records a miss
without a matching T1 tag or layout counter in this owner and revision.
Such misses prevent retry.
Late exits from an exhausted version cannot change the owner's policy.

An ordinary live helper can retry within the same input. A specialized
entry keeps its Core and relocation slots while a retry is possible.
After demotion the owner waits for 65,536 fresh calls before submitting
another job. The initial, selective and generic attempts have separate
scheduler keys. Dispatch retries still need the Lisp pools available
at an input boundary. A generic entry or an unrepairable exit retires
the live input, retaining only small wrappers for inlining.

After a successful sampled demotion the first retry suppresses only
the failed assumptions at the affected operations. A fixnum miss still
allows fresh heap-pair samples to qualify a double path. A double miss
still allows a fresh fixnum specialization. One changing accumulator
can use generic arithmetic while a second retains its guarded integer path.

A named call can have both target and operand profiles. Reset the
named targets alongside the operand window on demotion. Otherwise a
stale target can qualify before its first fresh operand sample. For
a sampled integer inline require at least 32 pairs with at least 95%
eligible fixnum hits. The failed operation has zero eligible integer
hits on the first retry. Unsampled calls retain the target heuristic.

For a plain binary product in argument order without entry checks,
a fresh dominant heap pair can instead select the existing double
accumulator loop. Heap tags alone cannot prove a double. Check both
layouts at run time and guard the live binding at every step. Use the
original loop for other values or after a change of binding. The
accumulator and index identify the completed prefix. The loop can
include an adjustment, with separate rounding for each operation.
A call outside the supported loop shape can stay in T2 as an ordinary
call. See the [filter comparison](../../bench/apps/response.md).

Other sites must still qualify from fresh observations. Mixed single
counts remain available for the non-exiting numeric fast path.
If this version also exhausts the budget with sampled failures, one
final retry suppresses fixnum, array layout and double guesses. The SVREF
entry guard and index proof remain independent. At most three T2
versions are requested per helper, including its initial promotion.

Each retry resets just this owner's entry and backedge heat, named
targets and operand window, preserving lifetime heat counts. Both schedulers track the
attempts separately. A previous rate cannot qualify a cold retry.
The worker receives the original Core and filtered observations.
The binding and generation are checked again before publication.

### Generic LOGAND on x86-64

Proven fixnum pairs retain the existing leaf and constant-mask paths.
For unknown integer types with an input snapshot, use the numeric
helper schedule. Test each unproven tag before overwriting an input.
AND of two tagged fixnums is already tagged and cannot overflow.
Only the slow path saves live registers, calls arithmetic mode 7 and
restores the survivors. Type errors pass the original operands to the
linked error handler. The allocation verifier checks the input recipe
even when there are no registers to save.

This choice can extend the lifetime of a mask. In the allocator test
with no registers, three bounded inputs plus a mask need four spill
slots. The control using home-based LOGAND needs three.

### Mixed fixnum and single-float addition on x86-64

For an ADD with at least 32 samples and at least a quarter mixed
fixnum/single pairs, the generic arithmetic stub can bypass the Rust
call. Test the exact low word of the single and the fixnum bit before
conversion. Either operand order can use this path. Pairs of singles,
other types and fixnum overflow still use the existing numeric helper.
The successful integer path is unchanged.

The stub uses reserved XMM0 and XMM1, keeping the original tagged
operands intact until success. It saves RAX during conversion and restores
it before branching. EGCL_ENTER saves the host MXCSR, installs masked
nearest-even SSE with gradual underflow, and restores the incoming state
on exit. Convert the signed fixnum directly to binary32. Check the single
operand’s exponent with integer instructions before ADDSS. Infinities and
NaNs use the ordinary trap-aware service with the original operands.

For finite inputs the converted fixnum has magnitude at most 2^62.
Overflow from the largest finite single requires at least 2^103 more
under nearest-even rounding. Addition cannot divide by zero or signal
invalid for these inputs. Inexact status can accumulate inside Lisp.
The trap service starts with fresh flags for each checked operation.
There is no call or poll while RAX is saved.

### Guarded calls through a structure field on x86-64

The resident T2 compiler recognizes a linked function with this Core shape.

```lisp
(defun forward (key object &optional default)
  (funcall (reader object) key object default))
```

Match the exact NIL default, copies, argument order, ordinary tagged
reader and forwarding of every result. Decline if either call is marked
NOTINLINE. The caller must pass two or three arguments. Its normal call
site retains the original return PC, stack map and condition transfer.

At a promoted call site compare the wrapper and reader bindings against
their original pinned definitions. Check the second argument's tag and
layout before fetching the current field. A non-callable field, including
a symbol function designator, goes through the original wrapper. Only
after all checks succeed may code supply NIL in RDX for an omitted
default, set the count to three and use the projected callable in RAX.
The guard sequence contains no safepoint and keeps the original arguments
available for the fallback. This is a local fallback without deoptimization.

For helper code, the worker receives image definition numbers. The owner
indexes fixed imports by pinned callable identity and checks them again
at publication. The high bit of a padded x86-64 helper binding guard's
slot operand selects the primary image slot of a nested reader. The
remaining bits identify its zero-based slot. The publisher verifies that
the expected definition matches the original body before patching the
load and compare. Ordinary named call relocations keep their original
helper-local numbering.
