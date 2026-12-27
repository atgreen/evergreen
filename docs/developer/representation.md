# Representation decisions for the first schema

## Evergreen and SBCL evidence

Inspected sibling evergreen at c0926876a9811675b1a02722547c18692b59b303. The actual allocator matters here.

* crates/egcl-rt/src/value.rs uses three low bits. In order 0 through 7 they identify signed 61-bit fixnum, cons, heap object, character, immediate binary32, symbol table index, function and special. NIL is 7 and T is 15. Opaque registry handles use disjoint special payload bits. A dedicated function tag works even with only three bits because Evergreen spends just one tag on fixnums.
* crates/egcl-rt/src/gc.rs (OBJECT_ALIGNMENT, object_footprint, write_object_header) rounds allocations to 16 bytes. crates/egcl-compiler/src/t2/inline_alloc.rs adds 8 before tagging the cons body. That path consumes 32 bytes for two words of payload. The body's 8-byte alignment and the allocation's 16-byte alignment are distinct. The nominal hash field currently stores exact body size.
* crates/egcl-stdlib/src/hashtable.rs near hash_for_test tracks movable address-dependent keys and rebuilds buckets lazily on a movement epoch change. This works but can charge the next reader for an entire table. crates/egcl-compiler/src/t2/emit.rs, emit_list_guard, tests NIL separately and deopts for a fixnum CDR because an interpreter closure can look like a cons. eg2 closures always have callable identity.
* [SBCL 2.6.10 disassembly](../../bench/layout/sbcl.txt) shows one load for declared LIST CAR, a register tag test for checked CAR, a NIL comparison for ENDP and a function tag check before an indirect tail jump. An instance tag alone cannot prove a specific structure type.

### Low tags and widetags

Evergreen uses *low tag* for the three bits of an EgclVal and *widetag*
for an eight-bit heap discriminator. These fields live in different
words. EGCL uses the [schema](../../abi/schema.sexp) low tags and a
32-bit layout ID for headered objects. Neither implementation needs
a header lookup to recognize a fixnum.

| Test or field | Evergreen c0926876 | EGCL |
|---|---|---|
| Fixnum | Low three bits zero, signed 61-bit payload | Low bit zero, signed 63-bit payload |
| Cons | Low tag 1, interpreter closures can share the representation | List tag 1, exclude NIL for CONSP |
| Callable | Tag 6 on function pointers | Tag 3 on callable objects |
| Ordinary symbol | Tag 5 on a symbol table index | Heap tag 7 with layout 2 |
| NIL and T | Immediate words 7 and 15 | NIL is list-tagged, T uses symbol layout |
| Character | Code shifted by three, tag 3 | Scalar shifted by four, tag 9 |
| Immediate binary32 | Upper 32 bits, tag 4 | Upper 32 bits, tag 11 |
| Other heap object | Tag 2, type ID at header bits 63–56 | Tag 7, layout at header bits 31–0 |
| Instance | Heap type ID for structure or standard object | Tag 5 for instances with layout IDs |

See Evergreen's crates/egcl-rt/src/object.rs and the INTEGER test in
crates/egcl-compiler/src/t2/emit.rs. Only after checking the heap tag
does that test compare the high header byte with BIGNUM. The EGCL
preview has no bignums yet. Its [string access](../../compiler/template.lisp)
checks the heap tag and **all 32 layout bits** before reading length.
Comparing one byte would mistake layout 261 for layout 5. The wider ID
fits the same eight-byte header because the other half stores the
logical size and GC metadata lives elsewhere.

A physical layout guard can decline an unfamiliar representation.
A Lisp predicate must account for every representation of its type.
Evergreen's emitter distinguishes simple string guards from STRINGP
because a displaced string can have a complex array header. EGCL's
native STRINGP and SIMPLE-STRING-P currently recognize the same three
simple layouts. They have distinct core operands so STRINGP can include
displaced and adjustable strings when those representations arrive.
LISTP tests just the low tag. CONSP excludes NIL, ATOM inverts CONSP,
and SYMBOLP accepts NIL before testing the heap tag and symbol layout.
A class test must consult ancestry or a valid guarded dependency.

## Chosen low tags

Use 64-bit words and 16-byte allocation starts. Even words are signed 63-bit fixnums shifted left one. Odd low nibbles are 1 list, 3 callable, 5 ordinary instance, 7 other heap object, 9 character code shifted left four, B immediate single float with raw IEEE bits in the upper 32 and zeros in bits 4–31, D internal markers, F reserved. Doubles are boxed in generic contexts. The GC follows only tags 1, 3, 5 and 7. Tags encode neither code tier nor current generation. Serialize this as a new format, incompatible with Evergreen.

