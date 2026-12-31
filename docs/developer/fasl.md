# Native FASLs with mandatory core IR

COMPILE-FILE uses the same template emitter as live baseline compilation, including for ordered load thunks. LOAD installs ready-to-run native code. Each function also carries the versioned, macroexpanded core IR shared by the compilers. T2 can optimize or inline a loaded definition without source files, a reader, repeated expansion or replaying compile-time effects. IR is never interpreted.

Use one target per file. Header includes magic, format, ISA, OS ABI, feature mask, byte order, tag and calling versions, primitive and map versions, IR version, size and section directory. Require checked offsets, alignment, non-overlap and content digests. A function directory links definition ID to text, fixups, traceable literal graph, imports, source and lexical ranges, unwind and root maps, resume keys, profile-site schema and IR slice. IR preserves control and effect edges, declarations, value contexts, lexical IDs, capture layouts, constants by ID, source origins and loop identities. Bind code and IR to the same semantic digest. Serialize neither process addresses nor live profiling assumptions.

Validate directory, required sections, IR structure, resume references and versions before Lisp effects. Reject incompatible files with a diagnostic before executing any thunk. Do not silently reinterpret or rebuild. Keep validated IR bytes mapped and decode graphs on demand. Cache by definition revision. Retain backing storage across redefinition while referenced. Allocate roots, relocate writable text, synchronize caches, seal RX, register metadata and publish definitions in load action order. Intern symbols and establish packages at their proper execution phase. Thunks implement LOAD-TIME-VALUE and MAKE-LOAD-FORM sequencing. Report partial effects on failure and never replay them implicitly.

Test fresh processes at distinct bases with source unavailable, expansion counters and baseline emitter disabled for precompiled bodies. Require zero re-emission, correct symbol identity, GC, debugger lookup, redefinition and subsequent SSA, OSR and deoptimization from the stored IR. Corrupt each section and mismatch a valid IR with another body. Reject before effects. Record file sizes by section, validation time, mapped versus resident bytes and first-call latency.

## FOP programs and body selection

The resident writer emits **EGF5**. Its load operations
(FOPs) run only during LOAD. Each group has its own operand stack,
literal pool and local callable table. Groups run in source order
after file-wide structural preflight. The file header and EGC1 objects
retain their existing sizes. Each group with code ends with a new
four-byte checksum. Recompile EGF4 and older files. A version mismatch
fails before any definition or package effect.

The EMG1 root is a simple vector containing NIL, a simple octet
program, a vector of body descriptors (or NIL for no bodies), then
one to six literal operands. NIL gives the Core verifier an identity
without package lookup. Each body descriptor pairs its pools with
its Core. The object table preserves sharing between these fields
and operands, including forward edges and cycles. Only fresh, fixed
compiler descriptors are split into fields. A user list stays one
literal. The symbol spelling dictionary spans the file, while actual
interning occurs in the proper group. In a FASL pool, tags 128–255
construct fixnums 0–127 directly. Standalone bootstrap metadata
retains its existing integer encoding.

| Byte (decimal) | Stack and table effect |
|---|---|
| 0–5 | Push the indicated literal relative to root slot 3. |
| 18, 20, 21, 22 | LIST consumes 2, 4, 5 or 6 operands and pushes one descriptor in source order. |
| 32 | LOAD-CODE consumes the next native section and matching body descriptor. Resolve imports, install it and save the callable in the next local slot. Keep the descriptor on the stack. |
| 64–68 | Finish with PACKAGE, DECLAIM, SELECT, GENERIC or CONSTANT. No code is allowed. |
| 69–78 | Finish with EXECUTE, CONDITION, METHOD, SPECIAL, FUNCTION, MODIFY, PLACE, MACRO, COMPILER-MACRO or TYPE. Use the last callable. |
| 79–84 | Finish with LAYOUT, CONSTANT-INIT, READER-METHOD, SHORT-DEFSETF, DECLARATION or LONG-DEFSETF. LAYOUT and SHORT-DEFSETF have no body. |
| 85 | INLINE-FUNCTION publishes the last callable and records its checked inline interface. |

