# Bootstrap, macros and the shared front end

## Decision

Stage 0 runs the compiler inside SBCL. Use real host symbols in isolated packages and a target-aware Common Lisp facade. Target identifiers are serialized identities assigned at the boundary. Expander code sees ordinary Lisp lists and symbols, so EQ, CASE, quoting and destructuring work. The host never supplies the target's LOOP, DEFSTRUCT, DEFCLASS or compiler macro expansions by accident. A host utility may use SBCL's LOOP to implement the cross-compiler. A target form uses eg2's expander.

This choice requires maintaining the facade and auditing new dependencies. A complete evaluator for a separate target object world would expand the bootstrap substantially. The first bootstrap supports an explicit source subset with diagnostics for unsupported host interactions. No silent fallback to the host environment.

## Package and reader boundary

* Build a fresh package graph per target from a manifest of target package names, nicknames, exports, shadows, use lists and imports. Map target package P to a private host package such as EG2.XC.P. Keep a bidirectional symbol map. Never intern target definitions into SBCL's COMMON-LISP. Start with an empty use list. Import an explicit audited allowlist of host syntax, NIL, T, keywords and host-only helper functions with compatible semantics. tests/bootstrap/world.lisp exercises this model. Target operator lookup always consults the target environment, even when syntax identity is shared. Map genuine synonyms to one identity. Serialize interned symbols by target home package ID and exact name, and uninterned symbols by graph identity, never printed spelling alone.
* Resolve explicit package prefixes through the target map, including CL: and COMMON-LISP:. Binding only *PACKAGE* is insufficient. Bootstrap sources cannot bypass the facade with qualified host names. Reserve an explicit host-tools namespace for cross-driver internals. Audit symbols after reading, after expansion and before serialization. Reject leaked implementation classes, host closures, host-only symbols and unrecognized reader objects with source and expansion trace.
* Shadow target limits, numeric predicates and arithmetic representation queries, TYPEP, SUBTYPEP, UPGRADED-ARRAY-ELEMENT-TYPE, CONSTANTP, MACROEXPAND and MACROEXPAND-1, GET-SETF-EXPANSION, MAKE-LOAD-FORM, package queries, compiler-macro lookup and *FEATURES*. Bind them to target parameters and the explicit environment. Keep the facade allowlist closed. A host FIXNUM declaration cannot express a target range assumption. Never fold an uncertain type query to a host answer. Use 2^30 as the current proposed target call limit. Probe values are deliberately different.
* Read one top-level form at a time. Process package, readtable and feature changes before reading the next. Implement target backquote with private syntax nodes for nesting, comma, comma-at and destructive splice, track depth, validate dotted contexts and lower to portable constructors before expansion. No SBCL-private comma objects. Interpret feature expressions against the target's feature set with correct skipped-form suppression. Honor *READ-EVAL*. When allowed, #. evaluates immediately in the current compile world. Reject host-only results. Escape handling, case, labels, shared subgraphs and circular literals must survive.
* Encode literals through a graph builder with shell allocation before filling, preserving cycles and EQ sharing. Reconstruct arrays from requested element type and target upgrading, dimensions, fill pointer, adjustability and displacement. Track requested type at construction or reject ambiguous host upgrades. Transfer floats by target format and exact bits including signed zero. Encode structures by target class and slot IDs or explicit MAKE-LOAD-FORM creation and initialization actions. Rebuild hash tables with target tests, rehash EQ keys after identity resolution and preserve distinct uninterned symbols. Never serialize host hashes, addresses or layouts.

### Helper scope and list iteration

Compile a zero-argument factory with the target function bindings,
constants, control aliases and source macros in scope around the whole
helper lambda. Invoke it once to obtain the callable helper. Optional
and keyword defaults now use the same environment as the body. Bind
earlier DEFMACRO expanders locally, giving lexical macros precedence.
Capture the expander visible at definition time. Later redefinitions
affect newly compiled helpers.

During macro expansion, CL:EVAL compiles a zero-argument helper in
the session’s global environment. Target macros and dynamic bindings
remain visible. Local functions and lexical variables of the caller
stay private. *READ-EVAL* controls reader syntax independently. This
supports UIOP’s OS-COND. A standalone file may reference EVAL, but a
runtime call still signals UNDEFINED-FUNCTION pending eg2-nqn.58.

Host DEFUN helpers bind the implicit function block inside parameter
initialization and declarations. The host translates local SETF function
names and FUNCTION designators to SBCL syntax while retaining quoted
target symbols. Native ECASE evaluates its key once, ignores empty key
lists and signals TYPE-ERROR with the rejected datum and expected MEMBER
type. A singleton list containing NIL still tests for NIL.

The shared list LOOP expander supports one FOR or AS variable, IN or ON,
and DO or DOING with compound forms. Evaluate the source once outside the
variable binding, advance a private cursor, and keep a single binding
across iterations. An implicit NIL block receives RETURN values. The
native expansion uses the existing polled WHILE header. The host helper
uses SBCL only for the generated WHILE loop.

[Compound LOOP](../../compiler/bootstrap/loop.lisp) adapts Evergreen's
`lib/loop.lisp` at 8c07e90a. It stages parallel FOR assignments, keeps
separate FOR groups sequential and emits a lexical LOOP-FINISH exit.
Generated TAGBODY labels have mapped polls. The adapter preserves source
expressions and rewrites generated operators for the target world.
Package traversal snapshots visible, present or external symbols. Hash
traversal snapshots keys and looks up the value at each step. Tests cover
arithmetic and list drivers, ACROSS, REPEAT, THEREIS, COLLECT, COUNT,
SUM, FINALLY and USING. Native arithmetic comparisons currently require
fixnum differences. Parsing a clause does not guarantee the target can
execute every library call in its expansion.

### Package lookup in the linked preview

The [bootstrap facade](../../compiler/bootstrap/packages.lisp) maps package
queries to the current target world. It tracks target keywords separately
because the host keyword package also contains names from SBCL and the
cross-compiler. The link step sorts canonical names, nicknames, use lists
and local symbol entries before encoding the package graph as literals.
It takes this snapshot before reading the private runtime libraries.

[Target Lisp](../../lisp/packages.lisp) builds the lookup tables for a unit
that references package operations or `*PACKAGE*`. The entry binds the
registry and the source package around the call. Aliases share a package
object. Direct symbol entries carry a separate status, so an external
NIL remains distinguishable from a missing name. Inherited lookup checks
only external entries of used packages after checking local entries.
INTERN first checks the status from FIND-SYMBOL. On a miss it copies
the string, allocates a movable symbol and records its home and local
entry. The first lookup returns NIL status even in KEYWORD, where later
lookups return :EXTERNAL. MAKE-SYMBOL copies the name and skips both
tables. During expansion the host checks keyword visibility in the
target world before consulting the shared host keyword package.

LIST-ALL-PACKAGES returns a fresh list of canonical package objects.
Use the same name ordering as the descriptor writer, skipping hidden
compiler packages and extra names for aliases. Host helpers query the
current world each time. The linked registry retains one entry per
descriptor and copies its list spine on enumeration.

Each descriptor includes the sorted shadowing symbols and a home flag
for each local entry. Resolve the reverse use edges after creating all
package objects. IMPORT of a symbol already owned elsewhere preserves
its home. EXPORT checks the users for conflicts before making the name
external. SHADOW creates a local symbol even when the name is inherited.
SHADOWING-IMPORT replaces a conflicting local symbol. UNINTERN checks
for conflicting inherited names before removing the local entry and
only detaches a home owned by that package.

Resolve use edges to package objects in both directions after loading
all names. PACKAGE-USE-LIST and PACKAGE-USED-BY-LIST return snapshots in
canonical name order in both phases. Their spines remain unchanged while
USE-PACKAGE and UNUSE-PACKAGE replace the current lists. This lets UIOP remove
each user during enumeration.
The host filters private compiler packages from both queries and
resolves designators in the target world before mutating a use list.

