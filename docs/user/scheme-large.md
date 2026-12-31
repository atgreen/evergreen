# Evergreen Scheme and R7RS-large

Evergreen uses the historical WG2 [Red Edition](https://github.com/johnwcowan/r7rs-work/blob/22828f043bd187c8deb809d86881e0e85dbf26e0/RedEdition.md)
and [Tangerine Edition](https://github.com/johnwcowan/r7rs-work/blob/22828f043bd187c8deb809d86881e0e85dbf26e0/TangerineEdition.md)
as fixed targets. The [current standardization process](https://r7rs.org/)
continues. The [portable library guide](https://docs.scheme.org/guide/r7rs-portable/)
maps these names to interfaces available in other implementations.

The name in each row follows `scheme` in an import. For example,
`(scheme list)` and `(srfi 1)` refer to the same bindings. Importing
both initializes the implementation once. Probe availability before
importing optional libraries with `(cond-expand ((library (scheme list))
'available) (else 'missing))`. For an installed extension, availability
also depends on the library search path.

## Red

Red also requires the small standard. The [independent suite](../../tests/languages/README.md#independent-r7rs-checks)
exercises each supported library below with upstream code. The list
implementation reuses original pairs in `delete-duplicates!`. A caller
that needs to preserve the input can use `delete-duplicates`.

| Library | SRFI | Evergreen evidence |
| --- | ---: | --- |
| list | 1 | Larceny 172/172 |
| box | 111 | Larceny 10/10 |
| vector | 133 | Larceny 103/103 |
| sort | 132 | Larceny 2,562/2,562 |
| set | 113 | Larceny 253/253, Chibi 255/255 |
| charset | 14 | Open |
| hash-table | 125 | Larceny 81/82, one disputed constructor mutability check |
| ilist | 116 | Open |
| rlist | 101 | Open |
| ideque | 134 | Open |
| text | 135 | Open |
| generator | 121 | Open, superseded by 158 |
| lseq | 127 | Open |
| stream | 41 | Open |
| list-queue | 117 | Open |
| ephemeron | 124 | Open |
| comparator | 128 | Larceny 158/158 |

## Tangerine

| Library | Interface | Evergreen evidence |
| --- | --- | --- |
| mapping, mapping hash | SRFI 146 | Open |
| regex | SRFI 115 | Open |
| generator | SRFI 158 | Open |
| division | SRFI 141 | Open |
| bitwise | SRFI 151 | Chibi 173/173, SRFI reference 246/246 |
| fixnum | SRFI 143 | Open |
| flonum | SRFI 144 | Open |
| bytevector | R6RS bytevectors | Open |
| vector with a type suffix | SRFI 160 | Open |
| show | SRFI 159 | Open |

SRFI 160 covers base, u8, s8, u16, s16, u32, s32, u64, s64, f32,
f64, c64 and c128. Tangerine also requires unbounded exact integers
and rationals, inexact reals and exact and inexact complex numbers.
Evergreen exercises these in `tests/languages/scheme-numbers.py` and
the two external suites. The full numeric audit remains open.

The string library choice was deferred. Track it separately from the
adopted text library. The newer SRFI 166 replaces the withdrawn SRFI
159, whose original interface remains the historical formatting target.