Preflight checks the terminal opcode first. Its signature determines
the exact shape of the preceding stack program. CONSTANT, MODIFY,
both DEFSETF forms and INLINE-FUNCTION use two fields, GENERIC and
METHOD four, READER-METHOD five and CONDITION six. These
require exactly that many pushes and one matching LIST. Other effects
require a single push. Only LOAD-CODE may follow the operand prefix,
once per body, before the single terminal effect. Reject unknown
instructions, out-of-range operands, missing or extra bodies, stack
mismatches and trailing bytes. A typical DEFUN emits 0, 32, 73.
For this single-body FUNCTION program, the loader can pass the name
directly to the installer and publish the returned callable. Preflight
has excluded local imports, so no local callable table is needed.
A DEFMETHOD with one helper emits 0, 1, 2, 3, 20, 32, 32, 71.
The second body may import the first by local ordinal. This restricted
grammar bounds stack depth and needs no arbitrary jumps. Lisp errors
during execution retain earlier effects.

### Lazy T1 compilation (design for a subsequent format)

Keep the action language independent of body representation. EGF5
requires native text for every body. In the next format, add a body
directory with separate descriptor and native counts. Give each
descriptor a Core slice, pools, entry signature, closure layout,
source identity and optional native section index. Use a reserved
body opcode, 33 (DEFER-CODE), to consume a descriptor without consuming
native text. Both body operations produce the same callable slot.
Version the change and reject opcode 33 in EGF5. Check every slice,
Core contract, import kind, local ordinal and native index before
effects. The presence of Core alone never licenses reuse across targets
with different reader features, primitive semantics or ABI.

* **Compile-file.** Expand once and retain Core for every body. Keep
  executable code for compile-time effects, the compiler itself,
  initialization thunks and bodies selected from a compatible startup
  profile. Omit T1 emission for other file-only bodies. A compile-time
  invocation may still demand native code. Never rerun its effects at
  load time unless the source also requests load-time execution.
* **Load.** Resolve symbols, identity-sensitive constants, link cells
  and local callables in group order. Capture these roots with a
  validated Core slice. Publish an ordinary callable pointing at a
  shared first-call stub. DEFER-CODE cannot defer an effect. EXECUTE
  and SPECIAL invoke the last callable before advancing. A macro,
  method or ordinary function called by an initializer can force
  compilation transitively. Merely taking a function object does not.
* **First call.** On the fiber's existing stack, enter a registered
  stub with a precise frame map before any poll. Save the callable
  including closure context, raw argument count and supplied register
  arguments. Keep overflow arguments rooted in their ABI locations.
  Across waits retain tagged roots and offsets, never interior
  pointers. Restore the exact incoming state, remove the stub frame
  and tail-jump to the published entry. The original caller receives
  all values or a non-local transfer through the ordinary ABI.
  Subsequent calls pay no lazy-state test.
* **Ownership.** Use one compilation ticket per code revision shared
  by closure instances. An atomic claim transitions cold to compiling.
  Schedule the job on a compiler worker and park competing fibers
  without holding loader or linkage locks. The worker emits from
  private Core and captured pools, without invoking user expanders or
  forcing other callees. Bind recursive references to callable slots.
  Keep the worker's dependency closure precompiled. Detect a recursive
  wait on the same ticket and signal a compilation error rather than
  deadlocking. Bootstrap without workers can execute the same job
  synchronously.
* **Publication.** Verify, relocate, seal and synchronize instructions
  using the target protocol. Register GC, unwind, debugger, profiling
  and resume information before publishing the entry with release
  ordering. Wake waiters only after success or a recorded failure.
  A failed or cancelled job releases unpublished resources and wakes
  every waiter. Signal the failure on the invoking fiber with an
  explicit retry restart. No automatic replay of the load group.
* **Lifetime.** Redefinition publishes a new callable. A late job can
  serve a captured old callable but cannot overwrite the new binding.
  Retain mapped slices and traced pools through live callables,
  frames, debugger references and compiler jobs. T2 consumes the same
  revision's Core. Provide its T1 recovery targets before speculative
  entry. Saved images preserve cold descriptors or force them before
  stripping the compiler. Never serialize pending tickets or raw PCs.

Compare native, mixed and Core-only caches in fresh processes.
Count bodies and Core operations actually forced during LOAD and
through first use, separately from background work. Include unused
definitions, simultaneous first calls, callbacks, recursive closures,
large APPLY, multiple values, transfer through UNWIND-PROTECT, moving
GC while parked, redefinition during emission, failure and retry.
Report first-call tail latency, peak RSS, bytes, clean build time,
cached load and first use. Keep the eager control until measured
first-use and latency results justify changing the default.

### EGF4 measurements