The native USE-PACKAGE checks the complete request against existing
visible names and the other proposed exports before installing any
edge. Shared symbols and shadowed names are allowed. UNUSE-PACKAGE
resolves all designators before changing either side of an edge.

DO-SYMBOLS and DO-EXTERNAL-SYMBOLS evaluate the package once and take a
snapshot before running the body. Both phases visit distinct symbols in
symbol-name order. The native snapshot includes local bindings first and
admits inherited external symbols only if FIND-SYMBOL returns that exact
symbol. The bootstrap host enumerates only target keywords. The shared
expansion provides a NIL block, a tagged body and a result form with the
iteration variable bound to NIL. Removing the current symbol leaves the
remaining traversal intact.

DEFPACKAGE resolves :SHADOWING-IMPORT-FROM before installing use lists.
Then :IMPORT-FROM and :INTERN precede :EXPORT. Only registered target
keywords may be imported from KEYWORD. The ASDF regression checks that
a reconstructed DEFPACKAGE preserves symbol ownership across a fresh
compiler invocation.

RENAME-PACKAGE checks the new canonical name and all requested nicknames
before withdrawing old registrations. Other packages retain the same
object and symbol homes. The host only changes the world's name tables.
The native registry reorders the object by its new canonical name.

DELETE-PACKAGE rejects a package with users before changing the registry.
It removes use relationships, nicknames and the canonical name, and clears
the home of symbols owned by that package. Imports in other packages keep
their identity. A retained package object still satisfies PACKAGEP, has
a NIL name and returns NIL on repeat deletion. The host driver limits
deletion to private packages of the current target world. The supplied
UIOP DELETE-PACKAGE* uses NUKE-SYMBOL before deletion when requested.

### Package-local nicknames

EGCL advertises `:package-local-nicknames`. A nickname belongs to a
package and follows the target package through a rename.

```lisp
(defpackage :report (:use :cl) (:local-nicknames (:paths :uiop)))
(in-package :report)
(paths:getcwd)
```

The reader and FIND-PACKAGE consult the current package first. The
printer uses an alias for the symbol's home when one is available.
Compiled references use the global package identity, so loading a FASL
under a different *PACKAGE* cannot redirect a reference through the
loader's nicknames. DEFPACKAGE records the alias definitions for replay.

EGCL-EXT exports ADD-PACKAGE-LOCAL-NICKNAME,
REMOVE-PACKAGE-LOCAL-NICKNAME, PACKAGE-LOCAL-NICKNAMES and
PACKAGE-LOCALLY-NICKNAMED-BY-LIST. Adding an identical mapping again
is harmless. Remove a mapping before replacing its target. Deleting a
package drops both its own aliases and references to it. CL, COMMON-LISP,
KEYWORD and the owner's own names are reserved.

The bootstrap registry lasts for one entry invocation. Symbol mutation
lists are processed sequentially. Conflict restarts and preserving
dynamic symbols across independent FASL loads remain open. COPY-SYMBOL
currently supports the default fresh copy only.

## Two dependency graphs

Each source unit declares host compile requirements, compile exports, cold-load requirements and load exports. Topologically sort each graph separately and report cycles with the missing definition and phase. Split cycles using declared identities and explicit initialization steps. Do not invent a forward function body. Dependencies needed by the first macro use must already be callable in SBCL, even if the target module containing them loads late.

1. Seed the host driver with the target reader, environment, primitive syntax and a small audited expander-builder for macro lambda lists. Use host COMPILE on translated helper and expander lambdas in private packages. Destructure &whole, &environment, nested patterns, optional, rest, body and keyword arguments in that builder. Keep host lexical execution constructs separate from target forms constructed as data. Never pass an eg2 environment object as an SBCL lexical environment.
2. Load dual-use helpers before their consumers. Install eg2 definitions for DEFMACRO, DEFINE-COMPILER-MACRO, DEFTYPE, DEFSETF, DEFINE-SETF-EXPANDER and DEFINE-MODIFY-MACRO in the compile world when required. Maintain separate ordinary macro, compiler macro, type, SETF, declaration, constant, class and function tables. Produce native target expander functions and ordered registration actions for definitions with load effects. A compile-only helper does not become a target global. A helper used by a loaded expander must exist in both worlds. Reject unresolved helper dependencies. A plain DEFUN alone does not grant compile-time availability.
3. Bootstrap the target macro library in layers. Start with binding, list construction, destructuring and SETF. Use those to build iteration, structures, classes, conditions and the compiler. A seed expander must be replaced by its real definition before compiling the canonical release sources. Recompile seed users with final expanders. Avoid using the macro under construction to implement itself.
4. Stage 0 produces target native FASLs and runs genesis in host Lisp. A schema-driven heap builder constructs the relocatable cold image with package and symbol identities, primitive links, target entry cells and the minimum Lisp installer. Seed only explicitly enumerated bindings. Reuse the same portable package algorithms in the host builder and target loader. Record all other effects as native thunks in semantic order. Reject unsupported seed cycles. Rust validates shape and relocations, maps regions, installs roots and calls the single Lisp cold-init entry. Rust never interns symbols, interprets load actions or reinstalls definitions. Cold-init invokes the ordinary Lisp installer, runs pending actions exactly once and hands the completed stage-1 system to the REPL or compiler. Compare seed package identities and phase traces with an ordinary FASL load.
5. Stage 2 starts with the stage-1 eg2 image and compiles the same source manifest under the same target configuration. Compile-time code now runs natively in eg2. Compare the stage-1 and stage-2 artifacts as specified below. A further eg2 rebuild checks determinism independently.

## Top-level actions