Use dedicated cons spans with object-start and allocation metadata outside the payload. Cons stride is 16 bytes. NIL is an immortal, unique list-tagged address with two read-only NIL words. Its symbol metadata lives in a distinguished immortal record reached through the NIL case of symbol operations. No second Lisp identity exists. CONSP excludes NIL, SYMBOLP includes NIL, RPLACA and RPLACD reject it before writing, ENDP signals on nonlists. T is an ordinary immortal symbol. Forwarding, age and marking use side metadata, including for conses.

[Candidate assembly](../../bench/layout/candidates.S) uses RDI for input and RSI for NIL. Measured x86-64 function sizes in bytes include RET or tail jump and the slow-path trap placeholder. The old layout uses one representative callable kind. The exact-layout slot probe misses to generic subtype handling. Run `python3 bench/layout/check.py` on x86-64 Linux and regenerate the SBCL comparison with `sbcl --noinform --script bench/layout/sbcl.lisp`.

| Operation | Old 8-byte candidate | New 16-byte candidate | Consequence |
|---|---:|---:|---|
| CAR of LIST | 13 | 5 | MOV from input−1, no NIL branch |
| Checked CAR | 21 | 13 | LEA, TEST, JNE then same load |
| Checked ENDP | 22 | 15 | Validate list, compare NIL for boolean |
| FUNCALL fast tail | 22 | 16 | Remove kind load, preserve symbol fallback |
| Exact structure slot | 20 | 19 | Compare full layout ID, retain slow edge |

These are executable instruction and size comparisons, not measured speedups. Four-bit tags keep one-bit fixnum checks, the function tag and immediate floats at the cost of up to eight additional padding bytes per odd-word headered allocation. Measure allocation histograms, list traversal, dynamic calls and slot access on real generated code before declaring the ABI stable.

## Headers, layout lifetime and identity hashes

Each non-cons heap object starts with a 64-bit header. Low 32 bits are the layout ID, high 32 the total logical word count including header, rounded up only when calculating the allocation stride. Reject arithmetic overflow before allocation. The immutable layout descriptor owns kind, representation flags, fixed tagged fields, tail scanning rules, class identity and version. Object-specific mutable flags belong to explicit payload fields or side metadata. Callables retain their entry at byte 8. Keep logical byte lengths for packed tails in the payload.

The Linux x86-64 preview pins literal strings in the code window's
literal pool. The header is followed by a tagged character count, then
a pointer-free payload. The loader selects the narrowest fixed width
that covers every Unicode scalar in a literal. Layout 6 stores Latin-1
bytes, layout 7 stores 16-bit BMP scalars and layout 5 stores 32-bit
scalars. No layout uses surrogate pairs. The first character occupies
the least significant bits of the first payload word. Round the logical
size up to words and the allocation stride up to 16 bytes. Empty strings
occupy two words. Internal EGC1 relocation 9 loads the corresponding root
from the RW table after the symbol roots. The literal pool lives as long
as the code window. For strings, bit 31 of the size field marks a
read-only pool literal. The low 31 bits count logical words, including
the header and length. The loader rebuilds this flag when it packs the
pool. Ordinary packed literals have element type CHARACTER at every
physical width. Their copies can hold any Unicode character.

Writable strings in the moving heap have the flag clear. CHARACTER and
EXTENDED-CHAR requests use layout 5. BASE-CHAR and STANDARD-CHAR
requests use layout 6 with one byte per character. The latter report
BASE-CHAR as their element type and reject character codes above 255.
Copying, growing or displacing a string preserves its element type.

The standard readtable defaults to `:symbols`. With this setting or
`nil`, string literals have element type CHARACTER. Set
`(egcl-ext:readtable-base-char-preference *readtable*)` to `:strings`
or `:both` to read Latin-1 literals as SIMPLE-BASE-STRING. A wider
character keeps the whole string Unicode. COPY-READTABLE preserves
this preference. COMPILE-FILE preserves the literal's element type
even when LOAD runs under a different readtable. Symbol names use
BASE-CHAR when they fit in Latin-1, regardless of this preference.

See [measured sizes](../../bench/layout/strings/README.md) for SBCL
and HotSpot comparisons.

Reserve layout zero. A sparse two-level directory resolves IDs. Retire a layout only after a full collection and code grace period prove no object, active frame, cached plan, code dependency or pending job retains it. Pair external references with a generation to prevent reuse races. Signal controlled exhaustion rather than wrap. Images serialize layout definitions and relocations, including embedded guards. Test more than 65,536 simultaneously live layouts plus repeated class changes while old instances remain live.