On Linux x86-64, compare 6493ed7 with the FOP writer and loader in
isolated release builds. The 51 Babel and dependency files shrank
from 11,460,239 to 11,446,869 bytes. Native text remained 5,328,968
bytes. Run loader_pair.py --babel on CPU 3 with the pinned ports,
fresh processes, unchanged timestamps and both UTF-8 conversions.
[21 pairs](../../bench/fasl/babel-fop-pairs.csv) gave cached medians
of 286.78 and 289.16 ms. The paired median ratio was 1.0104 with
a bootstrap 95% interval of 0.9999–1.0178. Through first use the
ratio was 1.0105 (0.9994–1.0182). This establishes no speedup.

In a [separate CPU 3 run](../../bench/fasl/babel-fop-cpu3.csv) using
babel.py, cached medians were 277.85 ms for EGCL and 152.67 ms for
SBCL. Single clean requests including dependencies took 7.34 and
1.48 seconds. These runs exclude the separate T1 label index changes.

## Resident bootstrap format

The native Linux x86-64 file driver embeds the resident compiler when
a program uses LOAD or COMPILE-FILE. The first binary format is for
trusted, same-build inputs. Its little-endian header is as follows.

| Offset | Contents |
|---|---|
| 0 | NUL, E, G, F |
| 4 | One byte each for format, target, ABI, tag, call, map, primitive and Core schema |
| 12 | 32 ASCII bytes identifying the executable and compiler image |
| 44 | Unsigned 32-bit length of the remaining payload |
| 48 | Adler-32 over the entire payload |

The writer packs the payload once and uses that vector for both the
checksum and binary output. Both paths start Adler-32 at 1 and carry
the state across blocks of at most 64 KiB. This bounds the time between
poll opportunities. The reader verifies the entire payload before
section preflight and load actions.

The payload holds ordered actions. Each has a length-prefixed EMG1
metadata graph, a body count and that many length-prefixed EGC1 T1
objects. All counts and lengths use unsigned 32-bit words. The graph
contains the FOP program, its literals and one pool vector and Core
record per object. Imports name a function, a compiler service or a
previous local body. Native bytes contain relocation indices.
The last object implements the action. Package and package-selection
actions have no bodies. The target byte identifies the architecture
and native ABI used by the emitter. Each EGC1 target must match it.
The build fingerprint further restricts reuse to the same image.

When the body count is positive, a little-endian u32 follows the last
object. It is Adler-32, starting at 1, from the first byte of the
metadata length through the final byte of native code, inclusive.
This binds the ordered objects to their Core and literal graph even
if the outer file checksum is regenerated when copying sections.
These checks detect accidental corruption in trusted build products.
Never load an untrusted executable file.

In 11 fresh Linux x86-64 processes on a shared host, 100 definitions
of the form `(defun probe-N (x) (+ x K))`, with K from 1 to 100,
produced 101 groups including the definition recorder. The 82,167
bytes comprised 31,144 text, 13,804 Core-only data, 20,042 other
graph data, 6,060 object headers, 6,535 fixups, 404 call words,
2,510 state records, 1,264 framing and 404 group checksums, all in
bytes. The median LOAD took 16.03 ms against 15.70 ms on 67a9f025.
A separate read and preflight after loading took 2.75 ms. The
first checked call took 8 microseconds in both builds. The process
gained 420 KiB of executable mappings and 420 KiB of executable
resident memory in both builds, including REPL activity. The final
function had a different code address in every process. The reader
currently copies the payload into an octet vector. File mapping
and lifetime management for retained Core are tracked in eg2-qzd0.

### Linux x86-64 EGC1 records

The final four u32 fields of the 60-byte header are text size, flagged
fixup count, call count and state count. Bit 31 of the fixup count
selects compact records for the whole body. The remaining 31 bits
give the count. Sections follow in order as fixups, call words, states
and text. A fixup stores offset, kind and value. A state stores operation
ID, phase and PC. Each triple uses three u32 fields when the flag is
clear and a little-endian u16, u8, u16 without padding when set. Calls
remain u32 in both cases. The low 30 bits of the call count give the
number of PCs. If bit 31 is set, the PC array is followed by one root
mask per PC, each u32 or, when bit 30 is also set, u64. The low 31
bits of the state count give the number of states. Bit 31 signals
inline poll records between the states and text. Each such record uses
three u32 fields, even in a compact object. Text occupies the final
text-size bytes.

The resident FASL writer selects compact records only for text up to
65,535 bytes with representable IDs, kinds and targets. Wider bodies
use the original representation throughout. Both readers check the
exact aggregate length in 64-bit arithmetic before reading the first
record. Preflight checks ordering, return maps and resume points for
every object. The enclosing file still requires the exact build
fingerprint.

