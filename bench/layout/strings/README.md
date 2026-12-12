# String storage on Linux x86-64

Run `bench/layout/strings/run.sh` with Unicode SBCL and a HotSpot JDK on
PATH, then `cargo test --offline unicode_string_layout` for EGCL.
The probe uses SBCL's primitive object size and Java instrumentation's
size estimates for one String and its private backing array. EGCL checks
the actual aligned storage in the runtime. These are object sizes in bytes,
excluding allocator metadata, GC tables, roots and sharing.

Measurements with SBCL 2.6.10 and OpenJDK 27.0.1.1, default compact
strings, compact object headers, compressed references and 8-byte Java
object alignment. Each row repeats a single Unicode scalar.

| Text | EGCL literal | EGCL generated | SBCL CHARACTER | SBCL BASE-CHAR | HotSpot |
|---|---:|---:|---:|---:|---:|
| 5 × a | 32 | 48 | 48 | 32 | 48 |
| 5 × é | 32 | 48 | 48 | — | 48 |
| 5 × λ | 32 | 48 | 48 | — | 48 |
| 5 × 😀 | 48 | 48 | 48 | — | 56 |
| 64 × a | 80 | 272 | 272 | 96 | 104 |
| 64 × é | 80 | 272 | 272 | — | 104 |
| 64 × λ | 144 | 272 | 272 | — | 168 |
| 64 × 😀 | 272 | 272 | 272 | — | 296 |

EGCL uses 16 header and length bytes, plus one, two or four bytes per character,
rounded up to 16 bytes. Unicode [SBCL](https://sbcl.org/sbcl-internals/Character-and-String-Types.html)
has a distinct ASCII base string type. The probe explicitly requests it.
HotSpot chooses one byte per Latin-1 character or two bytes per UTF-16
code unit for the whole string. [Java String](https://docs.oracle.com/en/java/javase/25/docs/api/java.base/java/lang/String.html)
is immutable. Its length and indexes count UTF-16 units, so the final
row has length 128 in Java and 64 in the Lisp implementations.

EGCL chooses the narrowest fixed width for each immutable literal. The
whole literal widens if one character requires it. Generated CHARACTER
strings keep four bytes per character so future destructive writes can
store any scalar without changing aliases or the logical element type.
The sizes exclude the private compiler transport and GC bookkeeping.