Managed simple vectors have heap tag 7, layout 3 and a tagged length
in the second word. All elements are tagged and traced, starting two
words from the base. The collector skips the length and any alignment
padding. An old vector's elements 61 and 62 occupy different 512-byte
cards. The private packed argument buffer remains separately owned by
the calling convention.

Packed bit vectors use heap tag 7 and layout 12. A tagged bit count
follows the header. Bit I occupies bit (I mod 64) of payload word
floor(I/64), least significant bit first. Allocation clears padding.
The collector moves the whole leaf without tracing payload words.
Adjustable bit vectors use the same traced wrapper as other vectors.

Packed octet vectors use heap tag 7 and layout 8. The second word holds
the tagged byte count. Payload bytes follow contiguously. The header
counts whole words including the two-word prefix and the last partial
payload word. Allocation rounds up to 16 bytes. The collector copies
the entire allocation as a leaf and transfers identity hashes. Layout
9 uses instance tag 5 and three traced slots in order. They hold a simple
backing vector, the tagged fill pointer or NIL, and the adjustability flag.
Only the private vector library constructs these descriptors. All general
element slots up to capacity are traced, including those past the fill
pointer. VECTOR-POP and shrinking the fill pointer leave references in
place because AREF can still observe them. Packed bytes remain untraced. Growth
publishes a new backing through the descriptor's slot barrier. AREF
stores into general vectors mark the backing object's card, including
when a descriptor and its backing belong to different generations.

The bootstrap heap accepts ordinary instance layout IDs from 13 through
#xffffffff. Each heap records the logical width on first allocation and
rejects conflicting widths for its lifetime. The low 32 bits of the header
hold the ID. The high 32 count the header and tagged slots in words,
excluding trailing alignment padding. The collector skips the header and
padding even for a zero-slot object. Lisp owns the meaning of the slots
and the subtype relation. Unboxed fields and layout recycling require
additional metadata.