Native helper bodies address their pool slots directly. The compiler
reserves the first 64 MiB of its helper code window for these slots,
starting with one writable page and doubling writable capacity in place.
Only successfully installed slots become GC roots or saved image entries.
On 64-bit targets the prefix holds 8,388,608 slots. Exhaustion signals a
storage error. The arena retains installed bodies and their roots for the
lifetime of the window, including across forced ASDF rebuilds.

The Linux x86-64 helper arena can transfer verified metadata to the
installer once, in file order. Buffer up to 256 objects and 3 MiB of
serialized bytes per arena, plus their decoded metadata. Save a private
copy of each complete object. Never retain a borrowed slice, a movable
address or a resolved pool reference. The input offset only selects
the front candidate. Compare every byte, including header and text,
before taking metadata and borrowing text from the current vector.
Resolve pools and apply relocations at installation as usual.
Beyond 256 objects, retain up to 65,536 offset ranges within the same
3 MiB limit. Once the queue empties, reverify those ranges against
the current vector in groups of up to 256. Stop on invalid input and
let the corresponding install report the error.

For consecutive equal-size bodies, the installer may fill the spare
space on a new helper text page before sealing it. It predicts slot and
counter offsets using the current body and patches only supported
relocations. It creates no future bindings, roots, counters or callable
entries. At each action, relocate the verified body independently and
compare the complete result with the sealed bytes. A mismatch discards
the unused tail and retries on a new page. Never reopen executable
pages for writing. Each successful action publishes just its own body
and initializes its own writable counters.

Live compilation can install unrelated objects between actions.
An unrelated offset leaves the queue alone. A byte mismatch at the
expected offset discards it. A nested preflight may replace it. Every
miss goes through full verification. If a load exits early, any unused
prefix is still bounded and owns no Lisp roots. The queue is transient
and absent from saved images.

Number links separately for each native body. Repeated calls to an
EQUAL function name, including (SETF name), share one import index
within that body. Resolve the name through its mutable cell at load
time so later redefinitions remain visible. Emit a nested body before
its parent and add only the local callable to the parent's links.
Symbols and literals retain their identity across the action.

Core schema 11 retains the nine fields of the saved compiler image in
order (arity, minimum, rest flag, home count, instructions, types,
NOTINLINE sites, trip tests and recovery data). Rebuild older files.
Each instruction starts with the count of following words, including
the site ID and opcode. CAR, CDR, CHAR-CODE, CODE-CHAR, SVREF,
AREF, CHAR, SCHAR, indexed stores, ADD, SUB, RATIONAL-PRODUCT,
RATIONAL-DIVIDE, RATIONAL-NUMERATOR, RATIONAL-DENOMINATOR, REAL-COMPARE
and BRANCH-REAL-GE can carry a trailing unsigned 32-bit failure link.
A branch keeps its target immediately before this link. The link
indexes the same linkage table as a named call.
The index is local to the body for a file action. Older decoders would
reject the extra operand, so the loader rejects schema 10 at the header.

The instruction field normally pairs a simple octet vector with a
simple dictionary vector. Read the bytes as little-endian 16-bit
tokens. Values below 32768 denote themselves. Subtract 32768 from
any other token to get its dictionary index. The writer assigns
indices in first-use order by EQ. Entries are normal action graph
objects, including uninterned symbols shared with native pools.
Bodies needing more than 32768 dictionary entries use the original
flat vector of graph references instead. Linked compiler images
continue to use flat vectors.

Preflight reads tokens directly, rejecting partial words and invalid
indices even for opaque operands. It looks up existing keyword
opcodes before interning symbols. Each keyword spelling in the file
dictionary has a private slot for its operand contract. Only an opcode
use fills the slot. A keyword used as data need not name an operation.
Every instruction still checks its own arity, frame bounds and operands.
Preflight leaves a separate symbol slot empty. During execution the
resident loader can reuse a keyword resolved by an earlier action in
the same file while the registry still has its original keyword
bindings. A package edit invalidates the shortcut. Both slots expire
with the file's load actions.
Independent operands are checked in place. The shared operand decoder
checks packet combinations and overlapping destinations in validation
mode. A temporary argument list grows to the largest arity in one
action. Its suffixes are reused.

For adjacent single-body function definitions with the same metadata
length (at most 4096 bytes), preflight can reuse the last validated
graph. The decoder records the boundaries of each node. The Core
validator records immediate fields whose entire 15-bit range is legal.
A masked comparison checks every bit except those fields and Latin-1
name bytes for private symbols and the final function name. The high
bit distinguishing an immediate from a dictionary index must match.
The only new dictionary entry must be the final node, so all earlier
references still select the same descriptors. A mismatch or unsupported
record uses the full decoder. Each group still passes native object,
target and binding checksum checks before any load action.

