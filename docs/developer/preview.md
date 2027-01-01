# EGCL native compiler preview

EGCL has two native execution tiers. **T1** quickly emits machine code
from templates. **T2** optimizes hot functions. In the ordinary Linux REPL
on x86-64 and AArch64, the background compiler can promote a function
from T1 to T2. Use `(egcl-ext:function-tier 'my-function)` to see which tier
handles new calls.

“Preview” refers to the host-driven compiler interface in this guide.
Its script driver lets you force a tier or compare ways of generating
T2 code.

| Forced option on Linux x86-64 | Code for user functions | Trace |
|---|---|---|
| `--tier T1` | Template compiler | `tier=T1` |
| `--tier T2` | Older optimizing compiler | `tier=T2` |
| `--tier allocated` | General T2 with register allocation | `tier=T2 mode=assigned` |
| `--tier ssa` | General T2 with fixed stack locations | `tier=T2 mode=stack` |

Use `--tier allocated` to inspect the general optimizer directly.
On Linux x86-64 and AArch64, the bundled executable starts an ordinary
`--script` in T1. The host supplies packed Core for eligible user loops to the
resident compiler. A long-running call can enter T2 on a loop backedge,
even if the loop is outside MAIN. Use `--trace` to see the entry function
and any subsequent `osr-body` transfer. Unsupported loops stay in T1.
Explicit tiers, profiling and listings retain their existing behavior.

On Linux x86-64 install Rust with Cargo and SBCL. From the repository root run

```sh
cargo fetch --locked  # once for the x86-64 disassembler dependencies
make
target/release/egcl --eval '(values (lisp-implementation-type) *features*)'
target/release/egcl --script tests/preview/sum.lisp 100
target/release/egcl --tier T2 --trace --script tests/preview/sum.lisp 100
target/release/egcl --tier T2 --entry increment --script tests/preview/sum.lisp 1/2
target/release/egcl --script tests/preview/control.lisp 4
```

The identity query prints `"Evergreen Common Lisp"` and
`(:EGCL :COMMON-LISP :LINUX :X86-64)`. The reader uses the same target
features for conditionals. The global list is a special variable and
can be rebound dynamically. The preview does not claim ANSI conformance.

Both sum runs print 4950. The increment returns 3/2. The
[control example](../../tests/preview/control.lisp) returns five values
through a throw and cleanup. The printer writes each value to its own
line, including NIL. Zero values produce no output. Diagnostics and
optional trace output go to stderr. Errors have nonzero exit status.

## Interface

* `--eval FORM` compiles one target form as a zero-argument function.
* `--script FILE [NUMBER ...]` compiles definitions and invokes MAIN
  in the final target package. Set `--entry NAME` before `--script` to
  select another function. Entry lookup uppercases the name. Arguments
  are decimal integers or ratios with positive denominators.
* `--tier T1` keeps scripts in the template compiler. T1 emits native code from
  templates and supports the broadest subset.
* `--tier T2` selects the older optimizer for user and provider functions.
  Functions that need double construction, double word access or
  general real arithmetic use the same general T2 backend as linked
  library functions. To try general T2 throughout
  on Linux x86-64, use `--tier allocated` as described below.
  The older optimizer uses SSA, register
  allocation, guarded inlining of eligible
  binary arithmetic functions and native deoptimization. These forced
  choices apply to the whole compilation unit. Unsupported operations
  fail compilation. Only a runtime guard miss or service request can
  transfer specialized code to its corresponding baseline.
* `--trace` shows the selected tier, entry, definition count, emitted
  guards for inlined calls, entry text size and deoptimization count.
  Candidates come from same-file definitions and explicit inline
  exports. Automatic promotion is disabled.