The [single-mutator collector](../../runtime/src/heap.rs) currently uses
one address-keyed hash map for conses, managed strings, simple vectors and instances. It moves
assigned entries on evacuation and drops dead entries before reuse.
The nursery survivor boundary encodes age for conses. Cons forwarding
and major marks use temporary side arrays. Headered objects use their
[evacuated source block](concurrency.md#native-collector-checkpoint)
for forwarding. A 16-byte cons stride therefore
measures payload density only. Measure total space including metadata
and spare semispace when comparing collectors.

[SBCL](https://github.com/sbcl/sbcl/blob/master/src/runtime/gc-common.c)
can mark a table for rehash when an address-sensitive key moves.
[HotSpot](https://github.com/openjdk/jdk/blob/master/src/hotspot/share/oops/markWord.hpp)
reserves 31 hash bits and four age bits in a 64-bit mark word.
EGCL pays side lookup and evacuation costs to keep conses headerless
and avoid invalidating EQ buckets on movement. Compare first lookup
after GC, steady lookup, collection time and resident bytes across
sparse and dense sets of hashed objects before claiming a win.

Choose lazy, stable 32-bit identity hashes in sparse per-span side tables indexed by object start, including conses. Zero means unassigned. On first use keep the object rooted through any allocation, recompute its current location, then install a nonzero mixed counter value by CAS. Racing callers use the winner. Hash collisions always compare actual keys. GC transfers assigned entries with forwarding before publishing the destination, drops dead entries and clears recycled offsets. Side metadata never retains a key. Only hashed spans need storage.

EQ uses identity for heap keys. EQL uses equality-compatible numeric and character hashes, including separately allocated equal numbers, and identity elsewhere. Internal table placement is distinct from the CL SXHASH contract and compiler reproducibility. Preserve assigned hashes in saved worlds, rebuild process-dependent buckets on restore and never embed runtime hashes in FASLs. Stress concurrent first use, forced copying, promotion, cons mutation, weak tables, equal bignums and address reuse. No ordinary minor collection may require a whole identity table rehash.

For a fixnum, mix its tagged unsigned 64-bit word with the first two
xor-shift and multiply rounds of SplitMix64. Take the high 32 bits of
the second product, add one and tag the result. This keeps zero out of
the helper result and folds high bits into small power-of-two tables.
The x86-64 emitter and runtime use the same algorithm. Other keys keep
the existing helper path. This changes internal bucket placement.
Saved heaps check the executable fingerprint before admitting existing
buckets. FASL table literals reconstruct entries from keys and values.

## Derived pointers

ABI map version 1 prohibits live managed interior pointers across polls, calls, OSR, exits, suspension and deoptimization. Represent array and string cursors as a tagged owner plus checked scalar byte offset. Keep both as SSA recovery uses. Split live ranges and recompute the address after relocation. A displaced array requires the underlying storage owner. Recheck layout, bounds and storage generation after mutations. Ban disguising interior pointers as integers. Tag raw temporaries with provenance and reject a managed-derived live range at map lowering and verifier tests. A future derived-root encoding requires an ABI version change. Stable foreign memory has its own lifetime protocol. Force nursery moves at every backedge, poison old pages and compare resumed scans against baseline.

## Floating-point contract

Both tiers use binary32 or binary64 at the declared operation width, round-to-nearest ties-to-even by default, gradual underflow and matching exception masks. Set and restore controls at foreign boundaries and fiber switches. Preserve signed zero and stored NaN payloads through moves, boxing, image I/O and reconstruction. Canonicalize newly computed quiet NaNs identically for the same primitive when invalid is masked. Use the same condition path when traps are enabled. No implicit FMA, reassociation, reciprocal approximations or extra precision. In particular emit separate FMUL and FADD on Arm. Treat a change of floating environment as an effect.

The Linux managed entry saves MXCSR on x86-64 and FPCR and FPSR on
AArch64. It sets the default environment and restores the host state on
both normal return and transfer. The checked binary32 Core templates
validate the full low word before extracting the upper payload. ADD and
MUL produce 0x7fc00000 for a computed NaN. General T2 can forward the
raw result to another single ADD or MUL. Every tagged result, including
the copy used for recovery, still has a canonical computed NaN.
The shared
[native test](../../tests/targets/single.rs) compares the product, sum and
original argument bit for bit, including a T2 guard miss between the
two operations.

The binary64 implementation currently supports storage, type checks
and exact bit conversion. A box moves as a leaf even when its payload
looks like a pointer. EQL compares the bits of two boxes and EQL tables
hash those same bits. Positive and negative zero remain distinct.
The conversions perform no floating-point arithmetic, so even signaling
NaN payloads survive a round trip. Binary64 arithmetic remains ahead.

The native COMPLEX constructor collapses a rational pair with zero
imaginary part to the real part. Otherwise the pair holds two rationals
or two floats of a common precision. Conversion from the bootstrap
rational range uses integer division with one ties-to-even rounding.
Matching precision preserves all stored bits. EQL compares the two
components by value and hashes use the same parts after relocation.
This covers construction and decomposition. Complex arithmetic and
reader syntax are separate.

For bootstrap, fold only through target-defined correctly rounded software operations with identical exception behavior. If no such implementation exists, leave the operation for runtime. Never call host libm to fold transcendental functions. Both tiers call the same target math routine. Encode bits directly, including signed zero. Run `sbcl --script tests/float.lisp` as a reference, then compare raw bits and conditions across both native tiers and forced transitions between multiply and add. Include subnormals, infinities, NaNs, conversions and changed rounding modes. Inspect instructions to reject accidental contraction.

### Native card scanning

The x86-64 barrier marks one byte per physical 1 KiB region. A 1 MiB
table covers 1 GiB before wrapping. Independently allocated objects
and private image mappings can share a byte. The table never identifies
a unique owner.

Promotion and image restore index the old vector and instance slots
by physical card. Group the masked card numbers into 1 MiB ranges.
Each populated range has 1,024 list heads and one vector of 12-byte
entries. A head or link of zero ends a list. Other links are one-based
positions in the same vector. The entries hold the old owner ordinal,
the link and the span of 512-byte logical cards relative to that owner.
A physical card can touch up to three logical cards. Two low bits encode
the span length minus one. The remaining bits hold the first logical card
number. Ordinals or links exceeding 32 bits use a full-width spill list.

A logical card straddling a physical boundary appears in both lists.
Young owners need no index because evacuation traces every live young
object. These ranges organize metadata only. They do not partition
object storage or establish the lifetime required for a concurrent reader.

A major sweep compacts the descriptor array and rebuilds both address
and card indexes before resolving pending marks. The backing buffers
stay at their original addresses. At a minor
collection, clear the physical marks and merge all matching logical
cards with those from Rust stores and surviving edges. Sort by owner
position and logical card for locality. Deduplicate
before scanning so forwarding never processes a slot twice. The ordinary
layout bounds exclude headers, alignment padding and raw fields. Retain
cards that still point into the new nursery. Extra aliases increase work
but cannot hide a reference. Neither marks nor addresses are serialized.