When constructing the mask, record the symbol references in node
order, the octet wrappers, the vector indices and the pair positions.
The mask fixes all four lists for every matching action. This lets the
loader visit just those positions during reconstruction. Each action
gets its own node vector, byte arrays, private symbols and function
name entry. Resolve names in the original order at execution time,
including the usual checks for changed packages. Allocate all pairs
and vectors before following any edges so cycles and shared tails
survive without sharing mutable shells between actions. The plan
expires with the load.

After preflight the loader consumes each action's private node vector
as its object table. Integers are already final. Conses and general
vectors keep their indices until every object has a shell. Resolve
complex components before populating hash tables, then replace the
indices in each pair and general vector once, including cycles. Bit
and octet vectors hold data and never undergo index substitution.
Replacing a symbol entry leaves the shared description intact for
later actions. Non-consuming bootstrap callers get independent copies.

On x86-64 the live compiler worker receives a private copy of the
optimizer input. Named, fixed-arity bodies with no reader imports or
additional metadata can transfer packed instructions unchanged. The
worker message starts with a zero byte, followed by one byte each for
arity, home count and dictionary length. Each Latin-1 spelling has a
seven-bit length with the high bit set for a keyword and clear for a
private symbol. The remaining bytes are the packed instructions.
Dictionary indices preserve repeated references to each private label.
For repeated single-body graphs a load keeps one private dictionary
prefix of at most 4096 bytes. Reuse requires matching arity, home count
and dictionary size, identical keyword symbols and unchanged keyword
bindings. Each message still gets its own bytes. The loader validates
and rewrites each private spelling and copies the current instructions.
A changed dictionary falls back to ordinary encoding.
Other inputs, including local and generic bodies, use EMG1. This
transient message never changes the file format or retained Core.

In the symbol pool, strings import the image's private condition stack
symbols and unbound marker. LOAD resolves these four names against the
executing image. An ordinary uninterned symbol keeps its own identity,
even if its printed name matches a stack variable.

EMG1 node 25 carries a 32-bit length and one byte per Latin-1
character. It loads as a SIMPLE-BASE-STRING. An ordinary CHARACTER
string with the same text uses node 5 or the string pool, so the
loader preserves each literal's array element type.

EMG1 node 12 carries a 32-bit length and that many raw octets.
References share one specialized vector. The resident writer rejects
adjustable, displaced and fill-pointer octet vectors. The host reader
still rejects arrays whose requested element type may have been lost
to host upgrading.

EMG1 node 13 carries a test byte (0 through 3 for EQ, EQL, EQUAL,
EQUALP), a 32-bit edge count and alternating key and value indices.
The initial format accepts target fixnum keys. Sort keys numerically
before numbering children. Allocate all table shells before restoring
entries so values can refer back to their table. Require increasing
keys and rebuild hashes using the target table operations.

The following compact EMG1 tags preserve the same node numbering.
The reader also accepts the original tags. The FASL build fingerprint
still has to match the running compiler.

| Tag | Payload |
|---|---|
| 14 | One little-endian unsigned 16-bit integer |
| 15 | Vector with a u32 length and that many u16 node indices |
| 16 | Table as in tag 13 with a u32 edge count and u16 node indices |
| 17 | Symbol as in tag 1 with one Latin-1 octet per character |
| 18 | Little-endian u32 index of a previous interned symbol description |
| 19 | Cons with little-endian u16 indices for CAR and CDR, in that order |
| 20 | FASL-only hash constructor with test byte, u32 word count and alternating u16 keys and values |

Tag 21 stores a physical pathname as a u32 character count followed
by that many little-endian u32 Unicode scalars. Preserve the original
namestring, including relative directories. Validate the span and
scalars during preflight. The receiving world's pathname reader runs
once per node when the loader materializes the action.

Tags 24 and 26 store unsigned and signed 16-bit vectors, respectively.
A u32 element count precedes the packed little-endian values. Tag 26
uses two's complement, so the bit pattern `0xffff` represents −1.

Tag 27 stores a numeric vector. A one-byte kind and u32 count precede
the packed little-endian elements. Kinds 1 through 8 denote signed 8,
unsigned 32, signed 32, unsigned 64, signed 64, IEEE binary32, fixnum
(signed 64 within the target fixnum range) and unsigned 62 (stored in
64 bits), respectively. Kinds 9 through 12 hold unsigned 7, 15, 31
and 63-bit integers in 1, 2, 4 and 8 bytes.

