# Guarded inlining versus typed SBCL

How much does EGCL pay to keep a function redefinable? The NAMED loop
adds a different vector element each time through a call to `bench-inc`.
EGCL starts with [ordinary Lisp](../kernels.lisp), collects observations
in T1 and promotes the caller to T2. The two SBCL controls compile the
same [typed source](../typed.lisp) with speed 3, safety 1 and debug 0.
Both use a mutable simple vector of 8,192 elements and fixnum declarations.
Only the inlining proclamation changes between the SBCL runs.

| CSV label | What happens at the call |
|---|---|
| TYPED | SBCL honors `NOTINLINE` and calls through the linkage table. |
| INLINE | SBCL honors `INLINE` and emits the addition in the loop. |
| AUTO | EGCL has no inlining declaration. T2 checks the binding before using the inlined addition. |

For example, SBCL 2.6.10 on Linux x86-64 emitted these instructions
at the call site in separate disassembly runs.

```asm
; NOTINLINE
MOV RAX, [R12+41]        ; Lisp linkage table
CALL [RAX+2128]          ; BENCH-INC

; INLINE
TEST AL, 1               ; vector element must be a fixnum
JNE L2
ADD RDX, RAX
JO L3
```

The static inline version does not promise to follow a later replacement
of `bench-inc`. The harness checks redefinition for the dynamic versions
and checks vector mutation for all three. Timing excludes these probes.
The comparison measures steady execution after promotion. It does not
isolate the cost of one guard from differences in loop layout and typing.

## Core Ultra 7 255H results

On CPU 3 with EGCL compiler sources from `5a3229bc6` and SBCL 2.6.10,
EGCL took **36–41% longer than explicitly inlined SBCL** and about
35–36% as long as SBCL with `NOTINLINE`. The [126 samples](inline-255h.csv)
include 84 successful promotions, 3,668 timed T2 invocations with zero
exits, and 252 exits in separate recovery probes.

Each cell shows the median paired wall time ratio and its 95% bootstrap
interval. A ratio above one means EGCL took longer.

| EGCL entry offset | AUTO / SBCL INLINE | AUTO / SBCL NOTINLINE |
|---:|---:|---:|
| 0  | 1.383 [1.373, 1.394] | 0.351 [0.350, 0.359] |
| 16 | 1.411 [1.404, 1.433] | 0.359 [0.341, 0.366] |
| 32 | 1.359 [1.353, 1.388] | 0.351 [0.346, 0.352] |
| 48 | 1.383 [1.369, 1.400] | 0.351 [0.326, 0.355] |

SBCL retired 10 instructions per element with `INLINE` and 31 with
`NOTINLINE`. EGCL retired 13. The [installed code](inline-255h.txt)
shows a load, comparison and conditional branch for each binding check,
even though T2 processes four elements per loop.

Replay with `python3 bench/parity.py bench/arithmetic/inline-255h.csv --inline-study`.

## Sharing binding checks

With the x86-64 change at `977b10f2e` (#1068), three cloned iterations
share one binding check. The scalar entry retains its own. The
[installed code](shared-255h.txt) still tests each addition. In a
[second 21-block run](shared-255h.csv) on CPU 3, AUTO retired 11.5
instructions per element at every offset, down from 13. Both SBCL
counts stayed the same. There were 4,689 timed T2 calls without exits
and 252 recovery exits outside timing.

| EGCL entry offset | AUTO / SBCL INLINE wall time, median and 95% interval |
|---:|---:|
| 0  | 1.089 [1.082, 1.097] |
| 16 | 1.122 [1.107, 1.141] |
| 32 | 1.088 [1.080, 1.117] |
| 48 | 1.090 [1.068, 1.098] |

The gap to SBCL INLINE was 9–12% in this run. Compare ratios within
each run. The two EGCL revisions ran separately on a shared host, so
the change in ratios is not a paired estimate of compiler speedup.
Replay with `python3 bench/parity.py bench/arithmetic/shared-255h.csv --inline-study`.

## Reproduction

Run from the repository root with Linux perf access. Choose an available
CPU and a fresh output name. Each block randomizes four EGCL entry
placements and the two SBCL controls. Each pair shares a block.

```sh
mkdir -p build
sbcl --script bench/sbcl-pair.lisp NAMED TYPED DISASSEMBLE
sbcl --script bench/sbcl-pair.lisp NAMED INLINE DISASSEMBLE
python3 bench/adaptive.py build/inline.csv --cpu 3 --inline-study
python3 bench/parity.py build/inline.csv --inline-study --archive build/inline.txt
```

The analyzer requires at least 21 complete blocks, an inlining decision
for every AUTO sample, actual T2 entries and successful recovery checks.
The optional archive verifies the installed machine code, loop addresses
and observed profiles. This comparison is separate from the preview
retirement test, which also requires SPEC and ARITHMETIC.
