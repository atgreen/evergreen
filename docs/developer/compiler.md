# Compiler and runtime plan

## Decisions and alternatives

Keep most of EGCL in Common Lisp. SBCL hosts the cross-compiler until
EGCL can compile the same sources. Lisp owns language semantics, macro
expansion, layout descriptions, the optimizer, native instruction
selection and the standard library. Rust owns memory management, stack
and thread mechanisms, verified code installation, platform access and
host boundaries. Add a Rust primitive when Lisp needs one of these
mechanisms. Keep its interface independent of the Lisp feature using it.
For example, the collector needs a layout ID and a description of traced
slots. Constructor defaults and inheritance belong to Lisp.

The [structure bootstrap](bootstrap.md#structure-bootstrap) applies
this boundary to the records that implement the compiler itself.

Use [one native stack per fiber shared by Rust and Lisp](concurrency.md) and one general entry per callable. Managed frames for every call would simplify suspension but add work on every edge. Specialized public entries complicate redefinition and mix tiers at exactly the point where performance matters. Keep specialization inside a body. Start with cooperative collection, explicit transfer returns and synchronous forced compilation. The integrated system requires a dedicated T2 native thread and deterministic version-race tests. No interpreter fallback, no dependence on an optimizing pass for language semantics.

## Ownership and proposed interfaces

Paths below describe the intended implementation. Rust signatures omit module qualification. Lisp signatures name return values after the arrow. All on-disk offsets are little-endian integers, never host pointers.

| Owner | Interface and invariant |
|---|---|
| abi/schema.sexp | Single source for tags, object offsets, register masks, map kinds, primitive IDs and version. Generate Rust constants, Lisp constants and assembly offsets. Build fails on disagreement. |
| runtime/src/verify.rs | `verify(module: &[u8], target: Target) -> Result<VerifiedModule, LoadError>` checks lengths, relocations, entry ranges, masks, maps and required versions. Accept trusted compiler output only. This is no sandbox for arbitrary machine code. |
| runtime/src/code.rs | `install(module: VerifiedModule, heap: &mut Heap) -> Result<CodeId, LoadError>` roots literals, resolves imports, fixes up writable pages, seals RX, then publishes metadata and entries. Roll back on any failure before publication. |
| runtime/src/entry.S | `enter(exec, callable_handle, count, argv_handles, result_handle) -> HostStatus` is the outer host trampoline. Probe assembly also implements an independent caller and callee. |
| runtime/src/heap.rs | `allocate(exec: &mut Execution, kind: Kind, words: usize) -> Result<Handle, Fault>` returns a rooted handle. All references surviving a collecting operation use registered homes. |
| runtime/src/walk.rs | `walk(cursor: Cursor, visit: impl FnMut(RootSlot)) -> Result<(), MapError>` visits writable roots. Missing metadata stops execution before moving any object. |
| runtime/src/control.rs | `select_exit(exec: &mut Execution, target: TargetId, packet: PacketId) -> Result<(), Fault>` validates and roots a transfer. Generated Lisp landing blocks own cleanup calls. |
| compiler/front.lisp | `(lower form environment source) → core-function, diagnostics` resolves namespace and binding IDs, annotates value context and effects. |
| compiler/template.lisp | `(emit-baseline core target) → code-object` emits bytes and side tables together. |
| compiler/assign.lisp | `(build-assigned-machine core definition revision) → machine`. The target bridge in compiler/assigned-*.lisp emits its code object for the identical installer. |
| lisp/control.lisp and lisp/conditions.lisp | Dynamic binding operators, condition hierarchy, handler search, restarts, debugger and retry macros. Expose the standard Common Lisp interface. |
| runtime/src/policy.rs | `publish(definition: DefinitionId, expected: Version, body: CodeId) -> PublishResult` checks definition and version atomically under the installation lock. |

## Representation and execution

Before freezing heap layouts or store templates, apply the [extension contracts](extensions.md) for callable instances, weak slots and atomic mutation. Reserve package identity and source origins in core and FASL metadata.

Follow the [representation contract](representation.md) for four-bit pointer tags, signed 63-bit fixnums, list-compatible NIL, immediate binary32, stable side hashes, 32-bit layout IDs, derived pointer restrictions and strict floating point. Conses occupy 16 bytes in dedicated spans. A callable holds a header, native entry, tagged environment and raw version. [Moving closures](abi.md#moving-closures) also reference the pinned body descriptor. Binding cells are stable roots for current callables. Closures may share code while retaining distinct environments. Redefinition creates a new definition and replaces the binding. Promotion patches the applicable callable entry directly. Constants use traced pools. Keep mutable captured variables in shared cells. Immutable captures may be copied. Preserve identity across serialization, including cycles and uninterned symbols.

Use a single mutator for the first heap probe only. Require multiple workers and parked-fiber scanning for R3. Use a [copying nursery, old mark/sweep and card marking](concurrency.md) from the first real heap. Make the barrier part of the store operation in both tiers. Root construction in progress, including cyclic literals. Use handles at Rust boundaries, with no borrowed heap references across allocation or callback. Keep dynamic special bindings execution-local with fast indexed lookup and undo logs. Native workers schedule many executions. Shared code publication must not embed thread-specific addresses. Lock ordering is installation then metadata then heap, with no Lisp callbacks or safepoint waits while holding these locks.

## Bootstrap and language pipeline

The [bootstrap contract](bootstrap.md) defines the reader, host symbol facade, dependency graphs, compiler macros, compile-time helpers and equality tests. Settle these before backend assumptions leak into expansion.

1. In SBCL, read target forms with real symbols in private packages. Compile target expander sources and helpers to host functions for immediate use. Emit their target definitions according to phase. Build host prerequisites independently of target load order.
2. Run shared lowering, compiler macros, source transforms and cross-file inline imports before template emission. Keep lexical declarations, explicit effects and source identities in core. Native EVAL, COMPILE and COMPILE-FILE share the pipeline. Report warnings, style warnings and failure values separately.
3. Emit [native FASLs containing core IR](fasl.md). Load them through native cold-init in a host-constructed stage-1 image. Recompile the same sources on eg2 to produce stage 2. Compare canonical SBCL-hosted eg2 output against eg2-hosted output. Test repeatability separately.
4. Save images only at quiescence with relocatable code references, explicit resource reopen hooks and optimized compiler bodies free of speculative process dependencies.

## Executable Core contract

[core.lisp](../../compiler/core.lisp) defines the current operation vocabulary
in Lisp. Each row declares home and immediate positions, effect ordering,
result shape, normal control flow, saved packet use, mapped calls and
lowering support. Descriptor arguments are opaque to the graph builder.
The shared front end resolves their language semantics. T1 checks its
emitted maps against the contract. SSA decodes operands before assigning
outputs, including when the source and destination are the same home.
The canonical-home oracle encodes the result through the same roles.

On Linux x86-64, CAR, CDR, CHAR-CODE, CODE-CHAR, SVREF, AREF, CHAR, SCHAR
and indexed stores accept a final optional `:failure-slot`.
Whole units attach it after library discovery, including to first-class
primitive adapters. Resident helper compilation uses a body-local link.
An isolated unit with no condition library retains the runtime error exit.
Slot zero is valid. This immediate is independent of the home count.

T1 and assigned T2 branch on the existing tag and range checks. A miss
stub shared by source register and slot forwards the original value to
the Lisp type-error routine. It has a GC return map and no resumable
after-call point. A handler can transfer to a dynamic landing pad in
the caller. This exceptional call uses full frame maps. Sparse return
masks remain restricted to bodies without these operations.

| Source construct | Core representation |
|---|---|
| APPLY, MULTIPLE-VALUE-CALL | Save and extend packets, pack arguments, combine with an optional dispatch slot |
| &KEY and &REST | Entry packet, POP-VALUE for the value and presence flag, BIND-VALUES to consume |
| DEFSTRUCT, vectors and hash tables | STRUCTURE, KEY-CALL and VECTOR-CALL descriptors, checked AREF, SVREF and ARRAY-SIZE |
| Multiple values | SAVE-VALUES, SAVE-CALL, BIND-VALUES, NTH-VALUE, RETURN-SAVED, FORWARD-CALL |

Every T1 operation has a before PC. A returning call also has an
after-call PC once the primary or packet has been published. Forwarding
has a call map only. COMBINE-VALUES with a NIL slot combines packets
locally. Slot zero invokes a callee. CONS has a slow allocation poll.
The general graph models dynamic CATCH and UNWIND-PROTECT landings
and lexical BLOCK and TAGBODY targets through
[exceptional successors](tiering.md#local-transfer-edges). The older
preview T2 declines both categories.
The preview checks the entire forced T2 unit before writing any output.
A known unsupported site signals T2-DECLINE with function, ID and opcode.
An unknown opcode is a compiler error. See the [contract checks](../../tests/core.lisp).

## Local GO and RETURN-FROM

The shared front end runs `lower-local-exits` after resolving closure
captures and before reusing any homes. A fresh BLOCK or TAGBODY owns a
unique token home. The pass keeps a stack of enclosing scopes and records
the saved-value packet depth at entry. Branches and control landings
carry that depth to labels. A transfer ends the current fallthrough.

At the matching pop, inner targets have already been considered. Remove
the push and pop only if the token was never captured and every reference
can jump directly. A GO must arrive with exactly the original packet
depth. Its destination remains the original tag label, including its
poll. A RETURN-FROM must deliver exactly one extra packet, which can
hold zero, one or many values. It jumps to the block landing after the
removed pop. The ordinary receiving code consumes the packet.

An intervening special binding, PROGV, CATCH, cleanup or surviving
lexical target requires runtime unwinding. So does a transfer that would
discard another saved packet. Captured targets retain their tokens, and
imported references have no local owner. The decision is per target.
Keeping one exit dynamic keeps all exits to that target dynamic.

After local lowering, `forward-local-results` scans Core backwards.
If only labels and unconditional forward jumps separate the producer
from RETURN-SAVED, SAVE-VALUES becomes RETURN and SAVE-CALL becomes
FORWARD-CALL. The call still resolves the current definition and
returns its actual count. No temporary packet is needed on this edge.
Leave shared landing labels in place for other predecessors. Stop
at any other instruction, including a poll, cleanup, binding change
or use of the results. For example, an early return of five values
can bypass the shared block exit, while the same block in argument
position still needs its primary-value consumer.

When lowering a primary result or MULTIPLE-VALUE-BIND, inspect the
last operation before allocating any code for the consumer. If it is
SAVE-VALUES, all the expressions have already run in order, including
unused ones. Replace that save and the adjacent binding with copies
into fresh homes and NIL for any missing values. For example,
`(multiple-value-bind (a b) (values x) ...)` copies x into a and
sets b to NIL. The fresh homes cannot overwrite later sources. Even
a label prevents this rewrite because a second producer may enter
there. Enclosing saved results stay on the packet stack.

## Escape analysis and scalar replacement

The shared front end finds fresh CONS results and ordinary rest parameters
without a `DYNAMIC-EXTENT` declaration. It indexes reads and writes of
lexical slots after closure conversion. A copy connects two slots, including
a copy on a branch edge. For example,

```lisp
(defun join (flag x y)
  (let* ((p (if flag (cons x y) (cons y x)))
         (alias p))
    (values (car alias) (cdr p))))
```

Both branches create a fresh pair. The only observations of that pair
are its fields. The compiler replaces the pair with two tagged values,
copying both at each assignment so a loop can carry them independently.
When only one field is needed, it reuses the original slot. The expressions
that compute both fields still run in order.

Every incoming definition in a group must be a fresh pair or another
copy in the group. Replace one constructor above with an argument and
the proof fails. Capture, mutation, an explicit identity test and FFI
calls keep the entire group on the heap. Terminal escapes and named
calls have the additional proofs below.

For rest lists, each slot names a suffix of the incoming packet. A copy
preserves the offset and CDR advances it. All paths reaching a slot must
agree on the offset. CAR then reads a tagged argument, with missing
arguments padded with NIL. Packed calls store arguments beyond the first
six separately, so the pass limits projections to the register prefix
after positional parameters. Keyword scanning retains its normal path.

Single-use local functions have a separate, narrower proof. A FLET
function or lambda bound by LET can become parallel argument bindings
when the only use is an immediate call at the definition scope, with
required parameters, simple atomic arguments and no declaration other
than optional `DYNAMIC-EXTENT`. Named functions keep their implicit block.
General higher-order calls still use closures.

A closed group of required-argument LABELS functions can share one
continuation. The shared front end proves this directly on the source
tree. The group body is one direct call and every local reference must
be a direct call in tail position, including either arm of an IF. No
jump crosses an intervening binding or cleanup. The outer block
encloses all the generated entries and receives every normal return.

For each local destination, assign private slots in argument evaluation
order, then jump to its tag. Bind the original parameters from those
slots in a fresh LET. Thus a swap reads both old arguments, functions
can have different arities, and an assignment in one argument is visible
to the next. RETURN-FROM the shared block preserves multiple values.
Backedges use the ordinary TAGBODY poll and recovery machinery.

The proof admits only known binding-free expressions and declines the
whole group on an unrecognized form. It never invokes an expander to
discover references. Optional arguments, declarations, special parameters,
explicit returns from implicit function blocks, escaping functions and
non-tail calls keep the ordinary closure path. See the
[local recursion study](../../bench/arithmetic/README.md#local-tail-calls).

These rewrites precede both tiers' frame construction. GC, unwinding,
deoptimization and OSR see ordinary tagged values. The INFERRED test in
`tests/preview/extent.lisp` carries a projected pair through loop entry
and repeated deoptimizations when arithmetic encounters a fraction.

### Partial escape and deoptimization

For a single constructor and immutable aliases, the compiler can delay
allocation until a terminal use on one branch. For example,

```lisp
(defun partial (n step expose)
  (let* ((p (cons step n)) (alias p) (sum 0))
    (dotimes (i n) (setq sum (+ sum (car p))))
    (if (eq expose 1) (values p alias sum) (+ sum (cdr alias)))))
```

The constructor becomes two field snapshots. CAR and CDR read the
snapshots. The exposing arm builds one pair and shares it across all
aliases. The other arm allocates nothing for the pair. Both T1 and T2
use the rewritten Core. When a guard fails inside the loop, ordinary
recovery moves restore the fields and T1 executes the materialization
only if control reaches it. No raw address crosses a poll or OSR. A
second escape site, mutable alias or unsupported observer prevents
this transformation. A terminal call with local landing pads also
keeps the heap allocation.

### Bounded rest lists in the x86-64 compiler

After direct projections, a remaining `&rest` list declared
`dynamic-extent` can use a fixed area at the bottom of a tagged frame.
The compiler follows all copies and suffixes, including loop-carried
cursors. Only traversal, type checks, length and field reads are safe.
A returned tail, mutation, capture or unknown call keeps the heap path.
APPEND-OCTETS expands inside OCTETS and the local EMIT function so the
compiler can check their traversals without assuming a global binding
will remain unchanged.

The unprofiled T1 seed compiler and frozen T2 emitter use this proof
before serialization. Retained library Core records the site, so a live
T2 entry of a saved function can use the area too, but only when its
code has no exit to T1: an exit shrinks the frame to the T1 size and
would drop cells that live homes still point to. Such a body is emitted
again with the heap list. The `#'+` and `#'-` adapters declare their
rest list this way. OSR pairs and profiled entries keep the ordinary
representation. The original
argument count stays outside the tagged range. Up to 12 surplus
arguments use 192 bytes of initialized pair storage, plus alignment
padding if necessary. Larger calls use the original heap loop for the
whole list. The walker traces every CAR and CDR across calls and polls.
Both return and nonlocal exit discard the area with its owning frame.

An instrumented T1 rebuild of a fixed compiler input recorded 1,063,994
stack cells in OCTETS and 413,595 in the local emitter. A separate
four-pair comparison on CPU 4 with the same compiler source and identical
output measured median invocation CPU times of 6,074 ms with heap lists
and 6,152 ms with stack lists. This is an allocation saving only.

### Guarded pair readers on x86-64

`tests/preview/borrow.lisp` contains this example.

```lisp
(defun pair-fields (pair) (values (car pair) (cdr pair)))
(defun borrow (x y) (let ((p (cons x y))) (pair-fields p)))
```

T2 checks fixed-arity wrappers that pass a fresh pair to a single
named reader. A single-argument reader must read its fields
directly and return one to three field values. Copies of a field are
allowed. Pair readers may poll. Calls, stores, address returns and other operations
fail the proof. A single-result reader can be replaced by its field
unless NOTINLINE applies. A multiple-result or NOTINLINE reader gets
a real call with a temporary stack pair. Both paths guard the binding.

```asm
mov r11,[current_binding]
cmp r11,[expected_callable]
jne miss                   ; restore fields and resume T1 before CONS
; Save this exact callable and load the fields into RDI and RSI.
push rsi                   ; CDR
push rdi                   ; CAR
lea rdi,[rsp+1]            ; list tag
mov ecx,1
; Load and check the saved callable.
call qword [rax+5]
lea rsp,[rbp-30h]          ; discard pair before testing carry
```

A noncollecting reader uses 16 bytes below the fixed frame. When the
pair reader polls, T2 always preserves the call and reserves an aligned
pair at the bottom of the fixed frame, after all spills. The prologue
clears the extra tagged homes. The dense return map keeps both fields
visible to the walker while the caller is suspended. The stack address
stays fixed while a collection rewrites the heap references inside it. The ordinary indirect call
map and stack restoration cover both return paths. A guard miss uses
the original constructor, so a redefined callee can retain the pair.
The owner checks the linked definition, revision, slot and epoch before
publication. The worker only reads retained Core. Prebuilt release
bodies without T1 fallback do not use this specialization.

T2 also handles wrappers passing the **same** fresh pair to every
argument of a fixed two- to six-argument reader. For example,
`tests/preview/extent.lisp` contains

```lisp
(defun observe (p q) (values (eq p q) (car q)))
(defun opaque (x)
  (let ((p (cons x nil)))
    (declare (dynamic-extent p))
    (observe p p)))
```

After checking the binding, the assigned x86-64 code in OPAQUE builds
one pair in the traced frame and passes its tagged address twice.

```asm
mov [rsp],rdi
mov [rsp+8],rsi
lea rdi,[rsp+1]
mov rsi,rdi
mov ecx,2
```

This path preserves the real call and forwards its values. The caller
proves every actual is a copy of the constructor result. The callee may
compare identities, branch, copy, load constants, poll and project fields
directly from unchanged parameters. Any home reachable by copies from a
formal is a possible alias, including through joins and backedges. No
return value or argument to a nested call may be such an alias. For a
computed FUNCALL, the designator and every input to its function test
and symbol lookup must also be independent of the pair. This lets a
callback retain a field without exposing a stack address.
A field cannot contain the new pair because both fields predate it and
the reader cannot store into it. The reader may pass a field or an
independent value to another function. The suspended caller keeps both
fields rooted while that function runs, including during collection.
The reader still executes its calls and may unwind normally. Unknown
readers, mutation, hashing the pair and passing it to foreign code
preclude borrowing. A declaration alone never authorizes exposing a
frame address to arbitrary code.

The native fixtures measure 16 bytes per T1 construction and zero in
the guarded T2 path. They force moving collections and then replace the
reader with a function returning two aliases. A guard miss rebuilds the
pair once on the heap and preserves EQ identity.

The ordinary x86-64 background compiler also checks terminal calls
to named readers with one to six copies of a fresh pair. The owner
checks retained Core for the current binding and pins that callable
on the compilation ticket. The worker gets a local import slot and
rechecks the caller shape. Both analyses can skip an unreachable
implicit DEFUN landing. A branch targeting the landing prevents
that simplification. Publication validates the pinned reader and
patches the guard to read the live cell. On a miss the caller restores
the constructor inputs and resumes T1 before CONS.

To measure the default build, define OBSERVE and OPAQUE above and
run this driver in the REPL.

```lisp
(defun drive (n)
  (let ((s 0))
    (dotimes (i n s)
      (multiple-value-bind (same x) (opaque i)
        (incf s (if same x -1))))))
```

On Linux x86-64, Core Ultra 7 255H, CPU 4, compare c321be8c4 with the
new compiler in 21 randomized blocks of fresh processes. Time 1,024
iterations in T1, then run batches of 30,000 with 10 ms sleeps until
all three functions report tier 2. Warm up with a million iterations.
Time ten million with GET-INTERNAL-RUN-TIME, check 49,999,995,000,000
and verify the tiers again. T1 medians were 14.65 CPU ns per call
on both builds. T2 fell from 6.21 to 3.21 with a median paired ratio
of 0.541 (95% bootstrap interval 0.512 to 0.551, 10,000 resamples,
seed 4321). Moving LEA from offset 1 to 17 modulo 64 by inserting
16 NOPs before the guard gave 3.19 ns. OPAQUE grew from 341 to 406
bytes. A separate 1,000-call probe allocated 16,000 bytes before and
zero after. An independent SBCL 2.6.10 control with speed 3, safety 1,
debug 0 used two pushes and measured 3.40 ns with zero bytes consed
over the timed loop (median of 21 processes).

The background worker can also pass unchanged caller parameters
alongside the pair. For example, replace the two definitions with

```lisp
(defun observe (p v q) (values (eq p q) v (car p)))
(defun opaque (x)
  (let ((p (cons x nil)))
    (declare (dynamic-extent p))
    (observe p x p)))
```

The owner tracks which arguments name the pair. Only these positions
may be projected with CAR or CDR. A reader can return V because it
predates the fresh pair. Returning P, Q or a copy of either requires
heap allocation. On a guard hit the caller saves both fields in the
traced frame before arranging the arguments. LEA then writes the same
tagged address to RDI and RDX, leaving V in RSI. A miss still resumes
at the original constructor.

With the same driver and protocol, baseline 12145e1c6 took 9.32 CPU ns
per step in T2 and allocated 16,000 bytes per 1,000 calls. The mixed
call took 3.76 ns and allocated zero (median paired ratio 0.419,
95% bootstrap interval 0.392 to 0.433). Moving the two LEAs from
offsets 26 and 31 to 42 and 47 modulo 64 gave 3.93 ns. The wrapper
grew from 367 to 433 bytes. T1 medians were 15.63 and 14.65 ns.
The separate SBCL control took 4.25 ns and allocated zero.

### Replacing private pair updates with field values

T2 can sometimes remove both the pair and the call. In this example
P and Q refer to the same fresh pair, so the second result is V.

```lisp
(defun observe (p v q)
  (setf (cdr p) v)
  (values (car q) (cdr q)))

(defun opaque (x)
  (let ((p (cons x nil)))
    (declare (dynamic-extent p))
    (observe p x p)))
```

The owner tracks CAR and CDR as two caller homes. A copy of a field
keeps its previous value when a later write changes the field. A copy
of the pair sees the change. For SETF, the CONSP test of the fresh
pair succeeds, so the owner can skip the error arm. Only forward
jumps and known tests are followed, with a limit of 64 operations in
the callee. A poll or an unknown effect on that path ends the proof.

All one to three results must come from the constructor inputs or
unchanged caller parameters. The worker checks these home numbers
and emits a binding guard before returning the values directly. No
pair address reaches the runtime store or its write barrier. Returning
the modified pair, writing into a caller-owned cell or declaring the
writer NOTINLINE preserves the call and heap allocation. Rebinding
the writer resumes T1 with the original field values before CONS.

For this variant, use the same DRIVE protocol as above. After the T1
measurement, train the writer directly before training the driver so
the original callee can also reach T2.

```lisp
(let ((p (cons 1 nil)))
  (dotimes (i 100000) (observe p i p)))
```

Against 097ac24f8, T1 measured 19.53 CPU ns per step on both builds.
T2 fell from 11.65 to 1.97 ns (median paired ratio 0.184, 95% bootstrap
interval 0.173 to 0.185). Moving the guard from offset 26 to 42 modulo
64 gave 2.35 ns. OPAQUE shrank from 367 to 267 bytes. Allocation for
1,000 calls fell from 16,000 bytes to zero. The independent SBCL
control measured 3.61 ns and zero allocated bytes.

### Inspecting the borrowing path

To inspect the generated code, run the following after building.

```sh
target/release/egcl-bootstrap --tier allocated --entry borrow \
  --disassemble --script tests/preview/borrow.lisp
EGCL_DUMP_PROMOTIONS=1 target/release/egcl-bootstrap --tier auto \
  --trace --entry heat --script tests/preview/borrow.lisp 3000 --next 10
```

### Temporary vectors and nested fields

In `tests/preview/aggregate.lisp`, NESTED-FIELDS constructs a vector
containing two pairs and reads one field from each.

```lisp
(let* ((v (vector (cons x y) (cons y x)))
       (alias v))
  (values (car (svref v 0)) (car (aref alias 1))))
```

The shared Core pass checks every use of every alias. With stable
element homes and constant in-bounds reads it replaces the accesses
with copies, then repeats the analysis to expose child objects. It
peels up to four vector layers before the pair pass. Argument effects
and polls remain in order. Unknown indices, mutation, escaping aliases
and loops prevent the rewrite. For fixed fills up to 1024 elements
the pass also handles simple strings, bit vectors and octet vectors
when the initializer is known valid. The limit bounds optimization
eligibility and does not change the language's array size limit.

On x86-64 a separate T2 path handles a real call to a one-argument
reader using constant SVREF indices. For one to six VECTOR arguments
it uses the same binding guard and pre-constructor exit as the pair
reader. A single result can use a field directly. For multiple results
or NOTINLINE, push the elements in reverse order, the tagged length
and the normal header. Pad odd lengths before pushing any elements.
The tagged address remains valid only through the proven leaf call.
For constant valid initializers, this path can also lend up to 32 bytes
of raw payload, enough for eight 32-bit characters, 32 octets or 256
bits. AREF works for all three and CHAR or SCHAR for strings. The leaf
must prove each index valid and cannot poll. Padding and the raw payload
stay outside the tagged homes. A single projected element can reuse the
initial value directly. If the reader changes, resume T1 at the original
constructor, including its normal allocator and checks.

The x86-64 assigned body of NESTED-FIELDS shrank from 993 to 203 bytes
relative to 924c8b657. A disposable instrumented release counted vector
and buffer constructors at lowering and successful scalar replacements.
Compiling Babel and its dependencies from source saw 71 sites and zero
replacements. A cached load saw no constructors. Compiling the aggregate
fixture in each process gave four replacements among nine sites.
These are compile-time counts. They establish no Babel speedup.

### Pair-reader measurements

On one x86-64 Linux machine, the loop in `borrow.lisp` took a median
8.90 ns per iteration on `ea79c06bb` and 6.85 ns with the stack call.
Replacing `(borrow i n)` with `(reader i n)` gave 8.52 and 4.94 ns.
The loop includes the addition and caller overhead. Each run pinned
the script driver to CPU 2, used the auto command above with 3000
warmup calls, then appended `--next 200000` thirteen times. Discard
the first 200000-iteration run while HEAT promotes and divide each
remaining `invoke-cpu-ns` by 200000. Both versions produced 19999900000.

These small probes exercise the optimization on every iteration. An
instrumented ordinary image reported no terminal pair materializations
or guarded reader compilations while loading Babel from source or cache.
The positive control `extent.lisp` triggered two materializations during
compilation. No Babel speedup follows from the loop measurements.

### x86-64 allocation check

Remove the `(declare (dynamic-extent ...))` lines in a copy of
`tests/preview/extent.lisp`. Run `target/release/egcl-bootstrap --tier
allocated --entry prefix --disassemble --script /tmp/extent.lisp`
with each entry below. Compare against main at `ea79c06bb`, which
required the declarations. A cons site advances the nursery cursor
with `add qword [r15+28h],10h`. One site in a loop can allocate many
pairs. The byte counts measure entry code size.

| Entry | T2 bytes before | T2 bytes after | Cons sites before → after |
|---|---:|---:|---:|
| PREFIX | 480 | 260 | 1 → 0 |
| PAIR | 318 | 150 | 1 → 0 |
| LOCAL | 657 | 205 | 2 → 0 |
| CLOSED | 657 | 190 | 2 → 0 |
| OPAQUE | 284 | 284 | 1 → 1 |

With the declarations, SBCL 2.6.10 at speed 3, safety 1, debug 0
reported zero bytes consed over a million warmed calls to each entry
with fixnums. Its OPAQUE uses two pushes for a stack pair. The earlier
EGCL measurement predates the guarded reader optimization above.

## Baseline algorithm

Core is a compact arena of blocks, typed operands and explicit edges. Each operation records source span, value context (discard, primary, fixed count, all), exceptional successor and effect flags (allocate, call, signal, mutate, transfer). Required forms reduce to constants, reads, writes, bind/unbind, closure creation, branches, calls, result packing, dynamic record operations, landing blocks, polls and returns. Preserve left-to-right evaluation. One shared core feeds both tiers. The baseline never executes this representation.

Use a linear preparation scan for labels, use counts, frame slots, maximum outgoing size and dynamic obligations. Reserve homes for values live across joins. Emit machine bytes in block order from prevalidated templates indexed by operation, operand locations and result context. Templates declare inputs, outputs, clobbers, flags, scratch, poll points, relocations and slow edges. Generate fixed-width branch fixups first. Batch text sealing by compilation unit. Avoid per-op allocation, global SSA, repeated decoding and instruction selection searches. Verify maps and patches before installation.

Keep a small register cache with next local use, dirty bits and canonical stack homes. Prefer the destination already holding a dying operand. Evict a dead value first, then the farthest next use. At a join reconcile with the declared block homes. Spill or rematerialize all values needed after a call. All allocatable Lisp registers are volatile. Use the same parallel-move resolver for entry, call, join and tail moves. Spill rooted values before collecting slow edges. Every exceptional successor has its own live set. Unwind-visible variables remain recoverable even when dead on the normal edge.

For `(defun bump (x) (+ x 1))` check count, test fixnum tag, add tagged 2 in a temporary and branch on overflow. Fast return sets primary and count then sets normal status. Slow addition sees the original x and tagged one, supports bignums and type errors and returns through the same convention. Only use this expansion when the standard operator binding permits it. For `(multiple-value-prog1 (f x) (g))` call f, branch on transfer, preserve a packet, call g, discard its results, restore the packet. If g exits nonlocally drop the saved packet. Test both with a forced poll at every legal site.

## Optimization and replacement

Use [shared approximate heat](tiering.md) for entry and backedge counts, threshold crossing to a cold queue and a deterministic force/disable mode. Start experiments at 1024 entries or 16384 backedges. Sample types only at enabled sites. Measure instrumentation overhead separately. Deduplicate by definition and version. Cap queued jobs and compiled bytes. On budget exhaustion continue running the baseline. A failed optimization leaves the original entry untouched and records its reason.

T2 requires [speculative SSA, deoptimization and on-stack replacement](tiering.md). Every speculative exit has a verified native baseline continuation. Every eligible hot loop can enter optimized code within its current invocation. Ordinary entry replacement remains the path for future calls. Keep OSR imports and recovery labels private to the runtime.

Build SSA with explicit value counts, control, effects and exceptional edges. Infer types and ranges, specialize arithmetic and arrays, inline guarded callees, fold pure operations, eliminate dead code and use linear scan allocation. Verify reconstruction state after each transformation. Respect NOTINLINE, debug policy, function identity and dynamic scope. Include loop ID and assumption set in compilation job keys. Keep the matching baseline body alive while any optimized activation can resume it.

## Milestones and exit criteria

The live dependencies are in Beads. Engineering experiments may use a subset of the language. The first public system must meet all integrated requirements.

| Decision | Required evidence |
|---|---|
| First native call, eg2-2ec.1 → .2 | Minimum schema, x86-64 register and overflow call between independently assembled bodies, result and transfer checks. No SSA dependency. |
| Early performance, .2 → .5 → eg2-dik.1 → eg2-y5o | Use host lowering for DEFUN, LET, IF, LOOP, FUNCALL, fixnums and conses. Emit templates, then real SSA with one guarded global inline, checked arithmetic and one post-effect recovery path. Measure the [performance thesis](validation.md) before broadening the system. |
| Baseline core, eg2-2ec.10 | Require .9 and .11 covering native probes, emission cost, moving roots, transfer primitives and synthetic resume. Independent of the optimizer, condition library, fibers and tooling. |
| R1 compiler preview, eg2-581 | Linux x86-64 after eg2-y5o and the baseline core pass. Expose the supported subset and forced tiers. |
| R2 developer system, eg2-amd | Host-built cold image, self-build comparison, full conditions, debugger metadata, native FASLs and measured first-use parity on Linux x86-64. |
| R3 adaptive Linux, eg2-34g | Both Linux architectures, automatic optimization, precise deopt and OSR, workers, fibers, asynchronous I/O, inspection and profiling. |
| R4 distribution, eg2-rt5 | Static musl builds, Windows x64, FFI and CFFI, repeat platform and load gates for each shipped target. |
| R5 ecosystem, eg2-uvp | Language conformance dispositions, application delivery, library and editor integration, measured application and declared-code cohorts. |

Implement target probes and metadata contracts from day one. Release gates order evidence and scope, without forcing all work to wait for a preceding release. No preview claims complete ANSI behavior.

eg2-dmj covers remaining ANSI packages and reader, numbers, characters, arrays, sequences, hash tables, structures, CLOS method combination and reinitialization, streams, printer, FORMAT, pathnames, files, compilation and environment. Run independent conformance suites and differential tests for specified behavior. Preserve a named disposition for implementation-defined cases. Require cold bootstrap, repeatable compiled-file loads, a working REPL and debugger, and real ASDF library loads before claiming general usability.

## Dedicated optimizing compiler thread

Follow the separation of queue and compiler thread in [HotSpot's CompileBroker](https://github.com/openjdk/jdk/blob/master/src/hotspot/share/compiler/compileBroker.cpp). Begin with one dedicated native thread per runtime for T2. It owns a pinned root execution with one Rust/Lisp stack and no user fiber work. Start it after genesis and compiler initialization. Baseline emission, macro expansion, reader effects, COMPILE, EVAL and COMPILE-FILE preserve the caller's environment and synchronous ordering. The experimental synchronous optimizer remains available for deterministic tests.

On a heat threshold, try to enqueue a small immutable job reference without waiting. Use a bounded multi-producer queue, deduplicate by definition, revision, entry or loop, shape and dependency generation, and cap retained IR and code bytes. A full queue backs off and leaves baseline running. Prefer hot OSR requests with aging for ordinary entries. The compiler consumes core IR and frozen profile snapshots. Never capture an application stack, borrowed heap pointer or dynamic binding. Never rerun user macros or compile-time effects. Disable recursive submission from the compiler itself.

Register queued and active handles as roots. The compiler polls at bounded intervals in long passes, publishes its cursor before sleeping and observes the same [GC epoch](concurrency.md) as application workers. Hold no queue lock during compilation, allocation, registration or a safepoint wait. Recheck revision and dependencies at installation. Discard stale results before exposure. Follow the [target publication protocol](targets.md) for code and data. Future calls see the new entry. A running loop takes OSR at a subsequent mapped poll. Compiler failures record diagnostics and leave baseline executable.

For shutdown and image save, close submission, cancel queued jobs, stop active work at a safe boundary, release handles and join without holding runtime locks. Do not serialize queues, thread identities or pending publications. Recreate on restart. Measure wait time, compile CPU, failed admission, stale work, memory, first optimized execution and application latency under contention. Test a paused compiler while the mutator continues, full queues, redefinition, GC, cancellation, save and debugger attachment. Require these before automatic tiering.

## Running the first generated code

Run `cargo test --offline --test templates` on Linux x86-64 with SBCL
and Clang. [The fixtures](../../runtime/tests/fixtures.lisp) pass numbered
core operations directly to [the emitter](../../compiler/template.lisp).
Inputs occupy the first homes. Every remaining home starts as tagged zero.
There are up to six register inputs, 1024 tagged homes and three return
registers. Overflow uses up to 250 individual stack words or one vector
word above 256 arguments. ADD takes a slow label for tag or overflow failure. The test
uses a sentinel result there to distinguish the path. Generic arithmetic
still requires Lisp numeric dispatch.

The internal EGC1 envelope contains little-endian u32 magic, target,
ABI/tag/call/map/primitive versions, definition, revision, frame bytes,
home layout, text bytes and three directory counts. Call version 5 stores
the home count in bits 0–15. For fixed entries bits 16–30 hold the
incoming stack width excluding padding. Bit 31 marks ranged entries,
where bits 16–30 are zero for bounded optional arguments or one plus
the number of positional parameters for an `&rest` entry. The loader
checks the prologue and requires matching bounds and rest position
on tier transitions. Seven and 257
arguments both occupy one overflow word, so width alone is insufficient.
For ranged entries the last logical input is the tagged argument count.
On x64 the arity check and tagging prove that this SSA value is a fixnum.
The verifier checks the entry and input position. Reassigning the home
does not confer that proof on its new value.

For bounded optional entries with up to six arguments, precise root
maps and a simple entry shuffle, T2 can keep the arguments in registers.
After saving the raw count for the stack walker, it selects tagged zero
for omitted arguments and tags RCX. The parallel move then places each
input in its assigned register or home. Guards that need the original
homes before the shuffle keep the ordinary entry. Reading a special
variable can transfer control but cannot collect or install a landing
pad, so that read alone does not require dense maps.

The compiler treats omitted inputs as tagged zero until their defaults
run and binds each supplied-p flag before compiling the next initializer.
Fixup triples identify
a disp32 field, kind and target offset or slot ID. Kinds 0–3 select a
local reference, linkage slot, symbol or poll continuation. Kinds 4–6
select a resume point, guarded linkage slot or expected callee. Kinds
7–8 select before and after-call checkpoints. Kinds 9–10 load string
and moving cons roots. Optional T1 profiling adds kinds 11–15 for
entry, backward jump, call, branch and arithmetic counters. A fixup
names the Core site, with zero reserved for the entry counter of kind
11. The loader shares an aligned 64-byte RW record per definition,
revision, operation and kind in the window. Kind 16 calls a private
noncollecting sampler. Kind 17 selects the slot for a sampled dispatch.
The verifier checks the slot, counter, sampler and managed return PC
together. The high bit of a map PC selects a poll.
Other map PCs identify suspended calls. Resume triples contain core ID,
phase (0 before or 1 after call) and text offset. Raw text follows.
The fixed home layout applies at every listed PC. A single-value call
stores its primary result before the after-call PC. No transition stub
is involved yet.

The bootstrap window reserves 1.75 GiB and assigns one or more whole pages
per body. Install dependencies before referenced callers. Bindings are
atomic and old callable objects remain pinned until window teardown.
The installer accepts trusted code only. The noncollecting adapter requires
a bounded call graph and uses a pending token for arity failure. This
transport is internal to the bootstrap tests. Persistent modules follow
[the FASL contract](fasl.md).

## First source path

[The seed front end](../../compiler/front.lisp) accepts a closed subset of
single-valued functions. The driver lowers each definition while its
compile-time environment is current, including inside a top-level PROGN.
The [seed fixture](../../tests/bootstrap/seed.lisp) builds a helper and macro
for both SBCL-hosted expansion and native execution. Rust invokes the
generated expander with a whole form and environment argument. The native
fixture uses opaque operator words to check identity and checks the
reconstructed list. It also executes a source function containing an
expanded macro, a LET, an IF and a named FUNCALL.

The call window owns two nursery semispaces and an old cons span.
An immortal cell represents NIL and contains two self-references. The execution prefix
exposes a checked allocation cursor. On a transfer the host commits the
cons cursor too. Arity, list type, exhaustion and numeric failures currently
return distinct bootstrap tokens. Generic arithmetic, collector slow paths
and Lisp condition delivery are separate work.
