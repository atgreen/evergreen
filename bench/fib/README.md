# Recursive Fibonacci on Linux x86-64

Run `sh bench/fib/inspect.sh` from the root. Listings, traces and the
separate T1 profile go to `build/fib/`. Both compilers read the same
[source](fib.lisp). Only the argument has a fixnum declaration. SBCL
uses speed 3, safety 1 and debug 0. EGCL's front end reads TYPE here
and does not implement the same optimization policy controls.

## Direct comparison and early return

After building the release binary, run `python3 bench/fib/time.py 6`
on a Linux x86-64 machine with CPU 6 available. The script pins both
processes to that CPU, alternates order and checks FIB(37) = 24157817.
EGCL times the invocation in the CLI, SBCL brackets the call with
GET-INTERNAL-REAL-TIME and GET-INTERNAL-RUN-TIME. Both exclude startup
and compilation. The CLI forces assigned T2. No automatic promotion,
inline declarations, changed recurrence or cached results are involved.

[Ten pairs](x64.csv) with SBCL 2.6.10-1.fc44, measured before merging
library-coverage, gave these medians in milliseconds.

| Clock | Assigned T2 | SBCL | Median paired EGCL/SBCL | EGCL wins |
|---|---:|---:|---:|---:|
| Process CPU | 297.1 | 353.8 | 0.841 | 10/10 |
| Elapsed | 330.1 | 385.5 | 0.852 | 8/10 |

Wall times show substantial scheduling noise. Both compilers use
their ordinary function calling conventions. SBCL still calls GENERIC-+
on the sum while EGCL speculates on fixnum results and retains deopt.
No deoptimizations occurred. These results apply to this argument
declaration and compiler version.

### Bounded input and result

Run `python3 bench/fib/time.py 6 bench/fib/bounded.lisp` to compare
the same recurrence under a stronger contract. The argument is in
0..37 and its single result in 0..24157817. Use only valid inputs,
since SBCL can trust these promises at safety 0. SBCL replaced
GENERIC-+ with ADD RDI,RBX and emitted 107 bytes. EGCL's assigned
body was unchanged after normalizing addresses. In [ten more pairs](bounded-x64.csv)
at f96a8e6, median CPU time was 294.4 vs 342.8 ms (10/10) and elapsed
301.3 vs 351.0 ms (9/10). The paired median CPU ratio was 0.859.
This tests a forced fixnum speculation on the sum with an available
T1 exit. No OSR, automatic promotion or actual deoptimization occurred.

The front end now lowers a two-operand fixnum comparison in IF directly
to EXIT-GE. Assigned x86-64 T2 can return a register argument before
initializing local slots when the first comparison takes that path.
The new 401-byte body takes 14 instructions for the base case,
including the frame prefix, arity and tag checks. The recursive path
still goes through ordinary named calls and repeats the comparison.

## Original assembly at 2ed616a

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
