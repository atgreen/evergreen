# Lisp ABI v1

Use [target-specific mappings](targets.md) with [one native stack per fiber](concurrency.md). [Versioned representation rules](representation.md) forbid managed interior pointers live across any safepoint. This is a private Lisp convention. Version the target, object layout, calling convention, map format and primitive table together. Reject incompatible modules before publishing any entry. All Lisp code, including macro expanders, cleanup functions, generic functions, debugger code and compiler-generated thunks, obeys this contract. A tier is a property of a body, never of a call site.

## Ordinary entry on x86-64

| Location | Entry | Successful return |
|---|---|---|
| RDI RSI RDX R8 R9 R10 | first six tagged arguments in source order | RDX and R8 hold values two and three |
| RCX | actual supplied count, unsigned, untagged | exact unsigned value count |
| RAX | tagged callable, including captured environment | primary or NIL for zero |
| R11 | linkage and move scratch | scratch |
| R15 | stable current execution pointer | unchanged |
| RBX R12 R13 R14 | allocatable caller-saved | volatile |
| RBP RSP | frame chain and native stack | restored to caller |
| XMM0–15, arithmetic flags | volatile | volatile except carry |

DF stays clear. Preserve host floating point controls at host boundaries. No live object is identified solely by its register number. No SIMD roots. Upper bits of counts are zero. Propose exclusive CALL-ARGUMENTS-LIMIT and MULTIPLE-VALUES-LIMIT of 2^30, checked before sizing any area. Keep LAMBDA-PARAMETERS-LIMIT within that bound. Use checked arithmetic and a separate available-stack test. A smaller stack may signal storage exhaustion. Never truncate.

**CF clear** means normal return for every result count. **CF set** means transfer, with a rooted pending record in the execution. No other return registers are meaningful then. After all flag-changing instructions issue CLC or STC, then LEA RSP,[RBP], POP RBP, RET. Immediately branch on carry after CALL, before ADD, TEST, profiling or polling. Prefer a preallocated outgoing area. Dynamic callers may use LEA to discard it without changing flags. A single-value caller needs no count check. A tail forwarder need not inspect carry. This spends a predictable branch per ordinary non-tail call to allow ordinary physical returns through every frame, including stacks with protected return addresses. Measure against an explicit status register variant before freezing. No host exception, longjmp or synthetic RET through Rust.

At the call site RSP is 16-byte aligned. Round overflow space up to a multiple of 16, padding last. Entry [RSP] is the return PC, [RSP+8] is argument seven. Caller owns space and cleanup. Callee may overwrite it. No red zone. Every non-leaf pushes RBP, sets RBP to RSP, then subtracts a multiple of 16. Saved RBP at +0, return PC at +8, argument seven at +16. Negative offsets contain tagged homes, raw temporaries, control records and outgoing space in that order. The frame descriptor gives actual offsets. Initially use this chain even for leaves. Test leaf elision only with matching walker rules.

Before touching a large frame compare prospective low address to the execution limit, probe each page on expansion. Reserve a mapped emergency area for a fixed entry spill stub and storage-condition handling. The stub saves all six slots, actual count, callable and overflow base before any poll. Scan only supplied slots, even on bad arity. A second exhaustion in emergency handling exits to the outer host barrier with a preallocated failure. No implicit switch to another execution engine.

## Shared binding and calling

* Evaluate function and argument forms in language order into live homes, then shuffle in parallel. Break cycles with scratch or a mapped temporary. Use the two-load named path below. No intervening poll between resolution and entry publication. Undefined names select an ABI-compatible error stub. Captured function objects retain identity on redefinition. Symbol designators resolve at invocation. Respect FLET, LABELS, NOTINLINE and separate SETF names.
* Entry checks actual count before defaults or body effects. Required, optional and supplied-p bindings use the original count. Build fresh escaping rest lists in order. Process keyword pairs with leftmost duplicates winning, honor :allow-other-keys and reject odd or unknown keys as required. Execute initforms and AUX bindings in their lexical order with earlier bindings visible. Preserve original arguments across collecting defaults. APPLY validates the final list and combined size before packing. MULTIPLE-VALUE-CALL concatenates zero or more groups with the same bound.
* Global, captured, generic and primitive function objects have the same entry prefix. A primitive requiring Rust has a generated adapter. A generic dispatch miss runs Lisp method selection with a rooted argument vector. Neither changes the public entry convention. No direct global address constant without a dependency protocol.
* Self and mutual tail jumps require sufficient rounded incoming space, restored frame and stack pointers, no outstanding cleanup, catch, binding, handler, restart or live lexical target, and a valid poll on cycles. Parallel move before teardown. Otherwise CALL and forward all results or transfer. No guarantee of unbounded arbitrary tail recursion.

### Indirect tail calls on x86-64

T2 can return a complete result packet by jumping to a resolved callable.
An eligible SAVE-INVOKE leads directly to RETURN-SAVED or reaches it
through unconditional joins. Before packing arguments, check for a poll
request. The slow edge saves live registers to mapped homes and reloads
them after collection. Resolve symbols and check the callable tag while
the forwarding frame can still report an error.

Both argument lists must fit in six registers. A ranged entry checks its
original count at [rsp] because removing a frame with incoming stack
arguments would hide those words from the stack walker. The resolved
target is in RAX and ECX holds the outgoing count.

```asm
cmpq $6, (%rsp)       # ranged entries only
ja .Lordinary         # skip eight bytes
lea (%rbp), %rsp
pop %rbp
jmp *5(%rax)
.Lordinary:           # ranged entries only
call *5(%rax)
jc .Ltransfer
```

The jump inherits the caller's return address. All values and the
transfer flag propagate directly. Only the fallback CALL needs a return
map. Keep ordinary calls for dynamic bindings and control records,
borrowed stack storage, recovery barriers, and OSR entries. T1 retains
the original after-call continuation for recovery.

### Named tail calls on x86-64

Both tiers use the same jump for a FORWARD-CALL through a global
function's cell. Lowering records the eligible operation IDs in the
Core function's tail-calls field: the callee is not a standard or
internal function, and the DEBUG quality is below 2. FRAME-REPLACING-CALLS
then applies the rules above to the whole function.

The jump sits between the cell load and the CALL. T2 recovery enters T1
at the CALL, so keep the CALL and its return map even where the jump
always runs. The verifier accepts exactly this sequence, after a load
whose count is at most six. The poll precedes argument moves and has its
own root map. In a frame with sparse maps, T2 jumps only when each
argument is in a mapped slot, a saved register or an immediate at that
poll. An FASL stores the field only for functions that have such calls.

### Named linkage

Each global reference has a stable, traced binding slot in a nearby writable linkage page. Put the raw entry directly at byte 8 of the callable, tagged 0011. Publish a replacement callable on redefinition. Promotion atomically updates the entry in the same callable. Preserve older callable identities. On x86-64 the hot sequence is

```asm
mov foo_slot(%rip), %rax
call *5(%rax)
jc .Ltransfer
```