Tag 20 embeds unsigned values directly. A table with even one wider
key, non-immediate value or self-reference uses the general encoding.
The table itself still owns a node ID and may have multiple incoming
edges. Verify that the test byte is 0–3, the complete payload fits,
and the word count is even and at most 131,072. Populate the private
table during preflight, requiring strictly increasing keys. The same
builder handles object references and inline words. Bootstrap structure
interfaces retain the graph representation. Rebuild FASLs for the new
compiler fingerprint.

On Linux x86-64 this reduced Babel's cache from 11,446,869 to
11,211,668 bytes relative to e532052. CPU 3 release runs with
loader_pair.py --babel on the pinned ports gave 291.83 to 289.54 ms
in [21 pairs](../../bench/fasl/babel-table16-pairs.csv) and 287.44 to
285.27 ms in [21 more](../../bench/fasl/babel-table16-repeat.csv).
The paired median ratios and bootstrap 95% intervals were 0.9922
(0.9884–0.9993) and 0.9889 (0.9807–0.9998). Through first use the
ratios were 0.9925 and 0.9894. A [separate comparison](../../bench/fasl/babel-table16-cpu3.csv)
gave cached medians of 280.91 ms for EGCL and 153.49 ms for SBCL,
with single clean requests of 7.29 and 1.53 seconds. These runs
exclude the separate T1 label index experiment.

The writer selects 15 and 16 for graphs of at most 65,536 nodes,
including the root. Larger graphs use 6 and 13. Vector lengths and
edge counts can exceed 65,535 in either case. Check the entire span
before allocating and each index against the node count. Tag 17
requires both package and symbol names to fit Latin-1. Otherwise
write both with u32 scalars. Retain the absent-package marker and
the exact spelling, including embedded zero characters.

Tag 5 string literals always use u32 scalars. Check the entire byte
span before allocating a string. When all three high bytes are zero,
the low byte is a valid scalar. Otherwise apply the full scalar check,
including surrogate rejection. A consuming load takes the decoded
string itself. A non-consuming materialization copies it once per
node so repeated references retain identity within each result.

EGF format 3 introduced tag 19. Use it whenever both indices fit, including
in graphs with more than 65,536 nodes. Otherwise use tag 2 with two
u32 indices. Check the complete record against the section boundary
and both indices against the graph size before allocating the pair.
Forward references, cycles and shared tails use the same node numbers
in either encoding. EGF4 retains this tag.

Each file starts with an empty symbol dictionary as in format 2. Append
each tag 1 or 17 record with a package in encounter order, starting at
index zero. Tag 18 must reference an existing entry and never adds one.
The writer keys entries by the exact package and symbol name pair.
Uninterned symbols stay local to their graph. In the native loader a
tag 17 record without a package can take ownership of its freshly
decoded Latin-1 name. The node then holds the uninterned symbol
directly. It is neither a dictionary entry nor an import key, and
requires no package access. Wide names still use the symbol descriptor.
Standalone structure sections have no dictionary and reject tag 18.
Each load action resolves names against the current package bindings.
After preflight the resident loader can store an ordinary symbol in
place of its dictionary spelling. Its name survives even if a later
action detaches it. Reuse requires a nonempty home that is still the
package registered for the original designator. Otherwise LOAD resolves
the symbol name again, including imported and inherited names. NIL is
a resolved symbol too.

LOAD checks the envelope, checksum, graph edges, packed instruction
boundaries, operand contracts and native objects before running the
first action. It resolves symbols in action order and installs code
through the compiler arena. The loader retains the packed fields and
resolved pools by callable identity. EGCL.XC::LOADED-CORE returns
fresh operation lists and the original pools as its second value.
The source-free test in tests/asdf/repl.py forces T2 emission and
executes a previous definition after reload. Macro definitions load
their compiled expander. Compile-only forms generate no load action.
The source reader and T1 emitter are unnecessary for these bodies.

DEFINE-CONDITION emits a native constructor and a description of its
direct parents, precedence, slots, defaults and report function. During
compilation the plan stays local to the file. Loading publishes both
the callable and the plan, so later files can define subclasses without
reading the parent source. Generated helpers for inherited initforms
and reports use the defining package and condition name in their names.

This milestone still decodes graph records into heap vectors at load.
Only reconstruction of Core functions and operation lists is deferred.
The checksum detects accidental damage and provides no authentication.
Import resolution still occurs per action, so a later error can leave
earlier effects visible. Mapped sections, independent semantic digests, complete
source and debug metadata, T2 imports and installation in the permanent
code registry remain part of the full format described above.

## Compiler warmup

