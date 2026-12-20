# Incrementing a checked index in T2

A successful vector or string access proves that the index is a nonnegative
integer smaller than the length. That leaves room to add one. Using this
fact saved **36 million instructions per Babel run** and **4.6 million per
[word filter](filter-words.lisp) run** on both cores. Babel elapsed time
barely changed. The word filter finished 2–6% sooner.

## Warmed measurements on Linux x86-64

Each row compares the [parent compiler](https://github.com/atgreen/evergreen/commit/1a6950d408dcf75ec802c99a82369cfe80542c98)
with the same compiler plus the index proof. The change column compares
median retired instructions. Times are separate medians on a shared host.

| Program | CPU | Parent M instr | New M instr | Change | Parent ms | New ms |
|---|---:|---:|---:|---:|---:|---:|
| Word filter | 2 | 347.3 | 342.6 | -1.34% | 27.45 | 25.87 |
| Word filter | 4 | 347.3 | 342.6 | -1.33% | 26.90 | 26.36 |
| UTF-8/16 | 2 | 2,191.2 | 2,155.0 | -1.65% | 160.51 | 159.36 |
| UTF-8/16 | 4 | 2,191.2 | 2,155.1 | -1.65% | 160.24 | 160.14 |
| CL-JSON | 2 | 21,268.6 | 20,772.6 | -2.33% | 2,466.01 | 2,499.10 |
| CL-JSON | 4 | 21,322.9 | 20,515.1 | -3.79% | 2,609.20 | 2,085.85 |
| CL-PPCRE | 2 | 6,481.8 | 6,405.3 | -1.18% | 711.52 | 681.77 |
| CL-PPCRE | 4 | 6,409.8 | 6,386.7 | -0.36% | 695.96 | 698.46 |

[All 256 observations](index-increments.csv) cover eight alternating pairs
for counters and eight for elapsed time per row. Each pair ran on one
pinned CPU with checked results. We required matching sets of T2 functions
and stable tiers through measurement. We discarded two Babel sessions with
different library promotions and one CL-PPCRE session with four extra T2
functions. All eight [Babel](workloads/babel/run.lisp) converters reached T2
in each accepted run.

CL-JSON took 1.34% longer on CPU 2 and 20% less time on CPU 4. Calls fell
from 264 to 256 million and from 266 to 250 million respectively. CL-PPCRE
also showed different call counts and opposite timing changes. Removing
a check on an already valid index does not explain those call differences.
Neither application establishes a speedup from this change.

## What changed in the generated code

EGCL’s `%WRITE-CHAR-TO` shrank from 832 to 685 bytes. Just after the
successful store, the parent at offset `+12c` tested the tag and checked
for overflow. The new body keeps only the tagged increment.

```text
Parent                 New
test dil, 1            add rdi, 2
jne  slow
add  rdi, 2
jo   slow
```

SBCL’s `CHARACTER-OUT` compares the cursor against the length at `+2c`
and forms the new cursor with LEA at `+31`. Six of the eight EGCL Babel
converters lost an overflow branch and a cold call. For example,
`*STRING-VECTOR-MAPPINGS*/LOCAL-54` shrank from 1,783 to 1,653 bytes.
At `+288`, `mov edx, 2`, `add rsi, rdx` and `jo` became `add rsi, 2`.

The proof follows copies of the same SSA value only on successful
continuations. An overwritten index, a path around the access, an
independent OSR entry or adding two still requires a check.