Two dependent data reads, matching the count in the SBCL control. Reserve a single contiguous 1.75 GiB virtual window for code, veneers and linkage at startup. Commit pages on demand. Give each binding one canonical aligned slot. Code in the window reaches every slot via signed RIP displacement or ADRP. Reject reservation failure explicitly. On exhaustion first reclaim retired bodies, decline speculative jobs and signal storage exhaustion for mandatory installs that still cannot fit. Rebinding updates a single slot without a global stop. Invalidating elided dependencies still follows the separate tiering protocol. On Arm use ADRP/ADD, LDR X7 from the slot, LDUR X10,[X7,#5] and BLR X10, subject to [instruction publication](targets.md). GC patches slots during a stop. Prohibit polls from slot load through entry publication. Per-instance closure promotion may use a shared dispatch stub with its costs reported separately. Benchmark actual linked sequences, including cache misses, before claiming parity.

Live calls to arena functions use that sequence in both
T1 and T2. The running Lisp compiler supplies a three-element import
vector containing the base symbol, SETF flag and forwarding closure.
Only the symbolic name goes into a FASL. At installation the arena
shares one pair of adjacent pool slots per name and SETF flag across
callers. For a movable symbol the key uses the stable function-cell
address copied by GC. A pinned symbol is its own key. Two aliases of
the same function have independent slots.

The first slot holds the current callable. The second roots the resolver
for FMAKUNBOUND. Both are traced. Publish new slot indices only after
the body has linked successfully. Under the current single-mutator
publication protocol, replacing a definition updates the call slot and
function cell before returning to Lisp. Removal selects the resolver,
which signals UNDEFINED-FUNCTION until the next definition. A captured
function object keeps its old identity.

Primitive version 56 adds SYMBOL-CELL mode 12, %RESERVE-FUNCTION.
For a forward reference, reserve the stable pair before linking the
caller. Leave the reader and writer cells empty. FBOUNDP stays false
and the call slot starts with the resolver, so calling an undefined
function still signals UNDEFINED-FUNCTION. Later publication fills
the slot without patching executable code or recompiling the caller.
The same rule applies to imports resolved while loading a FASL.
Dynamic arena linkage cannot be dumped into a saved image.

A resident T2 caller may be in a different 1.75 GiB code window from
the saved definition. On x86-64 its fixed-count named calls reserve
ten bytes for the load, initially a three-byte NOP followed by the
usual seven-byte RIP-relative MOV. After verification, the owner resolves
the import using the live symbol identity and independent reader or
SETF linkage. For a pinned symbol with a nonempty, aligned cell inside
the primary binding table, the installer uses those ten bytes for
`48 A1 imm64` (MOV RAX,moffs64). The operand is the cell address.
Every execution reads the current callable, including a newly installed
closure or the unbound-function handler. CALL, carry handling, return PCs
and root maps stay at their verified offsets.

Only the owning process inserts addresses, before sealing the code.
Worker input and FASLs remain relocatable. Dynamic bindings, direct
callable imports, T1 and older unpadded code retain ordinary linkage.

Primitive version 57 adds SYMBOL-CELL mode 13, %CALLABLE-BINDING.
Given one symbol, return its current ordinary callable or NIL for a
missing binding. This is for invocation only. A removed prelinked
function may return its error thunk, so FBOUNDP must still use mode 9.
The x86-64 template reads the link and cell without a safepoint.
Other emitters can use the noncollecting mode 9 lookup with writer NIL.
The session resolver checks helper overrides first and retains the
symbol for signaling UNDEFINED-FUNCTION when no binding exists.

Primitive version 59 changes the session cache used by SYMBOL-CELL
mode 14. Its inputs are the designator and the destination session's
resolver closure. Both x86-64 tiers probe only on the non-function
edge. The portable primitive returns NIL to run the Lisp resolver.

The resolver has one lexical capture. Three checked CAR loads from
its environment yield the captured variable cell, the session state
and a replaceable cons called the ticket. Its CAR holds a recent
ordinary symbol. A match reads the current function cell as in mode
13. The CDR points to a traced simple vector of length 15. Slots 0–6
are symbol keys, 7–13 are the corresponding session helpers or NIL,
and 14 is the round-robin replacement cursor. All key and helper
loads fit signed byte displacements. NIL is the empty key and always
takes the slow path. A hit with a NIL helper also reads the current
ordinary cell. No ordinary callable is cached. A missing binding
falls back to Lisp with the original name.

Symbol insertion, replacement, removal and table clearing retire the
ticket by clearing the session state's CAR. An older lookup can finish
writing a retired ticket without publishing it again. Mutation requires
the same owner synchronization as the table. Copies start with private
cache state. FASL loading links the destination resolver. No raw cache
pointer crosses a poll. Version any change to this representation with
the code that reads it.

### Large calls

Up to 256 actuals use the ordinary stack overflow area. Above 256 retain the first six registers and put a tagged vector of the remaining arguments in the first overflow slot. Determine shape from count alone. Generate the extra comparison only in variable or wide entries and common error stubs. Fixed small entries compare the exact count as usual. A rejected wide call roots the vector instead of scanning count minus six stack words. Use bounded chunks and polls while packing APPLY or MULTIPLE-VALUE-CALL. Do not expose the vector as an escaping rest list. Tail jumps require compatible storage and ownership. Check 255, 256, 257, 65536 and a million arguments, allocation failure, invalid lists and overflow. Test large counts via internal probes before allocating. The advertised limit does not guarantee memory availability.

## Results

Zero returns NIL and count zero. Return up to three values in registers. For more, use untraced per-fiber scratch for values four onward. The count register alone defines validity. Grow scratch before producing results while sources remain rooted. Single-value and discard contexts ignore the excess with no count check, active-length store or clearing. Tail forwarders preserve the count, registers and scratch.

No call, poll, suspension, allocation or debugger entry may intervene before consumption or publication. For small fixed binds copy needed values to mapped homes and pad with NIL. For preservation, preallocate a rooted packet header with the consumer frame. In a bounded no-poll window spill the prefix and transfer ownership of the scratch backing to that packet with its exact count. Detach it from fiber scratch before another producer. The packet now traces every live word. Allocate replacement scratch lazily, with the packet mapped. This avoids an unbounded no-poll copy and avoids allocating while untraced values are live. Recycle only after the last consumer. MULTIPLE-VALUE-PROG1, cleanup, debugger and suspended transfers require independent packets. Test forced relocation immediately after attachment and poisoned discarded tails.

## Dynamic control primitives

Maintain an ordered dynamic chain per execution. Each record has a kind, previous link, owning frame identity, binding depth, payload root description and optional landing label. Plain calls without dynamic constructs push no record. Stack addresses are stable while active. Escaping closures hold traced tokens with execution id, generation and liveness, never raw stack addresses. Retire tokens on all exits. Debug builds diagnose stale and cross-execution targets with CONTROL-ERROR.

1. BLOCK and TAGBODY allocate identity targets when referenced nonlocally. RETURN-FROM carries a packet, GO a target index. CATCH evaluates its tag once. THROW selects the innermost EQL match or signals CONTROL-ERROR. Use local jumps only when no dynamic obligations are crossed.
2. Select destination before unwinding. Store kind, target token, label and packet in a rooted transfer record. At each returning call's cold edge drain records owned by this frame in reverse order down to the target. Restore specials, including handler and restart bindings at their actual boundaries. If destination is here, consume the record and jump to its mapped landing block. Otherwise dismantle the frame and return with transfer status. Never scan the entire chain on ordinary return.
3. UNWIND-PROTECT disarms its cleanup before running it. Move pending transfer or normal results to a rooted stack of suspended packets and clear active transfer. Invoke cleanup with the remaining surrounding dynamic context. Normal cleanup discards its results and resumes the old packet. A new transfer that escapes cleanup supersedes it. A transfer caught inside cleanup does not. Exercise nested cleanup triggering GC and reentering the debugger.

The [condition library](conditions.md) builds handler and restart behavior on these primitives.

## Roots, host calls and lifetime

Linux x86-64 bootstrap objects can carry sparse root maps. The low
30 bits of the site count give the number of PCs. Bits 31 and 30
select the little-endian bitmap array between the PC array and the
resume directory. This extends the internal object transport only.

| Bits 31–30 | Encoding |
| --- | --- |
| 00 | Dense scan of every tagged word |
| 10 | One 32-bit mask per return PC, no polls |
| 11 | One 64-bit mask per site, including polls |
| 01 | Invalid |

In x86-64 objects bit 31 of the resume count indicates an inline
diagnostic table between the last resume and the start of machine
code. The low 31 bits count resumes. Each diagnostic row has three
little-endian 32-bit words giving the poll return PC, original
definition and original Core operation. Consecutive rows at the same PC
describe a chain of 2 to 16 activations, outermost first. The physical
caller supplies the first operation. Each child uses its original
definition identity, including the helper arena bit when applicable.
The verifier requires increasing groups of mapped poll PCs. Only stack
display uses these rows. GC and deoptimization use their own maps.

Use physical PC order for both arrays, including outlined slow paths.
Older loaders reject wide records on length. Bit i selects the tagged
word at RBP − 8(i + 1). Zero is a valid empty set. Require fixed or
bounded optional arity (the raw argument count stays outside the map),
at least one site, no bits beyond the tagged extent and zero masks on
terminal failure calls. Check each register save in an outlined poll
against the poll mask. The trusted compiler proves liveness and slot
assignment. A single live slot beyond bit 63 requires dense maps and
initialization throughout the function.

The loader separates the masks into matching poll and return tables.
Look up the active frame by its exact poll PC and each suspended caller
by its exact return PC. Update the selected words in place when objects
move. Unselected slots may contain uninitialized data. Frame extent,
argument cleanup and unwind rules stay unchanged.

For Linux x86-64 callers with either dense or sparse GC maps, resume
kind 16 + r records a primary result in register r at an after-call PC.
The map describes the suspended caller before the result exists. Dense
frames still initialize every home, even when the result bypasses it.
Require a nonzero allocatable
register from the x86-64 root mask and exactly the matching 64-bit MOV
from RAX between the carry check and the PC. Preserve the ordinary
after-call key for duplicate detection. Kind 1 retains the full home
store, packet capture or direct binding recovery entry described below.
Older readers reject register records with dense maps. The
installer rejects canonical after-call transfers to or from register
records, including inline reconstruction into such a continuation.
The suspended GC map still uses the return PC before the carry check.

Cooperative safepoints only. Poll at bounded backedges, entry after root publication, allocation slow paths and blocking transitions. No asynchronous stack scanning of partially shuffled arguments. Suspended caller maps keyed by exact return PC exclude outgoing arguments. The active callee owns incoming slots until dead or copied. A caller needing a value after return keeps another mapped home. Poll stubs spill live registers to writable storage. All allocatable Lisp registers are caller-saved. Spill live tagged values across calls to mapped stack slots. Only the active poll needs writable register homes. Reload relocated values after resumption. The host adapter separately preserves host ABI registers. Require a measured speedup before considering any preserved Lisp register class.

Each code object owns instruction ranges, ABI version, frame size, stack offsets, map PCs, tagged slots and registers, control landing table, literal handles, source spans and tier. Reject bad ranges, overlapping storage, unsupported registers and missing maps before RX publication. Root execution globals, bindings, packets, handler and restart closures, literal tables, compiler handles and host transitions. Never embed movable addresses in text. Use the copying nursery and card barrier in [the heap design](concurrency.md) from the first collecting implementation.

A host-to-Lisp trampoline saves host ABI state, installs the execution register, a stack limit and an outer barrier, packs arguments and consumes transfer status and all results before restoring host state. Lisp-to-Rust adapters publish maps and a linked transition, marshal using the target host ABI, pass handles and explicit context, and translate an explicit status on return. Rust releases borrows and locks before reentry. Rust helpers request Lisp signalling after returning to a Lisp stub. Callbacks that transfer outward must return through a cooperative adapter or stop at a documented foreign barrier. Never skip foreign cleanup. Panic containment ends at the host boundary. Never interpret host flags as Lisp status.

Keep previous bodies and metadata alive through all active frames, retained closures and suspended contexts. Initially reclaim retired bodies only at a global safepoint proving no reachable entry, frame PC, pending compilation or descriptor references them. An execution is single-owner. Threads stop at polls. Publication uses the [target ordering rules](targets.md) and a no-poll window through entry, with no reclamation until every reader has passed a subsequent safepoint.

## Private tier transitions

The ABI version includes the [tier transition contract](tiering.md). Ordinary CALL, RET, result counts and transfer status have no tier discriminator. OSR and deoptimization are internal jumps at mapped points. Neither is a Lisp exit. A failed speculation must never report a Lisp transfer, signal a user condition by itself or run cleanup. After a Lisp call, route transfer status first. Capture the exact normal result packet before any invalidation poll that needs it.

Use a stable frame-pointer-relative prefix for a replaceable activation. Keep the original return PC, incoming area, fixed control homes and addresses of live dynamic records intact. Both bodies describe the same prefix layout for a given transition. The replaceable suffix holds body-specific spills and outgoing space. Both tiers treat all allocatable registers as volatile. No save-mask-dependent epilogue is required. Reject incompatible transitions before installation. The walker identifies the current body by PC and a transition stub by its published descriptor.

For a private jump the execution register still names the fiber, FP the stable frame, SP the checked destination low address and the transition register a pointer to a pinned transition descriptor owned by the execution. Other volatile registers are scratch. No Lisp arity, argument or result registers are implied. The landing stub installs mapped homes before releasing the descriptor. Jump targets are verified internal labels, inaccessible via FUNCALL. Never synthesize return addresses, cross a host barrier or unwind a physical frame to change tiers.

## Building and checking the contract

Run `cargo test --offline` with SBCL and Rust installed. The runtime build
generates Rust, Common Lisp and assembler definitions from
[the schema](../../abi/schema.sexp). To generate separately, run
`mkdir -p build && sbcl --script abi/generate.lisp build`. Register numbers
are instruction encoding indices. Status 255 denotes carry in place of a
status register. The root mask covers general registers with poll spill homes.
The initial execution prefix contains scratch base, capacity in words and
a pending transfer pointer. Scratch contents are never implicit roots.

The [metadata verifier](../../runtime/src/verify.rs) checks frame extents and
a live-location directory against independently supplied safepoint PCs.
An incoming word count must be justified by a dominating arity check.
The verifier trusts the producer's provenance and instruction boundaries.
It does not decode machine code or provide an untrusted module sandbox.

## Reading special variables on Linux x86-64

The execution word at offset 168 points to the active control chain.
Primitive version 68 reserves its first 128 bytes for eight pairs of
64-bit words. An image symbol with index I selects slot I modulo 8.
A key of I + 1 validates the address of the atomic global word. A
dynamic binding invalidates that slot. Only a successful global
lookup can repopulate it. A zero key, a mismatch or an unbound value
takes the ordinary control path.

Version 69 added 32 pairs at offset 128. Primitive version 85 expands
the table to 256 pairs and moves the keyword adoption pointer to offset
4224. A movable symbol S selects slot (S >> 4) modulo 256.
The first word must equal S and be nonzero.
The second word holds the current local value or RESERVED-TAG (15)
for a global. Global reads reload the aligned word 32 bytes from the
untagged symbol base. Only a checked heap symbol can populate this
table, so the x86 conditional move can always read its source. An
unbound marker selects the default supplied to this particular read.

Binding or writing a local updates its slot. Popping a binding, including
during non-local exit, restores a known enclosing binding or global
lookup. If neither can be proved, it invalidates the entry for that
symbol. The authoritative bindings
remain in traced records. Every root walk and stack switch discards
both tables. No poll or allocation can occur between validation and
use. Rebuild saved code when changing these layout versions.

## Checking the primary value of a saved packet

Primitive version 67 adds PEEK-PRIMARY at execution offset 440 and
moves the Linux x86-64 floating-point region helper to offset 448.
Version 86 moves that helper again to offset 656.
Rebuild older objects and FASLs. The new noncollecting helper takes
the execution pointer and returns one tagged value. It requires a
saved packet and returns NIL for an empty packet. It leaves the count,
prefix, tail and root set intact. This lets THE check a dynamic
primary value while retaining every value for the eventual consumer.

## Adjacent result binding on Linux x86-64

For T1 SAVE-CALL or SAVE-INVOKE immediately followed by BIND-VALUES,
the normal edge skips the 25-byte packet restore with a short jump
after the carry check. There is no packet reservation. Bind RAX
(already NIL for zero results), RDX and R8, substituting NIL when
RCX is too small. Check RCX before reading each additional word from
scratch. No helper, allocation or poll can intervene before the last
destination is written. Any intervening Core operation, including a
label or checkpoint, keeps the ordinary packet path.

The kind 1 after-call and before-bind resume PCs both point to the
restore helper that the normal edge skips. T2 can resume here with a
published packet. The verifier recognizes the jump only with the exact
helper displacement and count and result loads. The restored registers
then flow through the same binding code as a normal return.

Assigned T2 uses after-call kind 32 for live register results. Its PC
immediately follows the carry check. There is no packet to restore.
A revocable caller tests validity there and preserves the result
registers and scratch on both edges. The exit uses RSI for the optional
argument count and ESI for the frame extent. The loader checks the
barrier and exit bytes and links to the matching T1 direct binder
25 bytes past its verified restore entry. A packet-only destination
cannot accept this exit. Kind 32 cannot serve as an inline parent.

Inline reconstruction enters the parent's actual CALL instruction
with the child still active. The high two bits of the x86-64 inline
arity word encode the parent's convention. 00 means primary, 10 means
a reserved packet and 01 means direct binding. Reject 11, either
packet convention on a leaf, or a mismatch with the installed T1
caller. A direct parent contributes one fewer packet than its logical
after-call state until the child returns. The flattened inline path
publishes a packet at that return for the ordinary T2 consumer.

## Native multiple-value calls

Primitive version 3 introduced the Linux x86-64 packet combination helper at
execution offset 216. The loader rejects primitive version mismatches.
T1 and T2 save each producer's results in a traced packet before
evaluating the next producer. Combining N packets at depth D leaves
D − N + 1 packets, preserving any suspended outer consumers. Zero
producers create one empty packet. The helper checks the total count
before copying. A null return signals a pending transfer.

For VALUES, the first packet owns the concatenated prefix and tail.
For a named call, the helper reserves that packet for the result and
returns an untraced buffer containing a count, six register words and
any overflow arguments. Generated code copies the overflow words to
the stack, loads RCX and the argument registers and dispatches
without an intervening poll. The callee takes ownership before its
first poll. Normal return captures all results before the after-call
resume point. A transfer bypasses capture and unwinds packet depth.

Primitive version 4 adds a noncollecting Linux x86-64 helper at
execution offset 224 for MULTIPLE-VALUE-LIST and LIST consumers.
It removes the last item from the top packet and leaves packet depth
unchanged. The System V return pair in RAX and RDX contains the item
and a presence flag. Empty packets yield NIL in both registers.
Tagged fixnum zero indicates presence even when the item is NIL.

Both compilers store the pair in tagged homes before any poll. A full
nursery can then resume at CONS with the item already removed. The
backedge poll sees the partial list, the shortened packet and any
earlier producer packets. Only the empty exit releases the top packet.
Draining packets in reverse evaluation order and prepending each item
preserves source order with no intermediate concatenation buffer.

Primitive version 5 adds the Linux x86-64 VALUES-LIST helper at
execution offset 232. Objects built for earlier primitive versions
must be rebuilt. T1 and T2 evaluate the source once and reserve one
empty traced packet. Each helper call publishes the current nursery
cursor, reads up to 32 conses and appends their elements in order.
RAX returns the remaining list, NIL on completion or zero for a pending
transfer. A dotted tail of fixnum zero must set the type error before
returning that sentinel.

Between chunks, generated code saves the remaining list in a tagged
home and polls. The collector also updates the partial packet and the
cons used for cycle detection. A T2 exit resumes at the poll with that
packet still active, so traversal continues at the first unread cell.
The helper drops the cycle reference when it reaches NIL. Packet reuse
clears it even if an error interrupted the previous traversal.

The Linux x86-64 preview also uses this helper for APPLY. T1 and T2
snapshot the primary value of each leading form, evaluate the final
list once and initialize a traced packet with the leading arguments.
Traversal appends elements to that packet, so the count limit includes
the prefix. The final list must be proper before the callee can run.
VALUES returns the completed packet directly. LIST drains it in reverse.
Other named calls use the same entry checks as direct calls.

## Native instance and vector helpers

Primitive version 8 adds allocation at execution offset 256 and a
barriered slot store at 264. Both use the Linux x86-64 C convention.
RDI carries the execution record, ESI the layout ID or slot index,
RDX a stack slice of fields and RCX the encoded count. Allocation takes
all slots in layout order and returns a tagged instance. A store takes
the object and new value, publishes the cons allocation cursor and
returns a nonzero success flag. Generated code returns the assigned
value, including tagged zero. A zero helper result signals a pending
transfer. Neither helper can collect or call Lisp. Allocation pressure
arms the next mapped poll.

With tag version 6, x86-64 DEFSTRUCT layouts put tagged fields first
and raw DOUBLE-FLOAT fields last, preserving order within each group.
Both constructor arguments and inherited accessors use the actual
layout to translate logical indexes. A child with more tagged fields
can move the raw fields of its parent.

For a mixed instance the high bit of the 32-bit size field is set.
Bits 16 through 30 give the raw field count. Bits 0 through 15 give
the total word count including the header. The instance helper uses
the same encoding in ECX with the header excluded. Other instance
sizes are plain counts with the high bit clear. A given layout ID has
exactly one encoded size. GC and image relocation visit only the
tagged prefix. Writing a raw field checks the input before storing
eight bytes and needs no write barrier. An ordinary reader boxes the
bits for Lisp. Copying a structure copies the entire physical payload.

Primitive version 9 adds simple-vector allocation at offset 272. ESI
selects a slice of elements (0) or a tagged length and fill value (1).
The compiler checks length before allocation. A three-word call to the
existing slot store passes the vector, tagged index and new element.
The helper publishes any inline cons allocations before classifying
the new edge. A T2 guard miss resumes T1 at the operation with all
three inputs in mapped homes. No element has been written at that PC.

Primitive version 10 adds mode 2 to vector allocation. Its two operands
are a tagged octet count and a tagged fill value. Both tiers check the
layout, index and value before a byte store. Raw bytes create no heap
edges, so the store needs no card mark. Layout IDs 8 and 9 are reserved
for packed bytes and adjustable vector descriptors respectively.

Primitive version 85 adds x86-64 vector allocation modes 7 through 9
for copying, ASCII uppercasing and ASCII lowercasing. The three operands
are a flat string, an inclusive start and an exclusive end. NIL as the
end denotes the string length. A hit returns a fresh mutable string of
at most 64 characters. NIL requests the ordinary Lisp path, including
for non-ASCII case conversion, invalid spans and parallel execution.
An allocation can arm the next poll. Rebuild saved images and FASLs.

Primitive version 86 changes the x86-64 noncollecting helper calls.
RDI still holds the execution pointer. Rebuild saved images and FASLs.

* Offset 448 starts a table of 23 control entries indexed by action.
  The specialized entries ignore EDX. RSI, RCX and R8 still supply
  the owner, landing or index, and key. Actions 15 and 18 continue to
  use the control helper at offset 160 with the action in EDX so a
  thread team can lock the heap for vector arguments.
* Offset 632 holds the first address of the current cons allocation
  grant. A list-tagged pointer in the half-open interval from this
  address to CONS-NEXT belongs to the nursery. CAR and CDR stores
  outside this interval still use the runtime write barrier.
* Offset 640 tests whether an ASCII character in RSI is absent from
  the CDRs of a short tenured alist in RDX. It returns the character
  on proven absence and NIL for an ordinary RASSOC scan. Old cons
  writes, successful CAS and reclamation invalidate the cached result.
* Offset 648 replaces vector modes 7 through 9. RSI, RDX, RCX and
  R8D carry the source, start, end and mode. Both this helper and
  the alist test return NIL during parallel execution.

Primitive version 11 adds a noncollecting key helper at execution offset
296. It receives the same mapped buffer of tagged inputs as allocation.
Mode 0 returns a positive tagged hash of one key. Movable objects receive
an identity hash after publishing the inline cons frontier. Rationals
hash by reduced value. Mode 1 compares two keys with the EQL predicate
used by CATCH and returns tagged one or NIL. Zero signals a pending
transfer. The Lisp library owns structural hashing and table storage.
Recompute hashes when restoring an image or deserializing a table.

Primitive version 12 adds vector allocation mode 3 for a tagged length
and character. Three-argument slot stores use selector 1 for character
writes and 0 for general vectors. The helper checks managed ownership
before modifying character data. This also rejects a literal containing
wide characters, which shares its physical layout with a mutable string.

Primitive version 52 lets x86-64 T1 and T2 store a character directly
after resolving displacement, checking layout 5 and the literal flag,
checking the index and checking the character tag. A 32-bit scalar
store cannot introduce a reference. The return value stays tagged.
The primitive version prevents mixing code and runtimes that disagree
on the literal flag.

Primitive version 54 puts the pointer to the per-heap SATB deletion log
at execution offset 424. The x86-64 floating-point region accessor moves
to 432. The card table introduced in version 53 stays at offset 416.
Rebuild images and FASLs. Both x86-64 tiers load the table through R15.
A checked vector or ordinary structure store uses the physical slot
address, shifts right by 10, masks to 20 bits and writes byte 1 before
publishing the reference. No call, yield or safepoint separates the mark
and the store. All executions borrowing this heap share the same fixed
buffer under the single-mutator handoff. A parallel collector or concurrent
mutators would require a separate synchronization protocol.

A fixnum skips the post-write card mark without clearing an earlier
mark. It can still displace a reference. After checking the owner,
index and value, both x86-64 tiers read the deletion log through R15
before changing a tagged field, including a bounded integer slot.
RSI and RCX are scratch. The cursor at word zero is zero when disarmed.
For a cursor in 1..65535, copy the displaced odd word to that index
and increment the cursor. At 65536 the log stays saturated, no store
writes past the buffer and the epoch is abandoned. A single heap owner
serializes writers across handoffs. No poll splits logging and mutation.
See [incremental SATB](concurrent-gc.md#what-happens-during-a-cycle).
Mixed layouts retain the checked helper for tagged fields so no native
tagged store can enter their raw suffix. Unboxed writes remain untraced.
See [card scanning](representation.md#native-card-scanning).

Primitive version 13 adds the undefined-function transfer at execution
offset 304. The bootstrap symbol's second word at offset 8 holds the
address of its canonical linkage slot or zero. This address is raw,
window-local and stable for the life of the pinned symbol. Reconstruct
it from the symbol binding index when loading. Never persist it.
An empty slot, an absent slot and NIL all select undefined-function.
Other non-callable objects select the type error path.

On a computed call, snapshot the designator before evaluating arguments.
After the final packing poll, a callable takes the normal entry path.
A symbol takes a cold branch that checks the layout, reads the linkage
address and loads the current callable. Both paths reach the same call
instruction with the argument registers and count intact. There is no
poll between resolution and entry. On a failed lookup discard outgoing
stack arguments before unwinding.

## Moving closures

Primitive version 14 reserves callable layout 1 in the noncollecting
instance allocator. Core `:closure dst body env` passes the pinned
function object and a tagged environment. Reject an already closed
object as a body. Allocation can request a collection at the next poll.

| Byte offset | Named descriptor | Movable closure |
|---|---|---|
| 0 | Layout 1, four words | Layout 1, five words plus alignment padding |
| 8 | Atomic native entry | Shared native dispatch stub |
| 16 | Zero | Tagged environment |
| 24 | Raw definition and revision | Same raw version |
| 32 | Absent | Pinned original body descriptor with callable tag |

Trace only word 2 of a movable closure. Both minor and major collection
use the same field bounds. The window keeps every body descriptor pinned
until teardown. A future code reclaimer must follow the descriptor at
offset 32 as a code dependency. Reconstruct both native addresses on
image load. Never trace a version word as a Lisp object.

The stub preserves RAX or X7 and tail jumps through the pinned descriptor's
current entry. Promotion therefore affects previously allocated closures.
A subsequent redefinition changes the name's linkage slot independently.
No argument shuffle, new return address or poll occurs in the stub.
This path adds two dependent loads and an indirect jump for closures.
Ordinary named calls retain their existing sequence.

A body that consumes an environment begins with `:environment dst`,
where the first nonargument home follows any tagged argument count.
Both emitters spill the environment there before the first possible
poll and before a rest helper can destroy the callable register.
[Mixed-tier probes](../../tests/closures.lisp) exercise fixed and rest
entries with [moving roots and rebinding](../../tests/targets/closures.rs).

Primitive version 15 adds a two-word cons write to the noncollecting
slot-store helper. Core `:cell-store cell value` passes a tagged cons
and a tagged value with index zero. Publish the inline allocation frontier
before testing the new edge. Update the CAR and dirty the owning card
on old-to-young writes. Instance stores still select by instance tag.
The helper returns a success flag. Lisp retains the assigned value.

## Movable symbols

Primitive version 16 introduced symbol layout 2 in the instance allocator.
Pass two tagged arguments, the private name string and the canonical
home package name or NIL. A mapped poll precedes allocation. The first
four words are the header, raw linkage address, name and home. Preserve the
two-word pinned symbol prefix so computed calls use the same offsets.
Initialize linkage to zero for an undefined function. Trace the name and home.
Exclude symbols from vector reads and writes despite the shared
heap tag. The identity hash follows forwarding through both collections.

The entry's Lisp registry owns interned symbols and maps them back to
package objects. MAKE-SYMBOL bypasses the registry so unreachable fresh
symbols can die. Installing a function definition on a fresh symbol
remains open.

Primitive version 17 adds a fifth word to each movable symbol, a traced
global value initialized to the unbound marker.
Core `:symbol-cell dst mode symbol [operand]` calls the noncollecting
helper at execution offset 312. Mode 0 reads with a Lisp fallback for
an unbound cell, mode 1 stores and returns the supplied value, and mode
2 clears the binding and returns its symbol. Both emitters check pending
transfer status explicitly because a successful result can be zero.
The target library handles self-valued symbols and translates unbound
reads to UNBOUND-VARIABLE with the original CELL-ERROR-NAME.

Mode 0 resolves pinned symbols through the binding table and global
array. For movable symbols the innermost PROGV binding takes precedence.
Otherwise the noncollecting read checks the six-word symbol header and
loads word 4 with acquire ordering. A global store to that word uses
release ordering after the ordinary write barriers. The header check
and load run without a safepoint, so the object cannot move between them.

Primitive version 18 adds mode 3 to update the printable home. Pass a
canonical package name or NIL. Pinned symbols update their window-local
name record. Movable symbols store through the card barrier at word 3.
Neither operation changes the linkage address or the symbol value.
Lisp owns package identity and decides when a home changes.

Primitive version 19 uses word 5 (former padding) for the movable symbol's
traced property list, initially NIL. Modes 4 and 5 read and write that
list. Pinned symbols use a separate window root per symbol plus one for
NIL. Property lists are independent of dynamic bindings. Modes 6 and 7
store a cons car or cdr with the usual generational barrier. All three
stores return the supplied value. Lisp handles indicator identity, order,
and destructive replacement and removal.

## Installing compiler helpers

Primitive version 25 appends INSTALL-CODE at execution offset 320.
Only a trusted Linux x86-64 cold compiler invocation enables it. The
noncollecting buffer call takes mode zero and two simple vectors. The
first contains tagged octets of a T1 object. The second contains four
vectors in relocation order for callable links, symbols, strings and
literal roots. The result is a callable or a pending transfer. Symbol
cell mode 8 maps a pinned symbol to its active global index and returns
NIL when no such index exists. Index zero is a valid fixnum.

The installer verifies the object before publication, translates each
distinct pool reference to a traced writable slot and uses the native
linker's existing writable-to-executable transition. References preserve
Lisp identity. On failure the published slot count stays unchanged.
The helper arena shares the parent execution, stack and heap. Every
collection enumerates its slots and looks up helper PCs alongside
the original compiler's stack maps. The [helper pool](fasl.md) starts with one
writable page and grows in place. Its code and roots live until the
compiler window is dropped.

The compiler keeps the poll callback armed so an exhausted cons
span can always request evacuation. In pressure mode, polls return
immediately while the cons span has room and the object allocator
has no collection request. Forced evacuation remains available to
the runtime tests.

## Runtime identity

Primitive version 27 adds zero-argument modes 3 and 4 to the process
helper. Mode 4 returns the Cargo package version. Mode 3 returns two
16-digit hexadecimal hashes, first of the running Linux executable
via /proc/self/exe and then of the compiler image payload. The SBCL
preview has no cold image and uses zero for its second half. A CLI
process has one compiler identity shared by macro expansion, the REPL
and compiled code. The executable hash is computed once on request.

These hashes partition the ASDF cache. They do not authenticate or
validate code. Native object loading still checks the ABI versions.

## Linux process environment

Primitive version 26 adds a noncollecting process environment helper
at execution offset 328. Rebuild older objects and cold images. Modes
0, 1 and 2 read, write and remove a key. The argument buffer holds
a tagged string key and, for writes, a tagged string value. The result
is a fresh string or NIL on read, the supplied value on write and NIL
on removal. A read of non-UTF-8 data returns NIL as in Evergreen.
No environment data is serialized into the image by this helper.

The runtime defaults to read-only. Only the single-threaded CLI opts
into process-wide mutation. A future threaded launcher must keep this
disabled until libc and foreign readers can be excluded during writes.

## Linux process working directory

Primitive version 28 extends the process helper at offset 328. Mode 5
takes no arguments and returns a fresh UTF-8 directory namestring with
one trailing slash, or NIL if the OS cannot supply a representable path.
Mode 6 takes one string, returning that string on success or NIL on OS
failure. The Lisp CHDIR wrapper returns T or signals FILE-ERROR with
the requested pathname. Neither operation alters pathname defaults.
Directory changes require their own embedding permission, independent
of environment writes. Only the single-threaded CLI enables both.

## Bootstrap octet input

Primitive version 29 adds synchronous input modes at the same offset.
Mode 7 opens a physical namestring for reading and returns a positive
fixnum handle, -1 for a missing path or NIL on other errors. Mode 8
reads one byte, returning -1 at EOF. Mode 9 reports the byte position
or seeks to its second argument (-1 selects EOF), returning the new
position. Mode 10 closes a handle and returns it. These modes return
NIL on invalid handles or I/O failure. Zero is a valid offset or byte.
Generated code tests the pending transfer field after process calls.

Each window owns its buffered files and issues monotonically increasing
handles. The GC sees only a fixnum in the Lisp stream. Dumping a window
with live inputs fails. CLOSE or dropping the window releases the file.
WITH-OPEN-FILE closes the original stream on normal and non-local exits.
The bootstrap only opens input files of element type (UNSIGNED-BYTE 8).
General character file streams, finalization and scheduler integration
remain separate work.

## Empty directory removal

Primitive version 30 adds mode 11 to the process helper. It accepts
one string, calls the OS empty-directory operation and returns the
string on success or NIL on failure. EGCL-EXT:DELETE-DIRECTORY returns
T or signals FILE-ERROR with the requested pathname. It never enumerates
children or removes a final symlink. Parent components follow normal OS
path resolution. Embedders must explicitly enable directory removal
per window. CHDIR permission alone does not grant it. The CLI enables
removal for user code and compile-time helpers.

## Bootstrap standard streams

Primitive version 31 adds three process modes. Mode 12 takes no
arguments. It reads one UTF-8 line from the same buffered stdin as the
REPL, retaining a final newline when present. The result is a fresh
string, tagged -1 at EOF or NIL for an input error. Modes 13 and 14
write a single string to stdout and stderr respectively. Each flushes
and returns its argument on success or NIL on I/O failure. The Lisp
stream raises STREAM-ERROR for failed transfers. These synchronous
operations share the existing process helper calling convention.

Lisp pairs the initial input and output streams in `*TERMINAL-IO*`.
`*DEBUG-IO*` and `*QUERY-IO*` are synonyms that follow its dynamic
binding. Closing a composite stream leaves its constituents open.
Ordinary character I/O interprets T as the terminal. FORMAT treats
T as standard output. The Lisp input cursor currently retains unread
characters within its window until the line is exhausted.

## Process arguments

Primitive version 32 adds process mode 15 with no operands. It returns
one fresh string containing the process arguments, each terminated by
a NUL, including the program name and any empty arguments. Lisp splits
it into fresh strings and conses for EGCL-EXT:RAW-COMMAND-LINE-ARGUMENTS.
The CLI passes numeric operands before `--` to MAIN. The delimiter and
subsequent arguments remain visible through this function at compile
time and execution. No arguments are cached in a saved core.

Primitive version 33 adds symbol-cell mode 9. Given a pinned symbol
and a generalized boolean selecting its SETF writer, acquire-load the
callable from the current slot. Return NIL for a missing link. The
Lisp library validates function names and signals UNDEFINED-FUNCTION.
Writer links live outside the pinned symbol, leaving the ordinary
symbol call sequence unchanged.

Primitive version 34 adds process mode 16. A simple vector supplies
the program name followed by its arguments. Only a window that enables
subprocess creation may run a child. The bootstrap CLI opts in. The
synchronous Linux adapter closes child stdin, drains both pipes and
returns a traced vector of exit status, stdout and stderr. Signals map
to -1. Output uses UTF-8 with replacement for malformed bytes. Launch
failure or a disabled window returns NIL. The Lisp wrapper handles shell
strings, file errors and multiple values. This bootstrap operation blocks
the calling thread pending scheduler integration.

Primitive version 35 adds symbol-cell modes 10 and 11 for a linked
symbol and its ordinary or SETF slot. Mode 10 publishes a Lisp closure
that signals UNDEFINED-FUNCTION with the original name. Mode 9 reports
NIL while the closure owns the slot. Collection traces the closure
through the slot and rewrites its address without changing the epoch.
Mode 11 publishes a supplied pinned body or restores the original
pinned body if the preceding removal still owns the current epoch.
Both changes use the same invalidation protocol as ordinary publication.
Repeated removal of an unbound name has no effect.

Primitive version 36 adds process mode 17. Given a physical UTF-8
filename, resolve symbolic links and return an absolute string with
a trailing slash for directories. Tagged -1 denotes a missing path.
Other filesystem failures and unrepresentable results return NIL.
A dangling final symlink resolves to the link itself. Mode 18 follows
links and returns the signed Unix modification time in seconds as a
fixnum, or NIL on failure. Lisp handles namestring quoting, defaults,
universal time conversion and FILE-ERROR signaling.

Primitive version 37 adds process mode 19. With directory creation
enabled, create a single physical directory. Return fixnum 1 for a
new directory, fixnum 0 for an existing directory and NIL for failure
or denied access. Lisp walks the path in order and reports FILE-ERROR
for invalid components. The CLI enables creation in its windows.

Primitive version 38 extends the window file table. The CLI enables
file output explicitly. Other embedders must opt in separately from
directory creation. All numeric operands and results are tagged.

* Mode 20 takes a namestring, disposition (0 exclusive, 1 append,
  2 truncate, 3 overwrite) and direction (0 output, 1 bidirectional).
  It creates missing files, with mode 0600 on Unix subject to umask.
  Exclusive creation is atomic. Return a handle on success, -1 on
  exclusive collision and NIL on other errors or denied access.
* Mode 21 writes a string as UTF-8 or one octet to a handle. Return
  the handle on success or NIL on failure. Writes discard read-ahead
  at the logical byte position before updating a bidirectional file.
* Mode 22 reads one UTF-8 scalar from a handle, preserving position
  if the second operand is 1 (peek) and advancing for 0. Return its
  character code, -1 for EOF or NIL on failure.

Position and close use modes 9 and 10. Open files prevent core dumps.
Writes are synchronous. Close releases the handle even on unwind.
The bootstrap implementation does not roll back writes on abort.

Primitive version 39 extends symbol-cell mode 11 to accept pinned
bodies verified and installed by the current compiler arena. Existing
slots retain their epoch and invalidation protocol. For a new name the
arena owns a stationary pair of ordinary and SETF cells until window
teardown. The symbol linkage word points at the ordinary cell. A moving
symbol carries that raw address through evacuation. Only pinned bodies
and zero can occupy these new cells. Mode 10 clears the cell to zero.
A precompiled forward call resolves the definition at invocation time.
Saved function objects keep their original body. Core dumping rejects
arena-created linkage until it can be serialized and relocated.

Primitive version 40 adds process modes 23 and 24. Trusted windows
can enable file management separately from file output. Mode 23
unlinks a physical filename. Mode 24 takes old and new physical
filenames and invokes the OS rename operation. Both return the first
argument on success and NIL on failure. Lisp resolves pathname defaults,
rejects wildcards and returns the three RENAME-FILE values.

INSTALL-CODE with a NIL pool argument now validates a T1 object
without allocating linkage, installing executable code or recording
a body. Return the supplied object on success and NIL for an invalid
object. Normal installation verifies again and checks pool references.

Primitive version 41 adds zero-argument process mode 25. It returns
fixnum 1 for terminal stdin and NIL otherwise.

Primitive version 43 adds process environment mode 26. It reads one
directory and returns NUL-terminated UTF-8 names in a single string,
with a trailing slash for directories. Missing directories return -1
and other failures return NIL. Lisp matches pathname components.

Primitive version 42 repurposes the execution offset 184 helper for
text primitives. Mode 0 writes a diagnostic. Mode 1 copies the bare
or qualified spelling of a symbol. Mode 2 counts a dynamic parse.
Mode 3 records an unsupported control and starts the pending transfer.
The former native unit plan count is zero for ordinary units. A saved
file unit may instead use exactly `#x80000000` to identify an entire
linked unit compiled with non-speculative T2. Other values are invalid.
Literal plans live in the normal traced literal graph. The bit selects
diagnostic and perf labels only. Each body still owns its original
entry and has no speculative fallback. Newly installed helpers have
their own tier information.

Primitive version 44 extends layout 9 to six words including its header.
The five traced slots hold immediate backing storage, fill pointer or
NIL, adjustability, tagged capacity and tagged offset or NIL for owned
storage. A zero offset still denotes displacement. Resolve each array
index against the view capacity before adding its offset. The store
barrier receives the final backing object and physical index. No
interior address survives a poll.

At execution offset 343 a byte records a poll request. On x86-64,
ordinary T1 and assigned T2 polls test this byte before saving roots
and calling the runtime. Allocation pressure, forced collection, an
active recovery route, snapshot capture and scheduler work can request
service. The callback at offset 80 stays armed for cons exhaustion even
when this byte is clear. Inline cons allocation checks the callback
directly after exhausting its span. The preview T2 exit check also uses
the request byte and checks exhaustion separately before storing.

## Packed bit vectors, boxed binary64 and complex numbers

Rebuild older native objects for tag version 4, call version 5 and
primitive version 49. Layout 12 identifies packed bit vectors.
Vector allocation mode 4 accepts a tagged length and a tagged bit.
User instance layouts begin at 13.

Layout 10 identifies a two-word heap object with one untraced
binary64 payload.
The constructor accepts two unsigned 32-bit fixnums, low word first.
Both tiers preserve the inputs across the allocation poll. Extraction
checks the heap tag and layout before reading either half.

Layout 11 uses the heap tag, a three-word logical size and two tagged
fields at offsets 8 and 16. The collector visits both fields and skips
the last alignment word. Neither the element nor the structure store
protocol can modify this object. Construction uses the instance helper
after a mapped poll. The helper can box a widened component and allocate
the pair without an intervening collection.

## Computed dynamic bindings

PROGV evaluates its two lists before installing any binding. Lisp checks
the names and prepares a private simple vector with the supplied value
count followed by symbol/value pairs. Control action 15 pushes a scope
marker followed by bindings in list order. A trailing name gets the
unbound marker, distinct from a supplied NIL. Indexed symbols use the
same binding table as lexical SPECIAL bindings. Fresh symbol records hold
two traced words. An unindexed symbol lookup searches these records
newest first on a cache miss. Each active control chain caches eight
symbol addresses and their binding positions. A zero position denotes
the global cell. Reads and writes always use the current cell contents.
A new binding replaces the cache entry, and removing it on return or
unwind invalidates the entry. Root traversal and execution switches
clear the cache, so the address keys never need tracing.

Control action 16 restores records through the marker while leaving
the saved result packet intact. The transfer dispatcher unwinds the
same records on failure, including partial installation and non-local
exits. A nested cleanup runs before its enclosing bindings are removed.

## Bootstrap real arithmetic

The noncollecting arithmetic helper takes two tagged arguments and a
mode. Modes 0 and 1 add and subtract. Mode 2 divides, moving a negative
denominator sign to the numerator before reduction. Modes 3 and 4
return the numerator and positive denominator, ignoring the second
operand. Primitive version 48 adds mode 5 for multiplication. Multiply
ratio components in signed 128-bit intermediates before reduction.
For two fixnums, untag one operand and multiply it by the other tagged
word. Check signed overflow with IMUL and JO on x86-64. On AArch64
compare SMULH with the sign extension of the low product from MUL.
Lisp handles the argument list and calls the binary primitive for
each product. Rebuild older FASLs before use.

A zero return is valid. Check the execution record for a
pending numeric error on zero divisors, unsupported operands or
unrepresentable results. The pinned bootstrap arena still limits each
ratio component to a signed 64-bit integer and standalone integers
to fixnums.

Primitive version 50 adds mode 6, a three-way real comparison returning
tagged -1, 0 or 1. Non-real inputs signal a type error. Unordered
comparisons signal a numeric error. Compare ratios by cross products.
For a ratio and a finite float, compare the signed fraction against
the binary significand times a power of two. Compare bit lengths before
aligning the operands to avoid overflow or rounding the fraction.
The Lisp library implements argument traversal and relation selection.

With a floating operand, modes 0, 1, 2 and 5 convert both operands
to the wider floating precision and perform a single operation.
On Linux x86-64 and AArch64, enabled [FP traps](conditions.md#floating-point-traps-on-linux-x86-64-and-aarch64)
use the numeric error path. AArch64 reads FPSR after masked arithmetic.
On x86-64, primitive version 51 adds the region accessor
at execution offset 432 (416 before version 53 and 424 in version 53). It returns a per-thread record containing the
start and recovery PCs at 0 and 8, desired and saved MXCSR at 16 and 20,
scalar status at 24 and hardware availability at 28. No calls, yields
or polls are allowed while the record is active. Singles return as
immediates. Double allocation can request collection at the next
poll. No helper collects inside the operation. Modes 3 and 4 remain
rational-only. Regenerate cold images and FASLs after this change.

## Linux x86-64 stack arguments

Through 256 arguments, direct calls push overflow arguments in reverse
order before the register shuffle. Packet calls copy them in order
into an aligned reservation. In both cases argument seven is at
RBP+16 in the callee. The callee checks RCX before accessing any
incoming slots, then copies them into tagged homes before any poll.
The walker skips the original words and alignment padding when
checking the distance between frame pointers, including at host entry.

The return map points immediately after CALL. On calls that may use
stack arguments, LEA restores RSP from RBP before the carry branch.
The loader checks the displacement against the fixed frame size.
Above 256 arguments, RBP+16 holds one tagged vector containing argument
seven onward. RCX still carries the full count. Direct calls use the same
packet path as APPLY and MULTIPLE-VALUE-CALL. The helper at execution
offset 240 packs up to 256 items per invocation. Between chunks the
caller polls with both source packets and the initialized vector prefix
rooted. The execution owns the reusable buffer. The callee checks arity
and copies the payload into homes before any poll or nested call.
Host entry constructs the same layout before entering Lisp.

An entry with optional arguments compares RCX against both bounds before
touching any incoming word. It saves the raw count at RBP minus the frame
size, outside the traced homes. The walker validates that count against
the installed range and derives the padded incoming width from it.
This copy survives calls, polls and tier changes even after the tagged
count used by default forms dies. Omitted register and stack arguments
are never used as Lisp values. Missing stack words are never read.
The collector sees initialized roots throughout default evaluation,
including while an initializer calls another function.

The first optional is absent exactly when the count equals the minimum.
Without a rest or keyword tail, the last optional is present exactly
when the count equals the maximum. If it has no supplied-p variable,
that equality can skip the initializer directly. Intermediate positions
still require an ordered comparison because several arguments can be
absent at once.

For the general `&rest` path, the entry spills the six incoming registers below the frame
for the nonpolling helper at execution offset 248. Only supplied surplus
words enter a traced packet. Above 256 arguments the packet takes
ownership of the packed vector, skipping any positional arguments in it.
The helper returns before the first mapped PC. T2 starts allocation
from homes because the helper clobbers the register arguments.
Optional defaults can make nested calls while the packet is live.
At the rest binding, both compilers drain it backwards into a fresh list,
polling between conses. The packed buffer is reusable after draining.
A transfer discards pending packets through the usual depth restoration.

For x86-64 T1 and assigned T2, an empty suffix can bypass the packet.
The emitter requires a recognizable initial rest-list drain and a prefix
without calls, polls or other packet operations. The positional maximum
must fit a signed byte. The entry skips SAVE-REST when the unsigned
incoming count is at most that maximum. The drain tests the raw count
at the frame bottom again, producing NIL for both POP-VALUE outputs
and skipping the corresponding zero-destination BIND-VALUES restore.
This keeps an outer multiple-value packet intact. Nonempty suffixes
use all three helpers. Key scanning and different drain shapes keep
the ordinary packet protocol.

One- and two-argument live generic entries receive those positions
as optional parameters with supplied flags and a rest tail. The exact
arity path passes positional values directly to the dispatcher. An
applicable lone primary needs no argument list. Missing or surplus
arguments and general method combination still reach the general
dispatcher. An initially empty generic can gain optional parameters
without invalidating previously captured function objects.

## Native dynamic control checkpoint

Linux x86-64 baseline code implements CATCH, THROW and UNWIND-PROTECT
through a per-execution [control chain](../../runtime/src/code/control.rs).
A record captures owner FP, packet depth and a local landing number.
On transfer the frame calls a noncollecting helper to drain only its own
records. The helper returns a landing number to a local branch table or
zero to propagate carry. Plain frames have no dispatcher.

A selected throw carries the top packet. Crossing a record swaps that
packet down over any abandoned consumers. Cleanup replaces its record
in place with the suspended status and selected chain index. Inner
catches can consume new throws without affecting the suspended packet.
An escaping replacement removes the suspended result. Both live packet
words and dynamic tags participate in nursery relocation.

Unmatched throws currently reach the bootstrap adapter as error token 5.
The condition library will supply CONTROL-ERROR dispatch. The EQL subset
handles identical tagged words and numerically equal canonical ratios.
Run `tests/bootstrap/run.sh` and `cargo test --offline --test templates`
for the [shared source](../../tests/bootstrap/control.lisp).

BLOCK and TAGBODY use opaque, process-unique immediate tokens in hidden
tagged homes. Lookup requires a matching live record in this execution.
Each execution reserves disjoint batches of up to 1,024 even tokens
on demand. Unused tokens expire with the execution. The last reservation
can be partial and the issuing counter fails on exhaustion. GO carries a checked tag index,
retains its target record across reentry and polls at the label. RETURN-FROM
consumes its record and delivers a packet. The compiler captures the selected
token in the closure environment and keeps the GO index in Core. Nested
lambdas forward tokens across intermediate bodies. An expired target
takes the invalid-control-transfer exit.

## Bounded binary operations

Primitive version 45 adds four-operand forms to two existing helpers.
PROCESS-ENV mode 8 takes a file handle, a simple octet vector and
tagged start and exclusive end indices. It returns the next index on
success or EOF and NIL on I/O failure. Mode 21 accepts a whole simple
octet vector for binary output. The scalar operations remain available.

INSTALL-CODE accepts a simple octet vector, pools and the same two
bounds. NIL pools still request verification only. The two-argument
compiler path still accepts a simple vector of tagged bytes. The
loader retains the payload and integer offsets across polls. Each
helper checks the storage layout and extent before borrowing bytes
and releases the borrow before returning to managed code.

Primitive version 46 adds ADLER32-BLOCK through INSTALL-CODE mode 1
in the compiler arena. The arguments are a simple octet vector, start,
exclusive end and unsigned 32-bit running state. Indices and state
are fixnums. A valid slice of at most 65,536 bytes returns the updated
state, preserving the input exactly for an empty slice. Invalid input
returns NIL. The helper cannot collect. Lisp carries the vector and
integer state across loop polls. Rebuild images and FASLs for version 46.


Primitive version 47 adds COPY-OCTETS through INSTALL-CODE mode 2.
The arguments are a destination simple octet vector and offset, a
source simple octet vector and offset, and a count up to 4096. All
three numbers must be nonnegative fixnums. Both ranges must fit the
logical lengths. Empty ranges at the end are valid. The helper returns
the destination on success and NIL without mutation on failure.
It snapshots the source block before writing, including for overlap.
Larger transfers poll between blocks in Lisp. Standalone compiled
functions can use mode 2 with only the execution heap. It needs no
installer context and grants no code installation rights. Mode 0 still
requires the trusted installer arena. Rebuild images and FASLs.

Primitive version 70 adds COPY-CHARACTERS through INSTALL-CODE mode 4.
It takes a destination and starting character index, a source and
starting character index, and a count of at most 4,096 characters.
Both spans must fit. Indices and count are nonnegative fixnums.
The source can be a flat Latin-1, BMP or full-width string. The
destination must be a writable full-width string. Pool literals
cannot be destinations. Unsupported layouts and invalid spans
return NIL before writing. Success returns the destination.

The noncollecting helper copies 32-bit lanes with memmove semantics
or widens narrow lanes in memory order. There are no tagged references
in the payload. Larger copies resume in Lisp between blocks and walk
backward when moving a range up within one string. This operation
works without an installer context. Rebuild images and FASLs.

Primitive version 71 adds CTRL_BIND_SYMBOL (17). Resident x86-64
code passes the relocated symbol in RCX and the tagged value in R8
to EXEC_CONTROL. The frame owner stays in RSI. The helper reserves
one record, then installs either an indexed image binding or a movable
symbol binding. CTRL_UNBIND restores either kind. Nonlocal exits
use the same records. No Lisp vector or PROGV group marker is needed.
Explicit PROGV still accepts a packet with a supplied-value count.
Rebuild images and FASLs.

Primitive version 84 adds INSTALL-CODE mode 8 for bounded table updates.
Its seven tagged arguments are the high and low 16-bit halves of the
state, the input index, the iteration counter, the exclusive counter
limit, a simple octet vector and a simple unsigned 16-bit vector.
The first 512 words are 256 high/low pairs. The helper checks the
table's linearity over XOR on each call and processes up to 32,768
bytes. It returns a fixnum with the updated state in bits 0–31 and
the number of bytes consumed in bits 32–47. NIL means no progress,
including when fewer than 1,024 bytes remain or parallel execution
is active. The helper cannot collect and retains no heap pointers.
Rebuild images and FASLs.

Tag version 7 reserves layout 15 for simple unsigned 16-bit vectors.
Instance layouts start at 16. The tagged length is followed by untraced
native-endian 16-bit elements. Primitive version 83 adds allocation mode
6 for these vectors, with a tagged count and a tagged initial value in
[0, 65535]. The literal graph stores each element little-endian.
Rebuild images and FASLs.

Primitive version 82 adds LOGXOR (10) and integer multiplication (11)
to ARITHMETIC and EQUAL-OCTETS (7) to INSTALL-CODE. Mode 11 implements
constant left shifts by multiplying by a power of two. It requires
integer operands and promotes overflow to a bignum.
EQUAL-OCTETS compares up to 4096 bytes of two
flat octet vectors at the same offset. The four tagged arguments are
the two vectors, start and count. It returns fixnum 1 for equal, 2
for different, or NIL to request ordinary element comparison.
Rebuild images and FASLs.

The optional six-argument EQUAL-OCTETS form appends the second
vector's start and a flat octet mask. It compares the selected bits
of the two regions using the first COUNT bytes of the mask. The same
limit and return convention apply. A short mask, invalid span or
unsupported representation returns NIL. Older mode 7 implementations
return NIL for this arity too, so the loader always has a full decode
fallback and the primitive version is unchanged.

Primitive version 81 adds CTRL_BIND_SYMBOLS (21) and CTRL_UNBIND_SPECIALS
(22) on x86-64. For a bind, RCX counts words in the R8 stack array of
alternating tagged names and values (up to 16 pairs). The helper installs
ordinary records in source order without polling. A pending error unwinds
any installed prefix. For an unbind, RCX counts records to restore in
reverse order. Image and movable names may appear in the same group.
Rebuild images and FASLs.

Primitive version 80 adds CTRL_BIND_CURRENT (20) on x86-64. R8 points
to RCX live tagged symbol words on the native stack. The helper reads
up to 32 current values without polling. Success returns a non-NIL
value and installs one ordinary binding per symbol, in order. NIL
requests the original LET* code with no bindings installed. The slow
path handles unbound variables and keyword adoption. Rebuild images
and FASLs.

Primitive version 79 adds key helper mode 5 for MOD of two tagged
fixnums with a nonzero divisor. The result is a tagged fixnum, zero
or of the same sign as the divisor. x86-64 templates inline this
operation. Other targets use the nonallocating helper. Rebuild images
and FASLs.

Primitive version 78 changes the HASH-CHARACTERS multiplier from 9 to
137. The length seed, 32-bit wraparound and result encoding are unchanged.
The Lisp fallback must use the same recurrence as the native helper.
EQUAL tables cache the hash of each key. Rebuild images and FASLs.

Primitive version 77 adds CTRL_TRY_REBIND (19) on x86-64. R8 holds the
PROGV names and RCX holds the input to MAPCAR of SYMBOL-VALUE. When
both refer to the same nonempty list, the runtime can snapshot up to
32 current values before installing any bindings. Only bound heap
symbols before keyword adoption qualify. Success returns the names.
NIL leaves bindings unchanged and requests ordinary Lisp evaluation
using the saved inputs. Pending transfers unwind as for CTRL_PROGV_LISTS.
Rebuild images and FASLs.

Primitive version 76 adds HASH-CHARACTERS through INSTALL-CODE mode 6.
It takes a flat string and a prefix length of up to 4,096 characters.
Starting at the prefix length, multiply by nine and add the character
code modulo 2^32 for each lane. The result is one plus the hash as a
fixnum because zero signals a pending transfer. Invalid spans, longer
strings requested in full and unsupported layouts return NIL for the
Lisp fallback. Rebuild images and FASLs.

Primitive version 75 adds CTRL_PROGV_LISTS (18) on x86-64.
RCX holds the values and R8 holds the validated symbol list or a
vector packet. The runtime publishes the inline cons cursor and
copies at most 32 names and their supplied values to stack storage
using fixed cons bounds without locking the heap. No poll or Lisp call occurs
before installation. A missing value uses the unbound marker.
Longer scopes and other targets retain the vector packet. Both
paths share the scope marker, undo records and CTRL_END_PROGV.
Rebuild images and FASLs.

Primitive version 74 adds mode 13 to the integer operation helper.
It divides two signed fixnums with truncation toward zero and returns
the quotient, promoting the most negative fixnum divided by minus one
to a bignum. The caller checks for zero before entry and computes the
remainder from the original operands. Rebuild images and FASLs.

Primitive version 73 adds EQUAL-CHARACTERS through INSTALL-CODE mode 5.
It takes two strings, each followed by a starting character index,
and a count of at most 4,096 characters. Both ranges must fit the
flat strings and use the same lane width. This includes literals.
The helper returns fixnum one for equal ranges, fixnum two for a
mismatch and NIL for an unsupported layout, mixed widths or invalid
range. The caller handles these cases with CHAR. The helper reads at
most 16 KiB per string without polling or allocating. It requires no
installer context. Rebuild images and FASLs.

Primitive version 49 adds U16LE. Both tiers read an unsigned
little-endian word at a byte offset into a simple octet vector.
The offset must be a nonnegative fixnum and both bytes must fall
within the logical length. Odd offsets are valid. The result is a
fixnum in [0, 65535] on success or NIL on failure. No interior pointer
survives the operation or crosses a poll. FASL readers retain the
two-byte Lisp fallback for other vector layouts and check section
bounds and reference ranges separately. Rebuild images and FASLs.

Primitive version 55 reserves INSTALL-CODE mode 3 (INSTALL-HELPER-MISS)
for the x86-64 worker's speculative helper exits. Rebuild images and
FASLs. The execution descriptor and offset 320 stay unchanged.

The cold path passes the execution in RDI, mode in ESI, an instruction
address inside the running helper in RDX and the Core operation ID in
ECX (zero for an entry miss or an unspecified site). The upper 32 bits
of RCX are zero for fixnum and octet guards, one for double arithmetic,
two for a simple-vector guard, three for a structure guard and four
for an unsigned 16-bit vector guard. An older
runtime treats the wider value as an unspecified site and disables
retry. The operation and the T1 resume point can differ when a pure
arithmetic sequence takes one sample for the whole sequence.
The runtime handles this mode before constructing an argument slice. It treats the
address as an integer lookup key and never dereferences it. The call
cannot collect, signal, enter Lisp or retire executable memory. An
entry guard materializes any deferred argument homes before this call.
An arithmetic exit first undoes destructive arithmetic and restores tagged homes, including
any holes required by the T1 walker. The normal deopt sequence then
counts the exit and resumes the original T1 operation.