* `--profile` instruments T1. It prints a sample batch and the compiler's
  [optimization decisions](tiering.md#native-profile-collection) on stderr.
  The preview runs the program once. The decisions describe candidates
  for the new optimizer. They do not change the selected machine code.
  Combining this option with a forced T2 run is an error.

On Linux x86-64, try a forced transition with

```sh
target/release/egcl --tier osr --trace --script tests/preview/sum.lisp 100
target/release/egcl --tier osr --trace --script tests/preview/osr.lisp 1/2
```

This diagnostic compiles both bodies ahead of time. Ordinary calls stay
in T1. The requested function enters assigned T2 on the third T1 visit
to its first marked loop header and retries on each later T1 visit.
The selected function must contain a natural loop. Initialization
wrappers still run before it. The trace names the selected function
in `osr-body`. The sum
prints 4950 after one transition. The second example prints 5 after
eight guard failures and nine entries, including the final loop test.
The trace reports header visits, entries, refusal and deoptimizations.
The selected entry and header force collection to validate the stack.
Other checkpoints collect when needed. Set `EGCL_GC_STRESS=1` to force
collection at every checkpoint, including in callees.

Tier names accept either case. Older scripts can still use `template`
for T1 and `optimized` for T2. The diagnostic option `--tier ssa` runs
the general T2 graph with fixed stack homes. It folds proven arithmetic
and emits unchecked fixnum operations when both tags and bounds are
known. Other operations use the shared templates. It reports
`tier=T2 mode=stack` in traces.

On Linux x86-64, `--tier allocated` executes the same general T2 graph
with physical registers, spill slots and edge moves. It reports
`tier=T2 mode=assigned`. This diagnostic assumes fixnum operands for
unproven addition and subtraction. It checks both tags and overflow
before committing the result. A miss resumes the matching T1 operation.
The trace counts one guard per such site across the compilation unit.
This policy applies without profile feedback. Both diagnostics use the shared templates for
calls and polls. Neither diagnostic performs speculative inlining or
OSR.

```sh
target/release/egcl --tier allocated --trace --script tests/preview/sum.lisp 100
target/release/egcl --tier allocated --trace --entry increment --script tests/preview/sum.lisp 1/2
```

The first call prints 4950 with zero deoptimizations. The second prints
3/2 with one deoptimization in ADD.

## Compiling several files

```sh
target/release/egcl --tier T2 --trace --provider tests/preview/provider.lisp --script tests/preview/consumer.lisp 39
```

This prints 42 and reports one guard. The producer declares MATH:ADD
inline. MATH:SUBTRACT remains a normal call. Repeat `--provider FILE`
before `--script` or `--eval` to compile providers in order. Each file
starts in CL-USER with a fresh macro environment. Packages, literal
indices and native linkage slots belong to the entire invocation.
A provider's private macros run during its own compilation. Consumers
receive only the [in-memory inline interface](fasl.md#compile-time-imports).
All definitions link together once. Duplicate definitions are errors.

## Current scope

Use trusted source only. Each invocation starts SBCL to host the
cross-compiler embedded in the executable. The target reader, macro
expansion, core lowering and machine code generation run there. The
Rust runtime verifies the private object stream, resolves forward and
recursive calls in an unpublished window and runs native EGCL code.
Compilation is fresh each time. This transport has no persistent FASL
compatibility guarantee. SBCL must remain on PATH at run time.

The reader and bootstrap expander handle a subset of Common Lisp,
including packages, feature conditionals, compile-time macro definitions
and compiler macros. MACROLET, SYMBOL-MACROLET and LOCALLY carry lexical
scope into DEFUN bodies. A local NOTINLINE declaration suppresses both
compiler macros and speculative inlining for the named calls.

The trusted preview reader runs `#.` in the active compile-time session.
The standalone reader still requires an explicit evaluator. Both respect
read suppression and the host's *READ-EVAL* switch. Top-level expressions
run at compile time when requested by EVAL-WHEN. Load-time expressions
compile to native initializers interleaved with DEFVAR and DEFPARAMETER
in source order and run before the script entry. All function definitions
are linked before those initializers run. Only one DEFUN per function
name is supported per script. The native REPL permits redefinition. Functions
share a budget of 1024 tagged homes among parameters, the optional
argument count when needed, and temporaries. The first six arguments travel in registers. Through 256
arguments the caller places the rest directly on the native stack.
For 257 or more it passes one stack word pointing to a vector holding
argument seven onward. The caller reclaims the stack space on normal
and exceptional return.

Ordinary DEFSTRUCT supports generated keyword and positional constructors,
predicates, shallow copiers, slot readers, SETF writers, and single
inheritance through `:include`. A constant structure name in TYPEP works
even with `:predicate nil`. Slot checks currently cover T, FIXNUM and
integer intervals representable as fixnums. Unsupported slot types,
typed sequence representations, redefinition and compile-time execution
of DEFSTRUCT are rejected. Return values through accessors because
the preview printer cannot yet display instances.

```sh
target/release/egcl --tier T2 --script tests/preview/structures.lisp
target/release/egcl --tier T1 --provider tests/preview/structures.lisp \
  --entry collect-structure --script tests/preview/structure-gc.lisp
```

DEFUN supports required parameters, `&optional`, `&rest`, `&key`,
`&allow-other-keys` and `&aux`. Each
optional parameter can have an initializer and a supplied-p variable.
Passing NIL counts as supplying an argument. Only omitted arguments
evaluate their defaults, in order. For example, this prints 5, 7, T,
7, NIL and 12 on separate lines.

```sh
target/release/egcl --tier T2 --script tests/preview/optional.lisp 5 7
```

Each initializer sees earlier parameters
and bindings, including special bindings. An omitted initializer
supplies NIL. Auxiliary variables consume homes without changing
the argument count. See [the binding examples](../../tests/preview/aux-bindings.lisp).

The [rest parameter](../../tests/preview/rest.lisp) receives a fresh list
of surplus arguments or NIL. The list occupies one home regardless of
length. Its cells must fit in the available heap. With [keyword parameters](../../tests/preview/keywords.lisp),
both compilers scan the extra arguments in reverse order, overwriting
each match so the leftmost occurrence wins. Only an explicit `&rest`
requests a list. It preserves every pair in call order.

An explicit name such as `((:second y) 0 yp)` binds Y and YP. Initializers
run in parameter order and can use earlier supplied-p variables. A true
leftmost `:allow-other-keys` or a lambda list ending its keyword section
with `&allow-other-keys` permits unknown names. Odd argument tails always
fail. The preview reports both failures as `wrong argument count`.

For example, this call prints 9 followed by 1 through 6 on separate lines.

```sh
target/release/egcl --tier T2 --entry spread --script tests/preview/stack-arguments.lisp 9
```

[Simple vectors](../../tests/preview/vectors.lisp) can hold arbitrary tagged
values. VECTOR evaluates its elements left to right. MAKE-ARRAY takes a
single fixnum dimension, an optional literal element type T, CHARACTER or
`'(unsigned-byte 8)` and an optional `:initial-element`. The preview
initializes general elements to NIL and octets to zero by default.
General and specialized vectors accept `:adjustable` and `:fill-pointer`.
[Displaced arrays](../../tests/preview/displaced.lisp) alias the backing array
at the supplied index offset. ARRAY-DISPLACEMENT returns the immediate
parent and offset. A view follows its parent through storage growth.
Extending the view beyond its own capacity copies its elements into
owned storage. Only rank-one arrays are supported.

[Adjustable vectors](../../tests/preview/adjustable.lisp) keep their identity
when VECTOR-PUSH-EXTEND grows their storage. The [target library](../../lisp/vectors.lisp)
also implements VECTOR-PUSH, VECTOR-POP, FILL-POINTER and its SETF writer,
ADJUSTABLE-ARRAY-P and ARRAY-HAS-FILL-POINTER-P. A fill pointer of T
starts at capacity. LENGTH follows the fill pointer while AREF and
ARRAY-TOTAL-SIZE use the full capacity. SVREF rejects these descriptors.
The collector traces the full backing vector of tagged values, including
slots beyond the fill pointer. VECTOR-POP leaves its old slot reachable.
The hidden-child regression keeps a young vector alive solely via slot
63 while LENGTH is zero. Packed octets and string data have no references.
The preview links the library on demand and reports failed checks through
its existing type error path.

Both tiers support AREF, SVREF and their two-argument SETF places on
simple vectors. The place operands are saved before evaluating the
value. Type and bounds guards run before mutation. ARRAY-TOTAL-SIZE
reads the size of a simple vector, octet vector or string. LENGTH also
walks proper lists. Return elements or lengths to the diagnostic printer.

[Packed octet vectors](../../tests/preview/octets.lisp) support AREF and
its SETF writer. SVREF requires a simple vector of general elements.
A constant `(vector (unsigned-byte 8))` type works in TYPEP and
structure slots. Values outside 0 through 255 fail before the store.

```sh
target/release/egcl --tier T2 --script tests/preview/vectors.lisp
target/release/egcl --tier T2 --trace --entry pressure --script tests/preview/vectors.lisp
```

[Forward sequence scans](../../tests/preview/scans.lisp) cover COUNT, FIND,
POSITION and their -IF variants on lists, strings and vectors. The shared
compiler macros accept named predicates and keys and a named `:test` on
the item variants. Both traversal paths share one callback site. FIND
returns the original element even when the key changes it. Vector scans
use the logical length. ODDP and EVENP lower to fixnum parity checks.
When a transform declines, T1 and allocated T2 call the
[target Lisp library](../../lisp/sequences.lisp). It accepts computed
predicates, keys and tests, :TEST-NOT, :START, :END and :FROM-END.
Reverse list scans copy the selected spine before invoking callbacks.
A match on NIL still ends FIND immediately.

[SEARCH](../../tests/preview/search.lisp) scans lists, vectors and strings
with independent bounds, keys, tests and :FROM-END. It retains the last
match when scanning from the end. Matching advances list cursors and
indexes vectors without constructing subsequences.

[Sequence results](../../tests/preview/sequence-results.lisp) support MAP
with a named function, CONCATENATE and sequence COERCE for constant
LIST, VECTOR, SIMPLE-VECTOR, STRING, SIMPLE-STRING and octet vector types.
The shared expansion evaluates inputs once in source order. MAP stops
at the shortest input and accepts NIL to discard callback results.
List results currently use a temporary general vector and a backwards
consing pass. COERCE checks the capacity for an existing vector type
match and copies only the logical sequence when conversion is required.
The same checks apply to exact result dimensions. The library handles
dynamic designators and runtime result types for these same storage
classes. Generic MAP keeps a cursor per input and builds an APPLY list
per iteration. [Fallback tests](../../tests/preview/generic-sequences.lisp)
compare callback effects, NOTINLINE calls and dimension checks. Invalid
bounds and result dimensions currently use the preview type error exit.

MAPCAR walks lists in parallel until the shortest ends. Named callbacks
expand to direct calls. Computed callbacks use the same list traversal
in Lisp with APPLY for multiple inputs. REMOVE and REMOVE-DUPLICATES
snapshot the active sequence and compact survivors in input order,
preserving string and octet storage. REMOVE accepts a fixnum count or
NIL. REMOVE-DUPLICATES keeps the last occurrence by default and the
first with :from-end T. Symbol tests EQ, EQL and EQUAL use a hash table.
Other predicates search a list of retained keys.

[Sequence sorting](../../tests/preview/sorting.lisp) uses a bottom-up merge
with two temporary vectors and an optional key function. SORT returns
a fresh list for list inputs and writes back the active elements of
vectors. STRING< returns the first mismatch index in the left string.
COPY-LIST preserves dotted terminators and APPEND shares its last
argument, including the tail of a spliced backquote.

The [numeric bootstrap library](../../lisp/numbers.lisp) supplies fixnum
PLUSP, ZEROP and chained `<`, `>`, `<=`, `>=` and `=` comparisons, plus
RANDOM with a positive fixnum limit. The host compiler and
target entry each start their own deterministic subtractive generator.
Rejection sampling handles non-power-of-two limits. This bootstrap
stream has a fixed seed. Explicit random states, entropy seeding, floats
and bignum limits remain open.

[Bootstrap hash tables](../../lisp/hash-tables.lisp) support MAKE-HASH-TABLE
with `:size` and `:test` for EQ, EQL and EQUAL. GETHASH returns both
value and presence. Its SETF writer evaluates the optional default before
the new value. REMHASH, CLRHASH, HASH-TABLE-P, HASH-TABLE-COUNT,
HASH-TABLE-SIZE and HASH-TABLE-TEST use the same traced representation.
The bucket and entry directories each address pages of up to 1,024
traced slots. A bucket holds NIL or a global slot offset. Each entry
uses four slots for the cached hash, key, value and next offset.
The low ten bits select a slot and a checked Core right shift selects
the page. Offset zero is valid. An unallocated bucket page means every
bucket on that page is empty. A size hint allocates the directories
immediately. Insertion allocates pages as needed. CLRHASH drops the
pages while retaining the directories and capacity.

Removal clears the references and links the slot into a free list.
Insertion consumes holes before appending, so a full table has no
holes when it grows. Growth reuses full entry pages. For a table with
fewer than 256 entries, it copies the partial page into a larger one.
Allocate the new bucket pages before relinking existing entries.
Walk the old chains in bucket order, redistributing entries using
their cached hashes. All vectors use ordinary traced writes. Rebuild
saved images after changing the private table structure. FASLs
serialize logical contents.

The preview compares strings by character and conses recursively for
EQUAL. Structural hashing bounds cons traversal to six levels. Full
comparison resolves collisions. EQUALP, user tests and configurable
rehash policies remain outside this subset.

[Package creation](../../tests/preview/package-creation.lisp) checks name
and use conflicts before publishing aliases or reverse user edges.
On this host SBCL retains the package names after a use conflict.
EGCL leaves them free in both phases. UNEXPORT changes local visibility
without detaching a symbol. The bootstrap world and native registry own
separate EQUAL documentation tables. Package descriptors carry package
documentation. User-defined documentation methods remain future MOP work.

[Sequence filtering](../../tests/preview/difference.lisp) copies whole lists
directly and uses the existing bounded filter for other sequences.
SET-DIFFERENCE indexes the right list for default EQL and preserves
left-to-right predicate arguments for custom tests.

For oversized preview functions, both tiers share a Core pass before
SSA construction that packs temporary homes used in disjoint regions.
A home must be defined before its first read and stay in one region.
Arguments, environment and values crossing control edges remain distinct.
This keeps the 1024-home ABI bound and preserves operation IDs.

Template forms
include LET, LET*, IF, PROGN, variable SETF, binary + and -, LOGAND,
DOLIST with a result form, counted DOTIMES and LOOP, single-form LOOP WHILE DO,
[compound LOOP drivers](../../tests/preview/loop.lisp), named calls, FUNCALL,
CONS, LIST, CAR, CDR, VALUES, MULTIPLE-VALUE-BIND, MULTIPLE-VALUE-PROG1, special bindings,
BLOCK, RETURN-FROM, TAGBODY, GO, CATCH, THROW and UNWIND-PROTECT.
The shared front end expands direct FIRST through TENTH and REST calls
to CAR and CDR. All 28 composed CAR/CDR accessors of depth two through
four support direct calls, function designators and SETF. The sequence
library provides function objects and an
iterative NTHCDR for runtime indices. SETF handles these ordinal places,
NTH, CAR, CDR and REST and evaluates successive pairs in order.
[Generalized places](../../tests/preview/places.lisp) support short and
long DEFSETF, DEFINE-SETF-EXPANDER, VALUES, PUSH, POP, INCF and DECF.
Target macros can call GET-SETF-EXPANSION with their lexical environment.
[DEFINE-MODIFY-MACRO](../../tests/asdf/appendf.lisp) accepts required,
optional and rest parameters. Compile-time and native calls share the
same expansion, evaluating place arguments once before the update.
See [restart support](conditions.md#restart-support-in-the-compiler-preview)
for CHECK-TYPE correction and ASSERT retry.
Both compilers support [constant TYPEP](bootstrap.md#constant-typep-in-the-preview)
for FIXNUM, bounded integer intervals that fit a fixnum, and the types
tested by LISTP, CONSP, ATOM, NULL, SYMBOLP, FUNCTIONP, CHARACTERP, STRINGP,
SIMPLE-STRING-P and SIMPLE-VECTOR-P. These predicates and NOT also
work directly or via FUNCALL with a literal function name.
[Bare INTEGER and unbounded intervals](../../tests/preview/intervals.lisp)
use a numeric library call. This keeps unbounded tests distinct from
the fixnum-only optimizer. The preview supports fixnum endpoints,
including exclusive bounds, and currently represents only fixnum
integers at run time.
Syntax and declarations are restricted. Numeric overflow beyond the
bootstrap range signals an error. Deep recursion can exhaust the native
stack. The printer is diagnostic and does not escape symbol names.

T2 supports arithmetic, loops, ordinary calls, CONS, LIST, CAR and CDR.
Both compilers support binding, reading and assigning special variables.
T1 and the general T2 modes (`ssa`, `allocated` and `osr`) support
CATCH, THROW, UNWIND-PROTECT, BLOCK, RETURN-FROM, TAGBODY and GO.
The older `--tier T2` preview declines these control forms.

For example, run a protected loop with a cleanup that supersedes a throw.

```sh
target/release/egcl --tier osr --trace --script tests/preview/protected.lisp 1/2 42 1 1
```

The first two values are 71 and 42 from the replacement throw. The
remaining values are the sum 3 and the cleanup count 1. The trace
records four deoptimizations and five entries into the loop.

To try a backward GO through cleanup, run

```sh
target/release/egcl --tier osr --trace --script tests/preview/lexical.lisp 1/2 77 1 1
```

Two GO transfers revisit the same tag. RETURN-FROM then leaves the
block with the sum 3/2 and the saved argument 77. The final result
also includes the cleanup count 3. The third tag visit enters T2,
where the ratio addition triggers one deoptimization.

Both compilers support symbol and Unicode string literals,
[graphs of conses and simple vectors](bootstrap.md#native-literal-graphs)
and EQ. Dotted pairs, sharing and mixed cycles retain their identity across GC.
Inspect cycles with CAR, CDR and EQ. The preview printer rejects
circular lists.

Both compilers support [variable result counts](../../tests/preview/packets.lisp).
A final call with no cleanup forwards all results directly through
the caller's epilogue. The frame stays on the stack during the call.
In T2 the compiler can use a single-result call when
the closed unit proves the callee always returns one value.
T2 allocates conses directly in the nursery. If the nursery is full,
it resumes in T1 before writing either field. T1 can then collect and
reload the operands from their updated homes. CAR and CDR check the
list tag and read NIL through its two self-referencing fields.
Units containing cons allocation request collection at every mapped
poll for testing. The small cons heap has fixed capacity.

```sh
target/release/egcl --tier T2 --trace --eval '(let ((x (cons 1 2))) (list (cdr x) (car x) (car nil)))'
```

This prints `(2 1 NIL)` with zero deoptimizations.

## Binding multiple values

```sh
target/release/egcl --tier T2 --entry bind-results --script tests/preview/packets.lisp 5
```

This binds six variables to five results and prints NIL, 6, 5, :THIRD,
5 and 6 in reverse binding order. Both compilers support lexical
MULTIPLE-VALUE-BIND and MULTIPLE-VALUE-PROG1. Extra results are
discarded. The producer runs once in the outer environment, even for
an empty variable list. SPECIAL bindings require T1.

Both T1 and T2 evaluate MULTIPLE-VALUE-CALL producers from left to
right. Each contributes all its values, including zero. For example,
the first command prints 1 through 5 and the second prints 6, 5,
:THIRD, 5, 6 and 5, each on its own line.

```sh
target/release/egcl --tier T1 --eval "(multiple-value-call #'values (values 1 2) (values) (values 3 4 5))"
target/release/egcl --tier T2 --entry gather --script tests/preview/packets.lisp 5
```

MULTIPLE-VALUE-CALL accepts literal `#'name` and `'name` designators.
VALUES and LIST consume the combined results directly.

On Linux x86-64, T1 and the general T2 compiler (`--tier allocated`)
also accept computed function objects and symbols in FUNCALL, APPLY and
MULTIPLE-VALUE-CALL. Use `#'name` for a Lisp definition in the unit.
The compiler saves the function before evaluating the arguments.
Rebinding the name leaves a saved object usable. Promotion updates
its entry in place. These objects pass FUNCTIONP and can be stored in
general vectors. The older forced `--tier T2` path declines these Core
operations. A symbol selects its current global definition at dispatch.
NIL and symbols without definitions report an undefined function. Strings
and other invalid designators report a type error. The preview still
uses transfer codes for these errors.

The linker provides callable bodies for LIST, VALUES, IDENTITY, CAR,
CDR, CONS, EQ, +, -, NOT, ODDP, EVENP, NULL, CONSP, LISTP, CHARACTERP
and STRINGP as needed. Sequence and hash library symbols share the
linkage slots used by their direct calls. The arithmetic adapters use the
preview numeric subset. VALUES publishes the saved arguments as a
result packet, including the packed suffix above 256 arguments.
General access to function cells remains outside this subset.
See the [designator tests](../../tests/preview/designators.lisp).

[Source closures](../../tests/preview/closures.lisp) use the native
[closure protocol](abi.md#moving-closures) in T1 and allocated T2.
The compiler lifts each LAMBDA to a private body in the same unit.
A function without free references returns that body's callable.
For captured bindings, both the defining function and escaped siblings
access a shared cons cell. A separate list holds the cells and control
tokens needed by each function, including references from deeper lambdas.
Special bindings resolve dynamically at invocation.

[Local functions](../../tests/preview/local-functions.lisp) use the same
private bodies and captured cells. FLET initializes its functions in
the outer environment. LABELS installs all bindings before filling
their cells so recursive references can escape together. Direct calls
and FUNCTION references resolve lexical names, including SETF writers.
A quoted symbol still designates the global function. Local names hide
global compiler macros. The implicit block uses the source function name
and acquires a control token only when referenced by RETURN-FROM.

```sh
target/release/egcl --tier allocated --entry callbacks --script tests/preview/closures.lisp
```

MAP calls the closure on 1, 2 and 3. The result list is `(1 3 6)` and
the enclosing function and a second predicate both observe the sum 6.
Explicit blocks, implicit DEFUN blocks and TAGBODY tags can be captured.
An invalid transfer after the target has expired still uses a preview
error exit.

```sh
target/release/egcl --tier allocated --entry through-vector --script tests/preview/callable.lisp
```

The example obtains the callback from a vector after allocation pressure
and returns `:B` and `:A` as separate values. Computed calls use the
usual register prefix, overflow area and multiple-value convention.
The loader validates the tagged home load, callable tag check, entry
offset and return map before publishing the body.

MULTIPLE-VALUE-LIST collects one producer's results into a fresh list.
MULTIPLE-VALUE-CALL with LIST can collect from several producers.
These examples both print `(1 NIL 3 4)`. A producer returning zero
values contributes no elements.

```sh
target/release/egcl --tier T1 --eval '(multiple-value-list (values 1 nil 3 4))'
target/release/egcl --tier T2 --eval "(multiple-value-call #'list (values 1 nil) (values) (values 3 4))"
```

VALUES-LIST returns the elements of a proper list as separate values.
An empty list produces zero values. A list containing only NIL produces
one value. Both compilers also accept `(funcall #'values-list xs)`.
Dotted and circular lists signal a type error.

This round trip prints 1, NIL, 3 and 4 on separate lines.

```sh
target/release/egcl --tier T2 --eval '(values-list (multiple-value-list (values 1 nil 3 4)))'
```

APPLY accepts the same function designators as MULTIPLE-VALUE-CALL.
Each argument before the final list contributes exactly one value.
An expression returning no values contributes NIL. Both compilers
evaluate the arguments from left to right and append every element of
the final proper list. These examples print 1, NIL, 3 and 4 on separate
lines and then the single list `(1 NIL 3 4)`, respectively.

```sh
target/release/egcl --tier T1 --eval "(apply #'values (values 1 2) (values) (list 3 4))"
target/release/egcl --tier T2 --eval "(apply #'list (values 1 2) (values) (list 3 4))"
```

VALUES and LIST consume the saved arguments directly. Other named
preview functions check the same required and optional argument bounds
on both stack and vector paths. The native tests
exercise APPLY of VALUES and of a function with `&rest` through one million arguments using a larger
heap than the command-line preview.

NTH-VALUE takes a zero-based, nonnegative fixnum index. It evaluates
the index once before the producer and returns one value, NIL if the
producer returned too few. This example selects the fifth value of
`(relay 41)` and prints 42.

```sh
target/release/egcl --tier T2 --entry select-result --script tests/preview/packets.lisp 4
```

During cleanup a suspended packet owns the extra results and the
collector visits them. SSA tracks packet depth relative to function
entry, including at joins and before and after calls. Each bound variable
gets a distinct SSA definition. Both emitters restore into tagged homes
without a poll between release of the packet and the last home store.

## Characters and strings

```sh
target/release/egcl --tier T2 --eval '(char-code (char "aλ😀" 2))'
```

This returns 128512. CHAR and SCHAR index Unicode scalars in all three
[literal widths](representation.md#headers-layout-lifetime-and-identity-hashes)
and in generated strings. CHAR follows displaced storage links while
SCHAR requires a simple string. T2 can read packed bytes directly.
An AREF specialized for simple vectors transfers to T1 on a layout miss.
MAKE-STRING and MAKE-ARRAY with literal element type CHARACTER allocate
[mutable strings](../../tests/preview/mutable-strings.lisp) with full-width
scalar storage. CHAR, SCHAR and AREF accept SETF on managed strings.
A literal remains read-only even when its elements occupy 32 bits.
Printing a displaced string respects its own fill pointer.

The reader accepts a single literal character such as `#\a` or `#\😀`,
plus Space, Newline, Linefeed, Tab, Return, Page, Backspace and Rubout after
`#\`. Character names are case insensitive. A single character preserves
its case. Linefeed and Newline both have code 10.

BASE-CHAR covers codes 0 through 255. STANDARD-CHAR covers newline
and printable ASCII. EXTENDED-CHAR covers the remaining characters
outside Latin-1. The preview answers SUBTYPEP for these names,
CHARACTER, T and NIL in both phases. Other pairs currently return
NIL and NIL. Compile-time updates to *FEATURES* affect subsequent
target reads. Native startup begins with the original feature list
and runs load-time updates in source order.

## Formatting strings

```sh
target/release/egcl --tier T2 --trace --eval '(format nil "answer=~D" 42)'
```

The result is `"answer=42"`. The trace shows `format-parses=0` for this
[compiled control](bootstrap.md#format-plans-in-the-preview). The preview
supports NIL as a destination, ~A, ~S, ~D, ~~ and ~% for simple strings,
characters, numbers and symbols, plus integer ~X through the runtime parser. The
printer has limited escaping and package handling. Unsupported controls
or destinations raise a runtime error. Generated strings use the
[moving collector](concurrency.md#native-collector-checkpoint). The trace
counts relocations and reports allocated string object bytes at exit,
including garbage since the last collection and excluding literals,
allocator overhead and GC tables.

## Interactive sessions

The x86-64 Linux CLI boots the T1 image for `--repl [IMAGE [CORE]]` or no
arguments. The compiler retains one native Lisp session. Each form
updates a second code window containing user functions and data. Both
use the calling thread's stack. Existing named callers see a new
definition through a stable binding slot. Old code remains installed
for live closures. Each batch appends literal roots and publishes
changed functions after verification. Polls service allocation
pressure. The normal build compiles the private libraries ahead of time.

The reader handles multiline forms. A terminal shows the package or
shortest nickname and a continuation prompt. Redirected input gets
results only on stdout and errors on stderr. The Lisp session keeps
the last three primary values in `*`, `**` and `***`. It prints packages
by canonical name. The preview printer still lacks general structure,
function and vector printing. A session reserves 16,384 slots each for
bindings, symbols, strings and literal roots. Exhausting a fixed pool
can require a restart. Compiler errors can leave declarations or
package changes in effect. Only use trusted programs and images.

Run `python3 tests/selfhost/repl.py build/compiler.cold` after building
the image to exercise pipes and a pseudo-terminal with SBCL off PATH.

### Mapped REPL cores

The x86-64 Linux bootstrap builds a companion core in a fresh EGCL
process with SBCL off PATH. To generate a separate file from an
existing image and require it at launch, run

```sh
target/release/egcl --dump-core build/compiler.cold build/session.core
target/release/egcl --repl build/compiler.cold build/session.core
```

The output must be a new file. Treat both inputs as executable code.
Keep the files in a trusted directory. Replace a live core by renaming
a completed file over it. In-place writes or truncation can invalidate
live mappings. The default looks for `IMAGE.core`. If absent, the first
request initializes the libraries and saves a clean snapshot before
compiling user input. EGCL writes a private temporary file and hard-links
it into place so concurrent startups cannot overwrite each other's work.
If publication fails, for example in a read-only directory, the session
continues with its initialized libraries. A recognized regular core with
a stale build fingerprint is refreshed on startup. An explicitly named
core must exist and match the build.
Each section carries a checksum for accidental corruption. This format
is local to one executable and compiler build.

**Dump boundary.** The compiler compiles a single NIL form to force
the library batch. The user window installs and runs that batch once.
Both windows are idle with empty Lisp stacks when captured. The file
holds the compiler section followed by the user section. The compiler
section includes the user T1 unit and the native helper objects generated
during expansion. On startup the runtime verifies and links the cold
compiler, helpers and user code using the normal W^X loader. It restores
initialized globals, plists, literal roots and helper pools without
running the library entry again. The first actual input sees a fresh
CL-USER session with NIL history.

Each window appends one root triple per linkage slot published after
initial linking, in slot order. The triple holds the tagged slot index,
current callable and either NIL or the pinned definition displaced by
FMAKUNBOUND. The ordinary heap walk relocates the signaling closure.
Restore validates slot order and callable kinds before publishing the
changes and registering removed slots for subsequent collections.

**Heap placement.** Starting at each window's roots, follow typed fields,
deduplicate by identity and visit CDR before CAR. Pack headerless pairs
together, then scanned objects by layout, then strings, packed vectors
and doubles. Assign ordinals before writing edges so cycles and shared
structure need no special cases. The ordinal prefix names process-local
NIL, pinned symbols, literal strings and callable descriptors in link
order. Preserve the hash serial and assigned IDs, including pinned
keys. Reject unsupported external references.

**Restore.** Each heap gets a private writable non-executable file
mapping at an OS-selected address. Replace tagged ordinals in traced
slots with ordinary tagged addresses. Rebuild closure stubs and versions
from the freshly linked body. Packed payloads and immediate values need
no writes. Mapped objects join the nonmoving old generation. Writes into
mapped objects use the same 512-byte remembered cards as other old
objects. Major GC traces both spans, recycles dead pairs and removes
dead variable objects from the address index. The mapping stays alive
while any range remains in use.

The loader stages the replacement heap with its own NIL, object indexes,
occupancy bits and clean cards. It waits for root and binding checks
before taking the existing nursery buffers and old cons reservation.
Both nursery allocation cursors and the promoted span start empty.
Allocation overwrites both words of a pair before making it live.
The first promotion follows the mapped pairs in the logical card index.
The previous heap retains its storage if the loader rejects the image.

This checkpoint uses layout scans for relocation. It still reads the
cold image and rebuilds executable mappings and side tables. It does
not yet support saving arbitrary running applications, foreign resources
or optimized code. See the [saved image plan](extensions.md#6-saved-images-and-tree-shaking--eg2-a14).

Run `python3 tests/selfhost/core.py build/compiler.cold` for host-free
dump, restore, file integrity and startup checks. Pass the explicit
companion path as a second argument to `tests/selfhost/repl.py` to
require mapped startup during the pipe and terminal checks.

## Saving a native application

Compile the following file with `target/release/egcl --cold-file
build/compiler.cold hello.lisp` on Linux x86-64.

```lisp
(defun hello ()
  (write-line "Hello from the saved heap"))
(defun main ()
  (egcl-ext:save-lisp-and-die "hello" :executable t
                              :application t :toplevel #'hello))
```

Run `./hello` in a fresh process. For a separate image, omit
`:executable t` and run `target/release/egcl --image hello` with the
same runtime build. Both forms read the new process command line.
Choose an unused path. Saving unwinds the Lisp stack, including
UNWIND-PROTECT cleanups, before writing the heap. Open input files
prevent saving. The destination appears only after a successful write.

The loader verifies and relinks the saved T1 file unit, maps its heap,
and invokes a dedicated Lisp entry. Load forms and MAIN do not rerun.
The entry calls each function designator in `EGCL-EXT:*INIT-HOOKS*` in
list order and then the zero-argument toplevel. Normal return exits
successfully. Use `(egcl-ext:exit :code n)` to return another status. Application
mode requires a toplevel. Without either option, only the hooks run.

The executable contains the runtime followed by the application image
and a footer with its offset. Build identity covers the runtime prefix.
The separate image begins with EGUNIT02, compiler identity, entry ordinal,
code length and checksum, followed by the native unit and 16-byte-aligned
heap. Checksums detect accidental damage. **Only load trusted files.**
On Linux the loader reads the runtime fingerprint and embedded unit
from read-only private mappings of /proc/self/exe. The running executable
is protected against writes. The loader keeps a buffered fallback and
always copies the native unit for external --image files.
The heap has its own private writable mapping for relocation.

On Linux x86-64 EGCL reads back the code and checks the heap checksum
before publishing a saved executable. A standalone application running
its own mapped image skips both full-file checksum passes at startup.
It still checks the header, build identity, ranges and entry point.
When a large heap gets its preferred address, the loader visits just
the objects with external references during relocation. If the address
is occupied, the loader checks and relocates all heap references.
For prelinked x64 helpers the writer verifies each native body, encodes
the information derived from the instructions, then checks that decoding
it reproduces the complete metadata and profile sites. The default
loader reads these records directly and checks ranges, profile counter
addresses and code protections. It still verifies the primary unit.
Damage after saving can therefore cause a crash or incorrect results.
Set `EGCL_VERIFY_IMAGE=1` to repeat the full checks at launch. Any value
of this variable enables them. External `--image` files, the REPL,
language images and buffered fallback loads always run the full checks.
Checksums detect accidental changes and provide no authentication.

Saving a live REPL with its incremental compiler and saving T2 code are
outside this file-unit path. Run `python3 tests/selfhost/application.py
build/compiler.cold` to check both formats.