Implement [CLHS 3.2.3.1](https://www.lispworks.com/documentation/HyperSpec/Body/03_bca.htm) with a mode bit initially false. Preserve top-level processing through expansions, PROGN, LOCALLY, MACROLET and SYMBOL-MACROLET, extending lexical environments in scope. For top-level EVAL-WHEN compute `now = compile-toplevel OR (mode AND execute)`. If load-toplevel is present, process the body in mode now. Otherwise evaluate the body in the compiler's evaluation environment when now is true, and discard it when false. Outside top-level processing only execute controls execution. Never evaluate the same compiler action twice because a wrapper expanded.

Record compile effects separately from ordered load thunks. Process DEFCONSTANT in the target compile environment and arrange its load definition. Preserve literal identity within the target and diagnose incompatible redefinition. Run reader effects before expansion. Execute LOAD-TIME-VALUE at its specified phase. A failed compile must not publish a partial artifact. Compile-time side effects already performed are not silently retried. Test nested modes, compile-only functions absent after load, earlier definitions available to later forms and fresh-process loading.

## Shared lowering

The interface is `(expand-for-core form env) → expanded-form, origin-chain, dependencies`. Run once before either tier. Carry immutable lexical overlays for value and function namespaces, local macros, symbol macros, special declarations, type facts, INLINE and NOTINLINE, optimization policy and source locations. Expansion environments are valid only during their dynamic extent. Use target CONSTANTP and MACROEXPAND on those overlays. Provide an EGCL-CLTL2 compatibility layer with VARIABLE-INFORMATION, FUNCTION-INFORMATION, DECLARATION-INFORMATION, AUGMENT-ENVIRONMENT, DEFINE-DECLARATION, PARSE-MACRO and ENCLOSE. Test lexical shadowing, local declarations and an introspect-environment consumer. Do not claim compatibility until those run.

Resolve named calls, (FUNCALL #'F ...) and (FUNCALL #'(SETF F) ...) against lexical bindings before consulting a global compiler macro. Pass the actual whole form and target environment through the macro expansion hook. Support SETF function names as compound keys. Suppress a global rewrite under effective NOTINLINE or a shadowing lexical binding. An EQ return of &whole declines. Continue ordinary processing of that form without invoking the same compiler macro again. Reprocess accepted replacements, bound expansion recursion and diagnose cycles with origins. MACROEXPAND itself does not apply compiler macros. Preserve top-level phase and declaration scope. Keep ordinary SETF place expansion separate from compiler macro dispatch.

| Shared transform | Compile-time product and fallback |
|---|---|
| TYPEP with constant type | Normalize intervals and primitive tests. For a named class use current layout ancestry or an invalidatable class-version guard with a generic miss. Never freeze the set of known subclasses. Add a subclass after compilation and then redefine its superclasses. |
| COERCE and MAKE-ARRAY | Resolve target element upgrades, specialized constructors and conversion checks. Preserve dimensions and initial element semantics. |
| FORMAT literal string | Parse directives into a constant plan. Leave dynamic control strings and unsupported directives to generic FORMAT. |
| CONCATENATE and MAP | Resolve constant result type, traversal and final length validation. Preserve NIL result behavior for MAP. |
| Sequence :KEY and :TEST | Specialize known functions and list/vector traversal. Preserve order, duplicates, short-circuiting and function designators. |

Apply only when the binding and declarations permit. Bind actual arguments exactly once in original order, even those removed from the fast operation. Do not hoist side effects, change condition timing or bake in mutable global values. A decline emits the generic operation. Test template-only execution with counters proving constant type and format syntax are not reparsed at each invocation. T2 consumes the resulting IR without repeating compile-time actions.

## Bootstrap acceptance

Run `tests/bootstrap/run.sh`. The host-only world probe uses a deliberately tiny fixnum range, a different call limit, a custom flat backquote subset, target features and an array-upgrade sentinel. The separate portable corpus exercises LOOP, DEFSTRUCT, DEFCLASS, user SETF, DEFINE-MODIFY-MACRO, DEFINE-SETF-EXPANDER, DESTRUCTURING-BIND, HANDLER-CASE, MACROLET, DEFTYPE, dual helpers, compile-only effects and a sequence compiler macro. It currently uses SBCL's compiler and macro library. It proves expected behavior, not target expansion or cross-compilation.

Use that corpus as the first target experiment. Compile once through SBCL-hosted eg2 with eg2's own expanders, then through stage-1 eg2. Require the same phase events, loaded results and canonical artifacts. Add negative variants for host limits, target features, qualified CL symbols, host-private reader nodes, mismatched array upgrades and hidden host helpers. Compare each architecture against itself, never Arm text against x86 text.

Normalize timestamps, build roots, deterministic first-occurrence IDs for gensyms and graph nodes, and relocation addresses expressed as symbol plus addend. Compare target parameters, package identities, constants including alias topology and float bits, expansion origins, core operations, load action order, native bytes after relocation normalization, frame maps and debug semantics. Fix optimization policy and disable adaptive inputs. Do not normalize away feature-dependent branches, symbol case, offsets, type answers or instruction differences. Emit the first differing source span, phase and section. A second target-only rebuild cannot substitute for the cross-host comparison. A match alone cannot catch a shared frontend bug, so retain sentinel and independent behavior tests.

## Cross-host determinism and Miser

Use the same manifest and a fresh, phase-restricted compile environment at every stage. Hide later definitions even when the host already has them. Enumerate graph roots, sections and symbols in manifest order. Use explicit total keys including original source ordinal to break equal sort keys. Never derive output from MAPHASH order, address order, host SXHASH or global gensym counters. Use target-defined versioned hashes for emitted dispatch tables. Reset compiler-generated names per file and isolate compile-time user gensyms. Serialize floats by bits, paths relative to the source root, and relocation order by section and offset. Test permuted hash insertion, different host seeds, build roots and parallel scheduling. Require byte equality of deterministic artifacts before permitting only the documented normalization of environmental fields.

[The pinned Miser bootstrap](https://github.com/coalton-lang/miser/blob/ea13339cc10e6fa56f0c03144ac384b957c7d679/docs/design.md) demonstrates host Lisp genesis, separate host/target file roles and a self-host check. Follow those decisions with eg2's own code format. Keep SBCL as primary during development. Use Miser as an independent stage-0 host for the portable cross-compiler, never as a runtime execution tier. Keep SBCL-only timing and disassembly in tooling adapters. A host build must output eg2 machine code and core IR regardless of the host's internal execution mechanism.

Run `tests/bootstrap/miser.sh` with the sibling checkout or MISER_SOURCE. On this Linux host Miser's three stage images matched byte for byte. Its isolated expander, fresh-process macro corpus, ABI, tiering and float reference checks also passed. This demonstrates feasibility. eg2-fpc still requires the actual cross-compiler to produce the same target artifacts under both hosts. eg2-8ie compares against the eg2 self-build.

## Native AArch64 Linux builds

Run `make release` with SBCL installed. Stage zero includes the ARM64
selector, register allocator and assigned emitter in the cold compiler.
Evergreen uses them to compile the linked Lisp definitions. A frame
that would exceed the home limit with spill slots stays in T1.

Before installing the executable, `compiler/bootstrap/check-release.sh`
starts it without tools on PATH. It checks that LOWER-SEED, ASDF-VERSION
and CAR report tier 2 and that a fresh definition runs in tier 1. It
also checks that a type error in LENGTH preserves the offending object.

## Native s390x builds

SBCL has no s390x port. On Linux s390x, `build-cold.sh` runs its
stage-zero scripts in the Lisp named by `EGCL_HOST_LISP`, and
`egcl-bootstrap --build-cold` sends its cross-compiler program to the
same host. That host is called as `HOST FILE -- ARGS`, after the
`legacy-host.lisp` prelude, which marks it `:EGCL-HOST`. EGCL 0.0.10
can host every step. The cross-compiler step takes it more than 25
minutes.

The cross-compiler program and its output do not depend on the
machine that runs them. Its input is a complete program file and the
expanded unit. `tests/targets/s390x-remote.sh` uses that: it copies the
working tree to an s390x machine over ssh, runs only the cross-compiler
step under SBCL on x86-64, and replays its output in the native build.
That takes about 90 seconds. Either way the program
names the s390x target before it reads the unit, so `#+x86-64` and
`#+big-endian` branches in the library select the s390x code.

On cfarm191, `tests/selfhost/rebuild.sh` passes on s390x. The image
SBCL built on x86-64 and two successive EGCL rebuilds on s390x were
byte-identical.

## Running the bootstrap reader

Run `tests/bootstrap/run.sh`. The reader test creates two isolated worlds,
checks target CL symbols and feature dispatch, moves cyclic literals between
the worlds, and reads the macro corpus one top-level form at a time. The
test driver currently processes the package declarations. The separate host
compile/load control still uses SBCL's macro definitions.

The [bootstrap reader](../../compiler/bootstrap/reader.lisp) supports the
seed source subset, including decimal integers, strings, character literals,
quoting, physical `#P` pathname literals, feature expressions and graph labels. The [literal bridge](../../compiler/bootstrap/literals.lisp)
uses SBCL-specific raw float conversions at the host boundary. Unsupported
literal objects are rejected. The reader has no default read-time evaluator.

The compiler records the original spelling of each `#P` object. A native
unit stores one shared namestring cell per object and records the cons
and vector slots that reference it. On first access Lisp parses the
namestring, caches the pathname in that cell, patches the slots and
discards the patch list. This keeps private structure layout numbers
out of the loader and preserves sharing through cycles. Native macro
helpers already share the compiler heap and use its objects directly.
This covers reader literals in the single-mutator bootstrap. Arbitrary
constructed pathname constants need a component-preserving load form.

The target `READ-FROM-STRING` shares tokenization and graph resolution
with the compiler. Its [adapter](../../lisp/reader.lisp) resolves names in
the running program's packages. The readtable currently stores case mode
only. User-defined dispatch characters and arbitrary read-time evaluation
are outside this subset. `WITH-STANDARD-IO-SYNTAX` binds printer controls,
but the printer does not yet implement every control or pprint dispatch.

Run `tests/selfhost/readtable.sh` against an existing cold image for a
focused comparison with SBCL at macro expansion and execution. Run
`tests/asdf/run.sh syntax` to exercise UIOP through its output helpers.

[The expansion driver](../../compiler/bootstrap/expand.lisp) compiles host
expander functions in a per-session helper environment. It keeps ordered
load forms separate from the compile-time tables. The expansion test reads
the corpus through DEFTYPE and separately exercises its HOW-MANY compiler
macro, including indirect calls and lexical suppression. Structure, class
and generalized place definitions still require further lowering. Use
this bootstrap driver only on trusted compiler sources.

### Special variable initialization in the linked preview

DEFVAR and DEFPARAMETER proclaim the target name special immediately.
Only a compile-time EVAL-WHEN runs the initializer in the host session.
The host proclaims private target symbols and uses PROGV to install the
session values for the outermost helper call. Nested helpers see the
same dynamic bindings. On exit, save the updated values in the session
and unwind the host bindings. An absent entry means unbound, including
when a previous definition supplied no initializer. A present NIL
suppresses a later DEFVAR initializer.

For each load action with an initializer, lower a private native function
at the source site, before later macros can change its meaning. The
linked preview carries load-time special declarations across providers
and starts a fresh compile-time value table for each file. After creating
the package registry, invoke the functions in source order with their
source package bound. DEFVAR checks the target binding before evaluating
the initializer. DEFPARAMETER always assigns. The [provider](../../tests/preview/initializers.lisp)
and [consumer](../../tests/preview/initialize.lisp) exercise both phases,
including a later macro redefinition and dynamic rebinding.

This batch executes the initializer sequence before its single entry
invocation, after linking the function definitions. A persistent loader
must interleave definition publication with the other load actions.

[Generalized references](../../compiler/bootstrap/places.lisp) use the
session's SETF expanders and the caller's lexical environment. Resolve
symbol macros and accessor macros until an explicit writer is found.
GET-SETF-EXPANSION returns temporaries, initializer forms, store variables,
a writer and a reader. Ordinary assignments retain direct Core stores.
VALUES places supply one value per component and bind additional store
variables to NIL. PUSH evaluates its item before the place. POP reads
the list once and returns its original first element.

The [place probe](../../tests/preview/places.lisp) compares compile-time
and native writes through DEFSETF, DEFINE-SETF-EXPANDER and compound
function names. The preview installs these expanders in its source
session and records load actions. Persistent expander publication and
runtime environment queries still require the self-hosted loader.

[The first seed library](../../lisp/seed.lisp) defines WHEN and UNLESS.
Only the library driver may install these target COMMON-LISP macros.
SBCL compiles the helper lambdas in its private environment. The native
front end independently lowers the same sources, including &BODY tails.
The bootstrap host assigns pool indices in first-use order for quoted
interned symbols. EGC1 relocation kind 2 names a symbol root, separate
from the callable binding namespace. The bootstrap runtime pins one
identity per index and rejects missing roots before publication. A pool
index has meaning only within the originating bootstrap world. The test
checks the manifest order IF, PROGN and verifies both native expansions
including sharing of the original body tail. This covers the seed subset,
not a self-hosted compiler or a full package implementation.

The private preview stream follows each symbol's package and name with
a little-endian 32-bit function binding index. Zero means absent. Positive
indices are one plus the zero-based slot number. The compiler computes
the mapping by target symbol identity after discovering literals inside
quoted graphs. Compound SETF names do not occupy the base symbol's
function binding. The runtime checks the indices before invocation.

### Native literal graphs

The [Lisp front end](../../compiler/front.lisp) assigns a root index by EQ
to each directly loaded cons, simple vector or simple bit vector.
Provider files share that pool. After the
last input form, the encoder starts with all those roots and appends
previously unseen children in CAR then CDR order or ascending vector index. Assigning indices
before traversing children preserves cycles and sharing. The encoder
interns leaves in the same symbol and string pools as scalar literals
before emitting the pool directories.

The private preview stream carries two little-endian u32 counts after
the strings, first the root count and then the total count of little-endian
u64 words. Each node starts with a descriptor. Zero denotes a cons with
two edges. A positive descriptor with a zero high word is one plus the
number of vector elements, each represented by one edge. A high word of
one identifies a packed bit vector. Its low word gives the bit count.
The payload uses one u64 per group of up to 64 bits, starting at bit
zero of the first word. Unused high bits must be zero. The loader
copies the bytes into untraced layout 12 storage. The separate FASL
metadata format retains its existing bit-vector record.

Even edges are tagged fixnums.
For odd edges the low nibble identifies a node index (1),
symbol index (3), string index (5), NIL (7) or character (9). The
remaining bits encode the index or Unicode scalar and must be zero
for NIL. These edge codes are serialized references, never addresses.

The loader reserves the whole graph before installing edges and rejects
bad references before publication. EGC1 relocation 10 loads a writable
root slot after the symbol and string tables. The collector rewrites
that prefix at mapped polls. Interior conses and vectors are traced through their
parents. The native fixture checks two moves and a later stationary
collection with an alias and a cycle. The signed fixnum endpoints,
Unicode leaves and EQ behavior run in [both tiers](../../tests/preview/literals.lisp).

### Target environment checks

[Lexical overlays](../../compiler/bootstrap/environment.lisp) carry local
macros, symbol macros, binding facts and per-call inline policy into the
shared front end. The [EGCL-CLTL2 bridge](../../compiler/bootstrap/cltl2.lisp)
exposes the seven compile-time operations above to hosted expanders.
A macro receives a temporary view. Queries reject a view from a different
world or one retained past the expansion. The returned policy and binding
alists can be inspected without mutating the enclosing scope.

`tests/bootstrap/run.sh` checks augmentation, user declarations,
PARSE-MACRO, ENCLOSE and shadowing. The [native example](../../tests/preview/information.lisp)
also exercises type and policy queries inside compiler macros. For the
optional consumer check, use the sibling introspect-environment checkout
(tested at 69a50ac84b4c23447521dfab008cc20e4bfbee82).

```sh
(cd tests/bootstrap && sbcl --script introspect.lisp)
```

This reads the upstream SPECIALP, VARIABLE-TYPE, FUNCTION-TYPE and
POLICY-QUALITY definitions through the target reader, using EGCL-CLTL2
in place of the implementation-specific imports. The test covers those
four compile-time helpers. General runtime CLtL2 support, full library
loading and host-independent ENCLOSE remain outside this evidence.

### Constant TYPEP in the preview

The hosted TYPEP compiler macro accepts two arguments with a quoted or
DEFCONSTANT type. It handles FIXNUM, closed or exclusive integer bounds
within the target fixnum range, and fixed SIGNED-BYTE and UNSIGNED-BYTE
widths that fit the tag. The [expansion checks](../../tests/bootstrap/expand.lisp)
exercise shadowing, NOTINLINE and declines. A decline leaves the original
form intact. The preview still diagnoses an unknown callee when a call
needs generic TYPEP, including dynamic types and class names.

The [compound predicate generator](../../compiler/bootstrap/environment.lisp)
handles AND, OR, NOT, MEMBER, EQL, KEYWORD, SATISFIES and SIMPLE-VECTOR
with a constant length or wildcard. Nested unsupported types decline the
whole compiler macro. Bind the input once even for empty unions and
intersections. Evaluate branches in order and discard secondary predicate
values. EQL and MEMBER operands remain quoted data. In particular,
UIOP's `(eql (find-package :cl))` compares with a list object, so an
actual package falls through to the PACKAGE clause.

The cross-host TYPEP and ETYPECASE expanders share these tests. Resolve
user SATISFIES predicates in the session helper table on the host and
through the global symbol designator in native code. Only the supported
target categories have a host mapping. The [compound test](../../tests/preview/compound-types.lisp)
runs the same predicate calls at macro expansion and at run time.

Direct predicates and constant TYPEP share a tag test in the core.
The compiler checks target symbol identity so a type named :SYMBOL
cannot select the CL:SYMBOL test. Both emitters use the same [tag and
layout checks](representation.md#low-tags-and-widetags).

The shared core evaluates the object once. Integer tests carry inclusive bounds.
Both x86-64 emitters reject non-fixnum tags before comparing the unsigned
distance from the lower bound with the width of the interval. This works
even when the interval straddles zero and the width exceeds a signed word
after tagging. The [counter test](../../tests/bootstrap/transforms.lisp)
checks that one source site expands once across all three modes. The
[native tests](../../tests/preview/typep.lisp) exercise the same operation
in a loop, at both target limits and on a non-integral ratio.

### FORMAT plans in the preview

The shared compiler macro parses literal controls for ~A, ~S, ~D, ~~,
~%, ~^, nested ~{...~} and ~@[...~]. It lowers a successful parse
to an ordinary call with a quoted operation list. The unit's traced
literal graph preserves the plan, including offsets to matching ends.
This also works in cold units, resident helpers and native FASLs.

[The Lisp library](../../lisp/format.lisp) parses dynamic controls and
calls the same renderer. NOTINLINE and controls the macro declines
follow this path. The dynamic parser also handles ~&, integer ~X
and ~nR with bases 2 through 36, ~@{...~}, ~( ... ~) and the flat
logical blocks ~@<...~:> and ~@<...~@:>. Each block consumes the
remaining arguments in its source and scopes ~^ to the block.
Line wrapping and indentation are pending.

The renderer evaluates no forms. The caller supplies a destination
and arguments in normal call order. The renderer accumulates text in
a private stream and sends the result once. A NIL destination returns
a fresh string. The runtime provides symbol spellings, diagnostic I/O
and trace counters. Numeric conversion, escaping, cycle detection,
iteration, case conversion and fresh-line decisions run in Lisp.

For a string stream destination, [the Lisp library](../../lisp/streams.lisp) keeps
that string in a traced list of chunks and returns NIL. WRITE-STRING
copies the specified slice to isolate subsequent caller mutations.
GET-OUTPUT-STREAM-STRING copies chunks from the end into a single
string and resets the stream. A condition report receives this stream.
Only its writes contribute to the diagnostic, regardless of its return
values. WITH-OUTPUT-TO-STRING can also write directly into a supplied
fill-pointer string. Writes remain visible across non-local exits.
The adjustable vector wrapper traces the backing string. CHAR indexes
the full capacity, while LENGTH, printing and sequence conversion see
the active prefix. SCHAR still requires a simple string.

[Explicit string input streams](../../lisp/input.lisp) retain a traced
source string and character indices. FILE-POSITION is relative to the
start of the selected range. WITH-INPUT-FROM-STRING updates its INDEX
place with the absolute position on normal return. READ-LINE reports
a missing newline as its second value. END-OF-FILE carries the stream.
Standard input refills the same cursor with one UTF-8 line at a time.
It is nonseekable. READ-CHAR, PEEK-CHAR and READ-LINE consult
`*STANDARD-INPUT*` for NIL or omitted stream arguments. FORMAT with T
and default WRITE-CHAR, WRITE-STRING and PRINC use `*STANDARD-OUTPUT*`.
The REPL still captures output per form. Explicit `*ERROR-OUTPUT*`
writes reach stderr. The three standard bindings are dynamic and their
Lisp objects contain no OS file handles. Host-side expanders get an
empty input stream so they cannot consume SBCL’s compiler script.
Native expanders can read the process input. Terminal designators,
Gray dispatch and nonblocking I/O remain separate work.

`EGCL-EXT:EXIT` validates its `:code` argument and calls `EGCL::%EXIT`,
which unwinds to the outer condition boundary. Its two values
(the boundary symbol and a fixnum) distinguish it from a three-value
unhandled condition. The CLI flushes captured output and returns the low
byte of the status, defaulting to zero. Even zero ends the REPL. A host
expander sends an EXIT reply to the driver. Embedded Lisp code never
calls the operating system's process termination function directly.

The Linux compiler and preview advertise both :UNIX and :LINUX.
Printer controls *PRINT-READABLY* and *PRINT-ESCAPE* start at NIL
and T. PRINT-UNREADABLE-OBJECT uses an identity hash for :IDENTITY,
and signals PRINT-NOT-READABLE before output in readable mode.
Methods on PRINT-OBJECT share a private dispatch function in the MOP
package. Its standard method, which CALL-NEXT-METHOD reaches, prints
the default representation. The general printer is still incomplete.

Direct calls and APPLY use the same argument cursor. List iteration
(~{...~}) saves the outer cursor and exhaustion (~^) exits the innermost
body. A repeated cursor rejects circular or non-consuming iterations.
The list printer tracks ancestors and accepts repeated shared tails.
Function controls run with the destination stream and the remaining
arguments. With --trace an unsupported dynamic control is printed on
failure.

[The loop fixture](../../tests/preview/format.lisp) exercises nested plans,
Unicode text, arguments with side effects and runtime controls. The
preview tests check runtime parse counts across compiler modes.
[Native failure cases](../../tests/selfhost/format-errors.py) exercise
invalid delimiters, radix bounds and circular inputs.

## Running the compiler sources on EGCL

Run [tests/selfhost/run.sh](../../tests/selfhost/run.sh) on Linux x86-64 or AArch64.
It combines the generated ABI declarations and the complete, unchanged
[Core module](../../compiler/core.lisp) with a probe. SBCL generates sorted
operand inputs from the contract roles. EGCL constructs its own contract
table at load time. T1 and allocated T2 each decode and re-encode every
operation and compare their results with SBCL. Extra cases cover packet
depth, conditional calls, overlapping destinations and invalid operands.
The preview implements /= for fixnums and NREVERSE for lists and vectors.

Both preview and cold sessions install LIBRARY-HELPER so private library
references resolve in the target packages. The literal probe exercises
%FILL-LITERAL-TABLE by reconstructing an EQL table that contains itself.
The copy must point to itself and be distinct from the source. The integer
probe also runs %PARSE-INTEGER during hosted expansion. Its host-only
%PRODUCT adapter calls CL:*, while target compilation uses the native
multiplication primitive.

The [emitter probe](../../tests/selfhost/emitter.lisp) runs the unchanged
prefix of compiler/template.lisp through EMIT-PROFILE-STUBS. It grows
the octet buffer, writes positive and negative fields, and emits two
sites sharing a sampling stub. Compare every byte and fixup against the
host, resolving uninterned labels to offsets. These bytes have pending
relocations. The probe does not install or execute the resulting stub.

Run `cargo test --release --test selfhost` for the complete emitter.
The [installation test](../../runtime/tests/selfhost.rs) combines the
generated ABI, Core and all of compiler/template.lisp with an
[increment function expressed in Core](../../tests/selfhost/native.lisp).
T1 and allocated T2 each run EMIT-BASELINE. The test compares every
object byte with the same emitter running on SBCL, then verifies,
installs and calls each EGCL-produced object in a fresh runtime window.
The function must return exactly one value, 42, for the argument 41.

The bootstrap compiler still runs on SBCL. The probe supplies Core
directly and covers small fixnum immediates. Full-width tagged
immediates still need arithmetic beyond the fixnum range.

The [destructuring probe](../../tests/selfhost/destructure.lisp) exercises
the binding patterns used to unpack compiler operands. The target
expander emits LET* bindings for successive list tails. A generated
keyword function uses the ordinary native argument scanner, then the
caller evaluates defaults in binding order. The expression supplying
the list runs once. The bootstrap host uses its own DESTRUCTURING-BIND
when compiling helper bodies.

The [input probe](../../tests/selfhost/input.lisp) compiles the unchanged
reader through CHARACTER-TOKEN. It checks comment skipping, lookahead,
dynamic *READ-EVAL* bindings, named characters and suppressed tokens.
Both macro helpers and native code use the same [case functions](../../lisp/case.lisp).
The two tables index the same 1,498 reciprocal Unicode 18.0.0 pairs
by lowercase and uppercase code point respectively. CHAR-DOWNCASE
and CHAR-UPCASE use a direct ASCII path and the same binary search
for non-ASCII characters. Characters outside these pairs are unchanged. Rebuild it with `sbcl --script abi/case-table.lisp
/path/to/UnicodeData.txt` from the repository root. No Unicode database
is required at runtime. The [integer probe](../../tests/selfhost/integer.lisp) runs TOKEN
with the actual world constructor, package lookup and symbol interning.
It checks signed fixnums, escaped tokens, radix integers and qualified
names. Integer overflow still needs bignum promotion.

The public and compiler readers share decimal conversion. After integer
syntax in the current radix, they recognize decimal fractions and
exponents. S/F select binary32, D/L select binary64 and E or an omitted
marker uses `*read-default-float-format*`. Base 100000000 limbs hold the
exact ratio through rounding to nearest with ties to even, including
subnormals. A sticky bit preserves whether digits beyond the longest
possible midpoint are nonzero. The Lisp printer chooses the shortest
decimal significand inside the same rounding interval for finite floats,
preserves negative zero and includes a format marker when needed.
Resident FASLs preserve the bits even inside quoted aggregates. The
cold native pool still has a narrower graph vocabulary.

The [reader probe](../../tests/selfhost/reader.lisp) runs the complete
READ-TARGET implementation in both native tiers. It builds a small
package world using %WORLD and the regular package operations, then
reads lists, vectors, feature expressions, backquote and shared and
cyclic graphs. It also parses the source text of compiler/core.lisp and
compares every form with the same reader running on SBCL. The comparison
uses symbol names and keyword status because the package identities are
local to each run. This test reads the file without evaluating it.

The cold world rejects unsuppressed `#.` unless
`*READ-EVAL*` is true and both the evaluator and literal validator are
installed. MAKE-WORLD supplies LITERAL-GRAPH for that check. The probe
uses instrumented callbacks to test ordering and rejection. Compiling
the full graph encoder in the target remains separate.

The [literal pool probe](../../tests/selfhost/words.lisp) runs the front
end's ENCODE-LITERAL-GRAPH on a cycle with a shared cons and both fixnum
limits. Each serialized 64-bit word travels as low and high unsigned
32-bit fixnums. The output stream still counts 64-bit words. This
encoder handles the native preview's literal pool. The bootstrap
metadata encoder LITERAL-GRAPH has a wider set of input types.

The cross-compiler still runs on SBCL. A stage-zero feature conditional
in bootstrap/literals.lisp isolates the SB-KERNEL float codecs. The
target uses native bit casts. Binary32 fits in a fixnum. Binary64 uses
two unsigned 32-bit fixnums, low word first, so the literal graph can
preserve every payload without bignum arithmetic. Metadata still writes
eight little-endian bytes. The [binary64 probe](../../tests/selfhost/binary64.lisp)
checks the same adapters against SBCL in both tiers. The [complex probe](../../tests/selfhost/complex.lisp)
checks construction, component access and value hashing.

The [metadata round trip](../../tests/selfhost/literals.lisp) runs both
LITERAL-GRAPH and MATERIALIZE-LITERAL in T1 and allocated T2 with a
minimal world. It checks shared nodes, cycles, an uninterned symbol,
Unicode, a packed bit vector, a ratio and a complex number. MAP-INTO
fills the already allocated vector nodes. This tests the metadata
codec separately from the native loader's narrower literal pool.
The bootstrap TYPE-OF reports known scalar and sequence types and
falls back to T for unclassified instances.

The [expander probe](../../tests/selfhost/expander.lisp) builds a session
and runs EXPANDER-LAMBDA and CALL-NAME in T1 and T2. It checks the
bindings of &WHOLE and &ENVIRONMENT, argument extraction for compiler
macros, SETF function names and exclusion of anonymous lambdas.
Building the lambda expression and installing its code are separate
steps. On SBCL, COMPILE-HELPER uses host COMPILE. On EGCL it requires
a session helper installer. INSTALL-COLD-HELPER lowers the expander
with a copy of its lexical environment and private relocation pools.
It resolves named calls from the session helper table and invokes the
[native installer](abi.md#installing-compiler-helpers). Expansion runs
in the original session's compile-time bindings. This supports nested
MACROLET and the LOOP-FINISH expander generated by extended LOOP.
Local functions and lambdas use the normal closure lowering. The
installer publishes inner bodies first and adds their callables to
the enclosing body's links. Each body takes its own snapshot of
the shared relocation pools before installation.
Special reads and writes follow the actual relocated symbol via
SYMBOL-VALUE and the symbol cell setter. LET uses a single PROGV
binding packet so a freshly interned special needs no boot image index.
The registry helpers resolve package designators in the session world.
The internal EGCL-PRIM::LIBRARY-HELPER macro links the compiler's
own Lisp library bodies for private operations such as CHECK-TYPE
failure and hash table writes. Relocating the private handler,
restart and association stacks to the running compiler lets an
expander invoke STORE-VALUE and resume in the same dynamic context.

DEFINE-CONDITION installs constructors and accessors in the active
session for compile-time definitions. Generated calls share the
condition library's slot protocol and unbound marker. A computed
TYPEP can match a session condition by its symbol or a built-in
condition from the image. Unsupported computed types signal an error.

Private package names use a per-world index and skip occupied names
in the host registry. Resetting *GENSYM-COUNTER* during compilation
cannot reuse a live package name.

Source function calls in native helpers share a session-local cell
per name. The cell holds a variadic forwarding closure and the current
definition. Publication follows successful compilation, allowing
mutual recursion. Calling an empty cell signals an error. Computed
symbol calls consult the active helper table. Ordinary file bodies
continue to use native linkage slots.

The [physical pathname library](../../lisp/pathnames.lisp) runs in
the SBCL preview and in the target. Unix pathnames keep the original
spelling and private copies of the directory, name, type and version.
A leading dot alone does not introduce a type. Directory components
retain :UP for ".." and represent whole-component wildcards explicitly.
WILD-PATHNAME-P can inspect a single component or the entire pathname.
Parsed components with unescaped *, ? or [ retain private pattern text.
PATHNAME-MATCH-P and TRANSLATE-PATHNAME share a physical matcher.
Directory ** can consume zero or more components. A component pattern
matches characters with *, ? and bracketed sets. Translation keeps
directory captures separate from name and type captures. The matcher
advances the latest variable-length run on a mismatch without recursive
backtracking through directory levels.
A literal string supplied to MAKE-PATHNAME stays literal when printed
and parsed again because the writer quotes wildcard characters.
MAKE-PATHNAME distinguishes omitted components from explicit NIL when
copying defaults. Directory :BACK cancels a preceding normal component.
The local host is :UNSPECIFIC and the device is NIL. Only local spelling
is supported for names, types and directories. USER-HOMEDIR-PATHNAME
uses an absolute HOME when available.

COMPILE-FILE-PATHNAME computes a physical output pathname without
opening either file. The default type is "fasl". An output with no
directory inherits the source directory. An explicit relative directory
uses *DEFAULT-PATHNAME-DEFAULTS*. Both compilation and execution use the
same Lisp routine, with the current target defaults in each phase.

The compiler and user image initialize *DEFAULT-PATHNAME-DEFAULTS*
from the launch directory, falling back to an empty physical pathname
when the process cannot provide a namestring. A NIL source in the
interactive compiler protocol requests the initial library batch for
dumping. The first actual input after restore initializes the compiler
before reading and the user window before executing the form. Neither
later forms nor CHDIR overwrite a Lisp binding. Generated &KEY names
also enter the target keyword registry so macro calls using MAKE-PATHNAME
share the keyword identities compiled into the image.

Logical hosts, pattern matching, stream designators and pathname
literal transport remain open. The current objects are all physical.

Cold file calls to missing public functions signal UNDEFINED-FUNCTION
with the referenced name at invocation. This permits independent code
to run when an optional facility is unavailable. The single-file driver
does not yet relink those calls across files. Missing MAIN and private
library dependencies remain link errors.

The cold linker reserves the package entry before wrapping it with
number and condition bindings. It snapshots the registry after reading
all selected libraries so their keyword parameters and the reader's
interned keywords share symbol identity.

Trusted cold files enable #. through COMPILE-HELPER and validate
the result with LITERAL-GRAPH. The standalone lambda reader leaves
the evaluator disabled. File compilation dynamically binds *FEATURES*
to a copy of the target list. Reader conditionals consult this binding
so changes made by compile-time forms affect subsequent reads. Private
libraries and the loaded program start from the original feature set.
The reader still checks *READ-EVAL* and skips
suppressed forms before invoking the evaluator.
Cold FORMAT calls use dynamic control strings because emitted bodies
have no plan table of their own.

## Cold lambda compiler

On Linux x86-64, `compiler/bootstrap/build-cold.sh` generates ABI
definitions and combines whole source modules for Core, templates,
bootstrap and the front end. The image includes the file processor and
structure linker and supports a subset of top-level file processing.
Stage zero uses SBCL to cross-compile the unit to T1. The
`--build-cold` mode saves the compiler unit with a versioned EGCL-COLD
prefix. This is a trusted executable snapshot tied to the matching
runtime, separate from the portable compiler IR and native FASL design.

`egcl --cold IMAGE LAMBDA [NUMBER ...]` installs the unit and passes
the source string to native Lisp MAIN. COLD-SESSION reuses the loaded
package identities for CL, CL-USER, KEYWORD, EGCL-CLTL2 and EGCL-PRIM.
It uses NEW-SESSION to initialize constants and transforms, then registers
the native control and place macros through INSTALL-CONDITIONALS.
The cold tests exercise WHEN, INCF, DO and ROTATEF. READ-TARGET
requires one lambda at this entry and disables read-time evaluation.
COLD-OBJECTS wraps the lambda as MAIN and shares the file compiler's
library discovery and linking. This makes Lisp FORMAT available both
inside MACROLET and in the resulting function. Unknown callees are
errors here. A standalone body keeps the six-value bootstrap protocol.
For multiple bodies the compiler returns a single linked unit with
the package and function tables, as it does for files.
File mode (`egcl --cold-file IMAGE SOURCE [NUMBER ...]`) reads UTF-8
source and runs PROCESS-SOURCE. The session lowers DEFUN actions as
they arrive so later macro definitions cannot change earlier bodies.
The first reference reserves a slot, including forward references.
After checking for missing private definitions, the compiler
resolves structure layouts and emits each body with its slot-based ID.
MAIN is looked up in the final source package. The unit includes lifted
local functions and closures. DEFVAR, DEFPARAMETER and load-time
expressions become private functions at their source positions. A Lisp
entry wrapper runs them once in order before forwarding the arguments
to MAIN. DEFVAR reads its cell with a private sentinel so a previous
binding to NIL suppresses the initializer.

The native file driver passes the source text, absolute pathname and
resolved truename to compiler MAIN. Expansion sees target pathnames in
`*COMPILE-FILE-PATHNAME*` and `*COMPILE-FILE-TRUENAME*`. The load
wrapper binds `*LOAD-PATHNAME*` and `*LOAD-TRUENAME*` while executing
the initializers. All four default to NIL outside these phases.
WITH-STANDARD-IO-SYNTAX leaves their bindings intact. Hosted scripts
and providers supply their own source paths. Compiler image rebuilds
omit this metadata to keep the output independent of build locations.

A native file unit referencing CL:LOAD includes the T1 front end,
emitter and helper installer. The linker compiles these from an embedded
source bundle in a fresh lexical environment sharing the unit's output
pools. This adds substantial compilation time to units using LOAD.
The compiler's initializers run before user actions. Source DEFMACRO
actions register their definitions in order for expansion on first use.

LOAD accepts UTF-8 source paths and string input streams. It processes
forms in :EXECUTE mode in the running window. The resident session
shares package and symbol identities with the application, resolves
calls to its prelinked functions, and retains new definitions for
later loaded forms. Nested loads dynamically bind the load pathnames,
package and readtable and restore the reader's current package on exit.
Compile-time LOAD uses the compilation session instead. The native
regression in `tests/selfhost/load.py` runs with no host tools on PATH.

During source LOAD and COMPILE-FILE, the reader evaluates `#.` with
the current session's T1 compiler and checks the resulting literal.
Binding `*READ-EVAL*` to NIL disables evaluation. Nested reads restore
the enclosing evaluator and literal validator on exit. Resident package
creation and renaming update the running image. FDEFINITION falls back
to that image after checking the session's own definitions.

LOAD also accepts [native FASLs](fasl.md) from the same build. It cannot
yet publish new functions to all prelinked callers. It inherits the helper compiler's restrictions
on definitions such as DEFSTRUCT. Full external format support, printing
each form's results and general file stream input remain incomplete.

WITH-COMPILATION-UNIT evaluates its option forms before binding a
dynamic unit with PROGV. Nested units share the enclosing object unless
the first :OVERRIDE value is true. Expansion and execution both use
this rule, including restoration after a non-local exit. The bootstrap
compiler does not yet accumulate deferred warnings in the unit.

Cold image version 4 records two 32-bit linkage words per symbol,
ordinary function first and SETF writer second. Each is zero for an
unbound name or one plus the slot index. The compiler omits signaling
stubs from these bindings. At expansion time FDEFINITION and
SYMBOL-FUNCTION consult the target session's helper definitions.
A fetched function keeps its identity across later redefinitions.

FMAKUNBOUND clears the compile-time helper cell or, during execution,
publishes a signaling closure through the named call slot. A later
DEFUN in the same source session gets a private body and a load action
that publishes it at the definition site. Its implicit BLOCK retains
the source name. This lets earlier initializers save the old function
and subsequent direct calls receive the replacement's multiple values.
First definitions are still prelinked. When source code references
FMAKUNBOUND, subsequent first definitions also get a load action to
restore any binding removed by an earlier initializer.

This version keeps the six-value lambda result. File mode
returns one vector of fields in the same order as PREVIEW-OUTPUT.
The Lisp compiler assigns IDs for symbols, linked functions, dynamic
bindings, literals and code. It discovers function designators in
quoted graphs before importing libraries. The driver encodes 32-bit
words, UTF-8 strings and verified byte vectors. It then loads the unit
through the existing T1 loader or saves it to a new image. Regenerate
older images with the matching driver.

Stage zero embeds the package, input, numeric, sequence, condition,
output stream, hash and vector sources in the image. File mode reserves private package
identities for them and follows references in dependency order. Each
needed library runs through the native reader and T1 in a fresh session
sharing layout IDs, linkage slots and literal pools with the unit. Its
definitions run in the new window, with no raw pointers into the compiler.
This recompiles whole libraries per file. The test compiles the actual
ABI constants and compiler/core.lisp, initializes the contract table and
compares CONS operand decoding with SBCL. When a file needs the
package library, PACKAGE-ENTRY builds its registry
and binds the current package, read-eval switch and gensym counter before
load actions. Address-taken primitives use the same adapters as stage zero.

The registry publishes package identities, nicknames, documentation and
use relationships immediately. Each package initially retains its list of
symbol descriptors. The first access through %PACKAGE-ENTRIES builds the
name table for that package. Independently, %REGISTRY-HOMES keeps the
original lists paired with their packages until a home lookup or mutation
builds the EQ table. Only home entries participate, so an imported name
cannot claim another package's symbol. Each accessor publishes a finished
table under the current single-mutator execution model. Pending packages
join the home table only after successful registration. Script invocations
share literal descriptors and create fresh mutable indexes, including on
each --next. The reader and REPL update the same indexes as Lisp code.

The cold compiler shares the host build's local home packing pass for
functions exceeding the frame limit. In particular, EMIT-BASELINE itself
needs this pass. The cold test compiles compiler/template.lisp together
with Core, runs that freshly built emitter and compares its entire
increment object with the same sources run by SBCL. The separate
`tests/selfhost/rebuild.sh` test keeps the complete combined source
from stage zero and runs `--rebuild-cold IMAGE SOURCE NEW-IMAGE` twice.
Each process boots the preceding image with an empty environment and
an unusable PATH. The test compares the complete cross-built and
self-built images byte for byte, then compares both self-builds and
compiles fresh lambdas and a file. No bytes are excluded.

The SBCL adapter in `compiler/bootstrap/cross.lisp` creates a separate
target world. Both hosts use COLD-OBJECTS and COLD-UNIT-FIELDS.
Compiler-private closures, initializers and unbound markers get names
from a counter scoped to the current unit. Each remains a distinct
uninterned symbol. User-provided names are preserved. The comparison
covers every field of this native compiler image. Future FASL sections
for retained Core, expansion origins and debug information will need
their own checks.

EGCL reserves at least 1 GiB of virtual address space for old cons
cells per executable window. The mapped core occupies a separate span.
Promotion initializes new cells and extends the occupancy and card
tables on demand. Sweeping visits the initialized prefix and mapped
cells. Reclaimed cells are reused before extending the prefix. The
`--trace` output reports the reserved old cons capacity in bytes.

Compiler images use at least 4 MiB per cons semispace. Large literal
graphs can raise this minimum. A compiler window also triggers collection after 8 MiB of
variable-sized allocations or promotions. These thresholds survive
core restoration. File units and saved applications that link the
resident compiler entry EGCL.XC::LOAD-SOURCE use the compiler budgets
from link time, including the ASDF REPL. Ordinary program windows
retain their smaller allocation budgets. Old cons capacity can still
limit larger units. See the [Alexandria loader measurements](../../bench/fasl/loader.md).

Before the 1 GiB reservation and pressure-driven CLI changes,
three Linux x86-64 runs per configuration of `--trace --cold-file`
on `tests/selfhost/generic-keys.lisp` with the same compiler image
gave median user CPU times of 15.67 s with the original 271 KiB
semispace and 64 KiB object threshold, and 5.95 s with the larger
spaces. Median peak RSS rose from 79,008 to 97,856 KiB. The machine
was under concurrent load. All six runs matched SBCL output.

File mode executes in memory and does not write a persistent FASL.

Run `tests/selfhost/cold.sh` to build once and exercise new inputs from
an empty directory without a host Lisp on PATH. Use `--trace` before
`--cold` to see the size of the generated body.

## Standard classes

The bootstrap compiler records direct superclasses in definition order
and computes precedence using the same algorithm as condition classes.
DEFCLASS installs the class in each requested evaluation phase. Instance
slots live in a traced vector. Each effective slot combines inherited
initarg names and uses the most specific available initform. For
instance slots construction evaluates it afresh when no value is supplied.
For class allocation the defining class owns a traced name/value cell
and evaluates the initializer once. Subclasses reuse the cell unless a
more specific slot definition selects new storage. A supplied initarg
can update the shared cell. SLOT-MAKUNBOUND leaves it unbound across
later construction without an initarg. Readers and writers use ordinary
generic dispatch, including SETF function names. WITH-SLOTS and
WITH-ACCESSORS expand to symbol macros over a single instance binding.

At runtime MAKE-INSTANCE allocates an object with unbound local slots.
It checks supplied keywords against the effective slots and applicable
INITIALIZE-INSTANCE methods before running user code. The standard primary
sets supplied slots and evaluates defaults for still-unbound local slots.
The constructor returns the allocated instance regardless of the value
returned by an around method. The linked entry and resident compiler
share one method table across source and native file loads.

Source LOAD publishes each new generic function through the same function
cell as DEFUN, including the separate SETF writer cell. The resident T1
entry keeps a traced pair in its literal pool. Its CAR holds the method
list and its CDR holds the signature and argument precedence order.
Method replacement updates this pair, so saved function objects and
previously compiled calls see the replacement. After FMAKUNBOUND a new
definition gets a fresh entry and pair. A saved reference to the previous
function continues to dispatch on its own methods.

The resident REPL returns the live generic function for DEFGENERIC and
a STANDARD-METHOD instance for DEFMETHOD. FIND-METHOD looks up the
current method by qualifiers and class specializers. Replacing a method
leaves the previously returned object intact. The registry holds strong
references for the lifetime of the code arena. Prelinked generics and
EQL specializer metaobjects are outside this lookup path.

CHANGE-CLASS preserves the instance identity and replaces the class
and traced fields together after building the new slot vector. Local
slots take the first matching explicit initarg, the former slot value
(including unbound), or a new initializer in that order. Class slots
keep the new class's shared storage. REINITIALIZE-INSTANCE changes
only slots with supplied initargs. The [class change test](../../tests/selfhost/change-class.lisp)
checks aliasing, dispatch, unbound slots and shared storage against SBCL.

The current subset requires known superclasses.
It excludes class redefinition, default initargs and the standard
initialization method protocol. Slot type declarations are unchecked.
The [diamond test](../../tests/selfhost/instances.lisp) checks expansion
and execution in the hosted and native compilers.

## Structure bootstrap

The compiler uses ordinary structures for environments, core functions,
SSA nodes, frame states and register plans. The supplied ASDF 3.3.7 has
no direct DEFSTRUCT forms. Conditions
and standard classes have their own creation, inheritance and dispatch
protocols.

The [Lisp planner](../../compiler/bootstrap/structures.lisp) describes ordinary
structures using target symbols and lists. It can describe the compiler's
records before an EGCL structure constructor exists. A slot index refers
to logical payload order. The header and the allocation stride follow the
[representation contract](representation.md#headers-layout-lifetime-and-identity-hashes).
An included layout is a prefix. Child defaults and reader names may change
without changing the parent's descriptor. A keyword constructor uses
private variables so a slot named T, NIL or a special variable cannot
capture a binding. A by-order-of-arguments constructor has a separate
lambda list and ordered expressions for the slot values.

The expander produces target DEFUNs with symbolic layout names. The
preview linker assigns IDs in source order once it knows the entire
unit, including provider files. It resolves each inherited slot against
each descendant's effective descriptor. A parent's writer therefore
enforces a child's narrower bounds, even when the parent came from an
earlier file. These guards assume a closed unit. Loading new descendants
into an open image will need invalidation or a dynamic subtype path.
Persistent FASLs must retain the symbolic dependencies.

The [shared emitter](../../compiler/template.lisp) checks the instance tag
before accessing the 32-bit layout ID. A T2 miss resumes T1 at the
operation before the store. Allocation, copying and writes use the
[heap](../../runtime/src/heap.rs) for physical storage and remembered cards.
The copier uses the actual layout and copies every tagged slot shallowly.
The normal argument binder handles positional and keyword constructors.

After a release build, run `tests/bootstrap/native-structures.sh`. It
extracts all 47 current top-level DEFSTRUCT declarations from the
compiler and bootstrap sources, builds one unit and compares T1 and T2
with SBCL. The inventory calls every constructor and predicate. The
ordinary run requires zero deoptimizations. It checks independent WORLD
and SESSION defaults, ENVIRONMENT's quoted optimization policy and a
BODY-CODE byte buffer grown beyond its initial 128 entries.

A separate pressure run keeps the same buffer reachable through a
SESSION action vector and function table. It also uses the buffer as a
WORLD identity key. The T2 run transfers to a mapped T1 poll to collect.
These tests execute the records and their operations. SBCL still hosts
the compiler that produces the test unit.

List and vector representations (eg2-25i) are a separate branch. Their
objects obey sequence layout and indexing rules, including name markers
and initial offsets. They do not require ordinary structure instances.

### Evergreen evidence

At Evergreen revision `c0926876`, `eval_defstruct` in
`crates/egcl/src/cli.rs` translates ordinary structures through DEFCLASS.
It handles constructor and accessor policy in Rust. The list and vector
expander in `lib/boot.lisp` around lines 6383–6612 already expresses that
policy in Lisp. The reusable ideas are the separation of constructor
parameters from slot order, inherited layout prefixes in
`crates/egcl-stdlib/src/clos.rs`, and preserving syntax while expanding
initializers in `crates/egcl-compiler/src/macroexpand.rs`. The old evaluator
and bytecode instructions are unnecessary here.

To exercise the sibling's original declarations in addition to EGCL's
own tests, run the following from the repository root.

```sh
(cd tests/bootstrap && sbcl --noinform --script structures.lisp "$HOME/git/evergreen/")
```

This reads the constant-slot and slot-writer fixtures and the Gabriel
structure access benchmark. It checks the declarations without loading
the sibling implementation or executing its test programs.
