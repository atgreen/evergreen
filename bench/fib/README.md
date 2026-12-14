# Recursive Fibonacci on Linux x86-64

Run `sh bench/fib/inspect.sh` from the root. Listings, traces and the
separate T1 profile go to `build/fib/`. Both compilers read the same
[source](fib.lisp). Only the argument has a fixnum declaration. SBCL
uses speed 3, safety 1 and debug 0. EGCL's front end reads TYPE here
and does not implement the same optimization policy controls.

All returned 6765 for FIB(20), with zero reported EGCL deoptimizations.
These are counts from tracing the successful paths in the disassembly.
Count CALL once and exclude the callee, including the comparison helper
in EGCL and GENERIC-+ in SBCL. Body size includes cold exits. Counts
do not predict elapsed time.

| Forced mode or compiler | Bytes | Base case instructions | Recursive case instructions |
|---|---:|---:|---:|
| EGCL T1 | 557 | 34 | 80 |
| EGCL --tier T2 | 503 | 38 | 68 |
| EGCL --tier allocated (assigned T2) | 538 | 37 | 70 |
| SBCL 2.6.10-1.fc44 | 135 | 8 | 30 |

SBCL's recursive CALL L0 enters at POP [RBP+8], then CMP RCX,4 and
JL. The tagged representation doubles integers. Only the initial
invocation goes through external argument checks. The recursive caller
sets up the next frame and saves two live values in separate slots.
The branch proves N >= 2, so both decrements fit. The sum still calls
GENERIC-+ because the recursive results have no declared result type.

EGCL's first indirect call computes (< n 2). In the T1 profile,
definition 1 has 21,891 entries and the same count at call site 3.
Sites 9 and 12 each run 10,945 times. Assigned T2 reserves 96 bytes,
initializes ten spare words, passes two arguments, calls through
linkage at +007f and tests the result against NIL at +009d. Even the
base case pays this cost. Both self calls enter through linkage again.
The sum stays inline on fixnums with tag and overflow recovery.

For recounting, include the instruction at each endpoint. Assigned T2
executes 0000–00a1 then either 00a7–00c0 or 00c1–00db, 0108–0150,
017d–01cc and 01fc–020a. The other T2 mode takes a detour through
017b–0182 between 00ac and 00c5 on the recursive path. Reinspect
branches when compiler changes shift offsets.
