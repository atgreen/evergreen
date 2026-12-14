# Native FASLs with mandatory core IR

COMPILE-FILE uses the same template emitter as live baseline compilation, including for ordered load thunks. LOAD installs ready-to-run native code. Each function also carries the versioned, macroexpanded core IR shared by the compilers. T2 can optimize or inline a loaded definition without source files, a reader, repeated expansion or replaying compile-time effects. IR is never interpreted.

Use one target per file. Header includes magic, format, ISA, OS ABI, feature mask, byte order, tag and calling versions, primitive and map versions, IR version, size and section directory. Require checked offsets, alignment, non-overlap and content digests. A function directory links definition ID to text, fixups, traceable literal graph, imports, source and lexical ranges, unwind and root maps, resume keys, profile-site schema and IR slice. IR preserves control and effect edges, declarations, value contexts, lexical IDs, capture layouts, constants by ID, source origins and loop identities. Bind code and IR to the same semantic digest. Serialize neither process addresses nor live profiling assumptions.

Validate directory, required sections, IR structure, resume references and versions before Lisp effects. Reject incompatible files with a diagnostic before executing any thunk. Do not silently reinterpret or rebuild. Keep validated IR bytes mapped and decode graphs on demand. Cache by definition revision. Retain backing storage across redefinition while referenced. Allocate roots, relocate writable text, synchronize caches, seal RX, register metadata and publish definitions in load action order. Intern symbols and establish packages at their proper execution phase. Thunks implement LOAD-TIME-VALUE and MAKE-LOAD-FORM sequencing. Report partial effects on failure and never replay them implicitly.

Test fresh processes at distinct bases with source unavailable, expansion counters and baseline emitter disabled for precompiled bodies. Require zero re-emission, correct symbol identity, GC, debugger lookup, redefinition and subsequent SSA, OSR and deoptimization from the stored IR. Corrupt each section and mismatch a valid IR with another body. Reject before effects. Record file sizes by section, validation time, mapped versus resident bytes and first-call latency.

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
contains the action kind and name plus one pool vector and Core
record per object. Imports name a function, a compiler service or a
previous local body. Native bytes contain relocation indices.
The last object implements the action. Package and package-selection
actions have no bodies.

### Linux x86-64 EGC1 records

The final four u32 fields of the 60-byte header are text size, flagged
fixup count, call count and state count. Bit 31 of the fixup count
selects compact records for the whole body. The remaining 31 bits
give the count. Sections follow in order as fixups, call words, states
and text. A fixup stores offset, kind and value. A state stores operation
ID, phase and PC. Each triple uses three u32 fields when the flag is
clear and a little-endian u16, u8, u16 without padding when set. Calls
remain u32 in both cases.

The resident FASL writer selects compact records only for text up to
65,535 bytes with representable IDs, kinds and targets. Wider bodies
use the original representation throughout. Both readers check the
exact aggregate length in 64-bit arithmetic before reading the first
record. Preflight checks ordering, return maps and resume points for
every object. The enclosing file still requires the exact build
fingerprint.

The Linux x86-64 helper arena can transfer verified metadata to the
installer once, in file order. Buffer up to 256 objects and 3 MiB of
serialized bytes per arena, plus their decoded metadata. Save a private
copy of each complete object. Never retain a borrowed slice, a movable
address or a resolved pool reference. The input offset only selects
the front candidate. Compare every byte, including header and text,
before taking metadata and borrowing text from the current vector.
Resolve pools and apply relocations at installation as usual.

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

Core schema 3 retains the nine fields of the saved compiler image in
order (arity, minimum, rest flag, home count, instructions, types,
NOTINLINE sites, trip tests and recovery data). Rebuild older files.
Each instruction starts with the count of following words, including
the site ID and opcode.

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
The slot holds no target symbol and expires with the file preflight
and load actions.
Independent operands are checked in place. The shared operand decoder
checks packet combinations and overlapping destinations in validation
mode. A temporary argument list grows to the largest arity in one
action. Its suffixes are reused.

After preflight the loader consumes each action's private node vector
as its object table. Integers are already final. Conses and general
vectors keep their indices until every object has a shell. Resolve
complex components before populating hash tables, then replace the
indices in each pair and general vector once, including cycles. Bit
and octet vectors hold data and never undergo index substitution.
Replacing a symbol entry leaves the shared description intact for
later actions. Non-consuming bootstrap callers get independent copies.

In the symbol pool, strings import the image's private condition stack
symbols and unbound marker. LOAD resolves these four names against the
executing image. An ordinary uninterned symbol keeps its own identity,
even if its printed name matches a stack variable.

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

EGF format 3 adds tag 19. Use it whenever both indices fit, including
in graphs with more than 65,536 nodes. Otherwise use tag 2 with two
u32 indices. Check the complete record against the section boundary
and both indices against the graph size before allocating the pair.
Forward references, cycles and shared tails use the same node numbers
in either encoding. Recompile older native files for format 3.

Each file starts with an empty symbol dictionary as in format 2. Append
each tag 1 or 17 record with a package in encounter order, starting at
index zero. Tag 18 must reference an existing entry and never adds one.
The writer keys entries by the exact package and symbol name pair.
Uninterned symbols stay local to their graph. Standalone structure
sections have no dictionary and reject tag 18. Each load action
resolves the spelling anew, even for a cached opcode.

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
helper or load action. Persistent indices, compound function names and
cross-build version checking remain part of the file format work.

Provide a separate export index keyed by target package and exact symbol, including SETF names, lexical origin, semantic revision, declarations, dependency versions, core offset and digest. A producer DECLAIM INLINE retains an inlineable core body. When the build manifest makes that interface available, import it into the consumer compilation environment without executing unrelated runtime load thunks. Distinguish importing IR from making helpers callable. Compile-time helpers and expanders require explicit phase dependencies per [bootstrap](bootstrap.md). Normal LOAD still performs its ordered actions.

Honor local NOTINLINE. Without a compatible body compile a normal call. Record every inlined dependency in the consumer, check on installation and choose guarded dispatch for replaceable definitions. Reject stale unguarded dependencies and request recompilation. Test two files in a clean process with producer source hidden, inline enabled and disabled, a changed provider and no duplicated macro or load effects.

### Structure interfaces

The [bootstrap metadata codec](../compiler/bootstrap/metadata.lisp) writes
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

Validate mandatory bytes and digests without expanding IR into compiler objects. Keep IR indexed and mapped for later optimization. Use one range index and eager unwind, GC and source metadata per module. With no debugger attached defer expensive conversion to debugger-specific symbol files until attach. When active register batches before executing. Bind imports through precomputed tables, preserving observable package and load order. Run every required load action. No background deferral of visible initialization and no baseline re-emission on first use. Do not enqueue T2 merely because code was loaded.

Attribute elapsed time to open/map, verification, fixups and protection, literals, package resolution, registry, load actions and first call in separate diagnostic runs. Count page faults, bytes touched, allocated bytes, GC, locks, code-cache flushes and compiler work. Repeat under pressure with compiler workers active. Preserve standard semantics and validation even if costs miss the target.