Ship compiler hot paths as reproducibly ahead-of-time optimized native image bodies alongside baseline code and core IR. Build these with static SSA optimizations, no process-specific profiles or speculative dependencies, only proven lexical inlining and normal rebinding through slots. Verify feature compatibility and retain a baseline-only bootstrap path. Measure image startup, first compile, first FASL load, tenth compile and sustained emission for baseline-only, static optimized and adaptively warmed images. Include the cost of producing and loading the image separately.

## Compile-time imports

The [preview](preview.md#compiling-several-files) implements the
in-memory step for symbol-named functions. It snapshots declared
inline core and its source file and action ordinals before closed-unit
return lowering. Imports require the same target world, symbol, slot,
revision and matching core including type facts. The preview assigns
revision one to each unique definition. Only eligible binary arithmetic
leaves inline, with a binding guard. Imports install no compile-time
helper or load action. The resident compiler also accepts a file manifest.

```lisp
(compile-file "consumer.lisp" :inline-files '("provider.fasl"))
```

Each listed file passes the same target, version, build, object, Core
and group checks as LOAD. Preflight indexes INLINE-FUNCTION records
by exact package and symbol names and a SETF flag. It neither interns
the producer's symbols nor runs its actions. The index lives in the
consumer compilation session. The last matching export wins. A
provider macro still needs a separate compile-time dependency.

The first interface covers fixed two-argument functions declared INLINE
whose Core returns exactly the sum or difference of the arguments in
order. A group stores the name and operation alongside the full Core.
On installation the loader checks the operation against that callable's
retained Core. The consumer records a symbolic dependency containing
the name, operation and group checksum. A match pins the provider in a
traced slot. After evaluating arguments once, T1 compares that slot
with the current named slot. A different definition uses the ordinary
call path with its full multiple-value protocol. A stale or missing
provider at installation permanently takes the ordinary path for that
consumer. NOTINLINE and unsupported bodies emit ordinary calls.
[Fresh-process tests](../../tests/asdf/native-fasl.py) exercise both paths,
a replaced provider, source removal, ordered effects, moving GC,
registry lookup and SSA recovery and OSR fixtures.

The broader design below also covers general inline bodies and
independently addressable Core slices.

Provide a separate export index keyed by target package and exact symbol, including SETF names, lexical origin, semantic revision, declarations, dependency versions, core offset and digest. A producer DECLAIM INLINE retains an inlineable core body. When the build manifest makes that interface available, import it into the consumer compilation environment without executing unrelated runtime load thunks. Distinguish importing IR from making helpers callable. Compile-time helpers and expanders require explicit phase dependencies per [bootstrap](bootstrap.md). Normal LOAD still performs its ordered actions.

Honor local NOTINLINE. Without a compatible body compile a normal call. Record every inlined dependency in the consumer, check on installation and choose guarded dispatch for replaceable definitions. Reject stale unguarded dependencies and request recompilation. Test two files in a clean process with producer source hidden, inline enabled and disabled, a changed provider and no duplicated macro or load effects.

### Resident structure layouts

The bundled compiler records a bodyless `:layout` effect before the
definitions generated by each ordinary DEFSTRUCT. COMPILE-FILE works on a
private copy of the layout registry. LOAD assigns numbers starting at
`#x40000000`, above the reserved image range. The key is the structure
symbol, so equal names in different packages remain distinct. Reloading a
compatible plan preserves the number and existing instances. Changing
slot names, order, type or read-only status is rejected.

Only bodies with structure operations carry a third metadata field. It
lists symbolic descriptors in operation order. LOAD resolves them against
the destination registry and compares the results with the saved Core.
Equal descriptors use the saved native text. If the IDs differ, T1 emits
that body again from relocated Core and retains the corrected Core for T2.
No source reading or macro expansion is needed. The
[resident regression](../../tests/asdf/structures.py) loads two independently
compiled libraries in both orders with their sources removed.

A resident `:include` records the parent's slot signature in the layout
effect. LOAD rejects a missing or incompatible parent before publishing
the child. Previously compiled predicates, TYPEP tests, readers, writers
and copiers still have their original list of accepted IDs. On a miss
they call a private helper through a `:layout-miss` link. The helper
compiles a native dispatch over the current descendants on demand and
caches it until the layout registry grows again. A predicate with no
new layouts can immediately return NIL. Refreshing the dispatcher
preserves saved function objects and uses the child's own size and
slot constraints. The bootstrap compiler knows its entire layout set
before emission and needs no fallback.

### Structure interfaces

The [bootstrap metadata codec](../../compiler/bootstrap/metadata.lisp) writes
a structure section independently of native text. The outer FASL must
supply integrity, ABI checks and package dependencies. The bootstrap
test uses trusted sections in a fresh target world. The preview CLI
still accepts source providers only.

The section starts with ASCII `EMG1`, then a little-endian u32 node
count and that many records. The root is node zero. Edges are indices
and may refer forward. Record tags occupy one byte. Except for the
compact tags above, edges and Unicode scalars occupy u32 words and
integers carry a sign byte, u32 byte count and minimal little-endian
magnitude. Strings are counted Unicode scalar arrays.
Floats retain their IEEE bits. Symbols carry their target package and
exact name, with package length 0xffffffff for uninterned symbols.
Repeated references to a private constructor variable use one index.

The version-one root is `#(:structures 1 plans)`. Plans follow definition
order and keep symbolic layout names. Import requires existing target
packages. It can intern symbols in that compiler world. It checks the
whole section before publishing layout or function declarations, including
parent prefixes, read-only slots and generated function conflicts.
Import runs no defaults, binds no helper functions and appends no load
actions. Consumer linkage assigns physical layout IDs.

`tests/bootstrap/run.sh` compiles a consumer from the producer session,
removes the provider source and repeats in a new process from the binary
section. The generated T1 objects must match byte for byte. The test also
round-trips all compiler declarations and rejects corrupt sections.

## Transient compile-time code

In self-hosted compilation, COMPILE-FILE uses short-lived native template arenas for MACROLET expanders, compile actions, reader evaluation and constant initializers. The SBCL-hosted driver uses host compilation for these operations. Durable global expanders and escaped functions require durable ownership. Distinguish lifetime by reachability, never by syntax alone.

Accumulate independent code in writable page batches. Flush on first invocation, dependency boundary or capacity. Never defer execution past the next dependent read or expansion just to fill a page. Relocate, validate roots and unwind rows, seal RX and perform target cache synchronization before publishing. No writes to executable pages. Keep minimal source, GC, stack and profile registry records available from first execution. With debugging active, emit and register full DWARF per sealed batch before use. Otherwise defer conversion to GDB ELF until requested. Provide an explicit attach handshake to materialize retained batches. Registration cannot retroactively recover discarded code.

End a compilation scope by retiring its arena in bulk. Pin any segment with an escaping closure, handler, active frame, queued sample or retained debug view. Reclaim retired pages at an existing safe epoch after all owners leave, never stop the world per expander. Unregister debug objects before reuse. Track stranded bytes when one closure pins a batch.

Measure generated tiny expanders, the bootstrap corpus and a macro-heavy ASDF library such as CL-PPCRE in fresh processes. Report compile and load separately, with and without a debugger. Count invocations, pages sealed, cache flushes, registration time, retained bytes, collections and total wall/CPU time. Compare batching against immediate per-function installation. Include forced one-form flushes, escaping MACROLET-created functions and errors midway through a batch. Emitter-only throughput cannot establish load parity.

See [saved images and tree shaking](extensions.md) for the separate reachability and restore protocol. A FASL load executes initialization actions. Image restore preserves their prior effects.

## Load latency contract

The [SBCL comparison](validation.md#fasl-load-through-first-use) is a release requirement. Optimize from file open to a correct first result. Precompute section lengths, relocations, package references, compact stack maps and contiguous per-module descriptors at COMPILE-FILE time. Store position-independent text on its own page-aligned range. Prefer directly mapped immutable RX text where supported, with mutable linkage slots and traced literals in separate data. If relocation requires editing code use private RW pages, apply sorted fixups in batches, seal RX and synchronize once per range. Avoid per-function protection changes and global stops.

Validate mandatory bytes and digests without expanding IR into compiler objects. Keep IR indexed and mapped for later optimization. Use one range index and eager unwind, GC and source metadata per module. With no debugger attached defer expensive conversion to debugger-specific symbol files until attach. When active register batches before executing. Bind imports through precomputed tables, preserving observable package and load order. Run every required load action. Never defer visible initialization or re-emit a supplied native body on first use. In a mixed file, charge any first compilation of a deferred body to the operation that forces it, including the initial load when applicable. Do not enqueue T2 merely because code was loaded.

Attribute elapsed time to open/map, verification, fixups and protection, literals, package resolution, registry, load actions and first call in separate diagnostic runs. Count page faults, bytes touched, allocated bytes, GC, locks, code-cache flushes and compiler work. Repeat under pressure with compiler workers active. Preserve standard semantics and validation even if costs miss the target.
