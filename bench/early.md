# Early Linux x86-64 compiler experiment

See the [follow-up arithmetic investigation](arithmetic/README.md) for
the current four-copy loop and fresh declared measurements. The results
below document earlier compiler revisions.

The [shared source](kernels.lisp) is compiled without declarations. Each
kernel reads a mutable vector of 8,192 tagged elements repeatedly. The
input generator, seed and bounds are identical across implementations.
No timing includes a ratio or redefinition. Each process separately
checks the changed checksum with a ratio at index 777 and each named
case rebinds the callee to subtraction. A failed check aborts the run.
The native tests also force a miss after an allocating call during
which the collector relocates a live list. They verify one allocation.

## Protocol

Revision `62251a6`, Linux 7.3.4-200.fc44.x86_64, Intel Core Ultra 7 255H,
logical CPU 0 (sole sibling), performance governor. Rust 1.94.1 Cargo
release profile with debug information. SBCL 2.6.10-1.fc44 default
compiler policy. No background optimizing thread is running. Wall time
uses CLOCK_MONOTONIC with 1 ns reported resolution. CPU time uses the
process CPU clock. User-mode perf counters are enabled and disabled
around the timed sample via acknowledged control messages. They include
the synchronization edges. `NA` means unavailable.

Run from the repository root with a fresh output path.

```sh
python3 bench/pairs.py build/pairs.csv
python3 bench/report.py build/pairs.csv
python3 bench/test_report.py
```

The [runner](pairs.py) randomizes order with seed 771 within each of 21
blocks. Each sample runs in a fresh process. After one warmup invocation
it accumulates complete batches of 8,388,608 elements until at least
200 ms elapse. The [report](report.py) checks every checksum and sample
duration. It computes per-block ratios of wall time per element, then
reports the median and a paired percentile interval from 10,000 resamples
of blocks with replacement and seed 771.

The EGCL compiler runs inside an already loaded SBCL. Timing includes
target reading, core lowering, emission and verification/installation.
SBCL reads and evaluates the same definitions with its compiler loaded.
The first-batch measure adds a single 8,388,608-element invocation.
Process startup, compiler loading, file transport between EGCL processes,
and input construction are excluded. Estimated break-even divides the
positive incremental compile and install cost by the difference in
steady-state nanoseconds per element in each block. Nonpositive savings
count as infinite payback. This estimates compiler amortization, not
end-to-end application startup or automatic promotion latency.

BASE emits native templates. SSA without speculation uses canonical
homes and the same instruction templates. REG applies split allocation
and speculative arithmetic while keeping the named call. SPEC adds a
guarded inline for the observed addition body. The experiment supplies
that observation directly. There is no training or automatic tier
selection. EGCL checks tags, bounds, layout and overflow, but supports
a smaller numeric range and fewer conditions than SBCL. The vector
is pinned. Allocation counts cover Lisp heap bytes during the timed
kernel, using cursor differences in EGCL and GET-BYTES-CONSED in SBCL.
EGCL text and metadata sizes cover the selected body and its EGC1
envelope, excluding callees, retained baselines and page padding.

## Decision

**Advance the native compiler experiment.** Only SPEC determined this
decision. Its upper bounds were below 1.0 on these two restricted inputs.

**BASE and SBCL are not comparable as implementations of general Lisp.**
This EGCL revision reports numeric failure on fixnum overflow, uses a
pinned simple vector and lacks general array dispatch and full condition
handling. SBCL can promote to bignums and supports the general operations.
Keep BASE as the internal cost reference for promotion. Repeat the paired
comparison with overflow promotion, general arrays and matching error
semantics before drawing a template throughput conclusion. These same
limitations restrict the interpretation of every EGCL row.

The [189 raw rows](early-x64.csv) give these
medians. Ratios use paired observations, so they can differ from a ratio
of the two medians.

| Kernel | Engine | ns/element | Paired time / SBCL [95% interval] | Compile + install (µs) | Through first batch (ms) |
|---|---|---:|---:|---:|---:|
| Named | SBCL | 2.9792 | 1.0000 | 942.4 | 25.742 |
| Named | BASE | 2.1476 | Not comparable | 182.7 | 17.908 |
| Named | SSA | 2.1362 | 0.7160 [0.7145, 0.7312] | 221.2 | 17.934 |
| Named | REG | 1.8888 | 0.6358 [0.6315, 0.6403] | 259.7 | 15.960 |
| Named | SPEC | 1.0335 | 0.3475 [0.3447, 0.3509] | 252.3 | 8.866 |
| Arithmetic | SBCL | 2.5010 | 1.0000 | 1003.7 | 21.937 |
| Arithmetic | BASE | 1.4494 | Not comparable | 182.9 | 12.078 |
| Arithmetic | SSA | 1.4437 | 0.5774 [0.5710, 0.5788] | 218.3 | 12.252 |
| Arithmetic | SPEC | 0.9503 | 0.3791 [0.3778, 0.3817] | 251.3 | 8.230 |

SPEC pays back its additional compilation relative to BASE at an estimated
63,611 named or 132,041 arithmetic elements. Against SBCL the median model
has no additional upfront cost in this warm-compiler protocol. That says
nothing about launching an SBCL-hosted cross-compiler from scratch.

The [named REG control](named-reg.asm) retains the indirect call at 0x14f.
[Named SPEC](named-spec.asm) reads the current binding at 0x112, checks it
against a pinned callable at 0x119 and performs checked addition at 0x137.
A mismatch branches to 0x1c2, restores homes and jumps back into baseline.
Both SPEC bodies read the vector at 0x10a and jump to 0x94 on the backedge
(0x167 for named and 0x153 for [arithmetic](arithmetic-spec.asm)).
The SPEC/REG median paired ratio was 0.5479 [0.5413, 0.5503]. Median
instructions per named element fell from 84 to 52. This comparison isolates
the benefit of the guarded inline more closely than SPEC versus BASE.

These tests do not establish general performance parity. In particular,
the current subset lacks general numeric and condition handling, full
safepoint policy and automatic profiling. Repeat the comparison as those
features land and keep the typed, CLOS, closure, allocation and application
cohorts independent.

## Optimized SBCL controls

**SBCL wins both kernels with type declarations.** Increasing optimization
alone leaves EGCL ahead on the undeclared source. This separate experiment
keeps EGCL SPEC undeclared with the same supplied observations. It measures
the gap to tuned SBCL. An equal-declarations comparison requires further
EGCL compiler work.

Use the same host, versions, CPU, timing and resampling protocol as above.
The [231 samples](policies-x64.csv) come from 21 fresh randomized blocks.
Both SPEC loop disassemblies match the original experiment. Values are
median ns per element. Ratios are paired EGCL time divided by SBCL time
with 95% bootstrap intervals. EGCL took 1.0321 ns named and 0.9503 ns
arithmetic in this run.

| SBCL policy | Named | EGCL/SBCL | Arithmetic | EGCL/SBCL |
|---|---:|---:|---:|---:|
| Default, undeclared | 2.9931 | 0.344 [0.340, 0.349] | 2.5234 | 0.377 [0.374, 0.381] |
| Speed 3, undeclared | 2.9441 | 0.351 [0.348, 0.353] | 2.5185 | 0.378 [0.375, 0.382] |
| Speed 3, typed | 0.8621 | 1.198 [1.189, 1.212] | 0.2118 | 4.460 [4.412, 4.512] |
| Speed 3, typed, specialized array | 0.8576 | 1.214 [1.192, 1.224] | 0.2005 | 4.732 [4.709, 4.802] |
| Speed 3, typed, inline | 0.2128 | 4.820 [4.793, 4.906] | — | — |

All speed 3 runs set safety 1 and debug 0. The [typed source](typed.lisp)
bounds the loop count, declares the vector length, asserts fixnum elements
and accumulator, and declares the callee signature. TYPED and INLINE use
the ordinary simple vector. SPECIALIZED uses a fixnum array. The typed
controls mutate one element by 1 after timing because a ratio would break
their contract. TYPED and SPECIALIZED use NOTINLINE and verify redefinition.
INLINE opts into static inlining and skips that check. The undeclared cases
retain the original ratio and redefinition tests.

```sh
python3 bench/pairs.py --policies build/policies.csv
python3 bench/report.py --policies build/policies.csv
```

### Where the arithmetic time goes

The policy report also normalizes hardware counters per element. Compare
[EGCL SPEC](arithmetic-spec.asm) from 0x94 through 0x153 to SBCL's L0
through the branch back to L0.

```sh
sbcl --script bench/sbcl-pair.lisp ARITHMETIC TYPED DISASSEMBLE
sbcl --script bench/sbcl-pair.lisp NAMED TYPED DISASSEMBLE
```

| Arithmetic | Instructions | Branches | Cycles |
|---|---:|---:|---:|
| EGCL SPEC | 49 | 13 | 4.715 |
| SBCL SPEED | 71 | 20 | 12.054 |
| SBCL TYPED | 10 | 3 | 1.052 |
| SBCL SPECIALIZED | 8 | 2 | 1.001 |

Both ordinary-vector loops keep state in registers. Each averages fewer
than two branch misses per million elements. SBCL TYPED masks the index
with an immediate, loads the element, tests its fixnum tag, adds with
overflow detection, increments the counter and compares against the limit.
The length declaration and index mask establish the bounds.

EGCL's [emitter](../compiler/x64.lisp) checks each operation independently.
The counter passes a fixnum test at loop exit comparison, again for LOGAND
and again at increment. The masked result gets another tag check at AREF.
The vector tag, layout and length are checked on every read. Operations
copy through RAX and R11 and materialize constants in registers. The poll
also costs a comparison and branch. These counts describe aggregate work.
They do not isolate the cycle cost of each check.

The named result has the same underlying problem. Even with guarded
inlining, EGCL retires 52 instructions per element. Typed SBCL executes
31 including a real call and stack traffic, or 10 with explicit inlining.

### After guard elimination

The [new run](flow-x64.csv) repeats the policy experiment after adding
[flow facts](../compiler/facts.lisp), immediate arithmetic and direct
indexed loads. Same CPU, toolchain, policies, 21 blocks and seed. EGCL
still reads undeclared source. The earlier and later runs are independent.
Pairing applies only to the within-run ratios against SBCL.

| Kernel | Earlier ns | New ns | Instructions before → after | New SPEC / TYPED | New SPEC / SPEED |
|---|---:|---:|---:|---:|---:|
| [Named](flow-named.asm) | 1.0321 | 0.4578 | 52 → 19 | 0.533 [0.523, 0.536] | 0.156 [0.155, 0.158] |
| [Arithmetic](flow-arithmetic.asm) | 0.9503 | 0.3239 | 49 → 16 | 1.517 [1.510, 1.538] | 0.130 [0.128, 0.132] |

The named inline still tests the binding on each iteration. Static SBCL
INLINE takes 0.2165 ns, giving SPEC/INLINE 2.112 [2.077, 2.148]. The
arithmetic loop retains a poll, element tag check and accumulator overflow
guard. Both loops still verify mutation, ratio recovery and, for named
calls, redefinition. These timings exclude actual GC and dynamic training.

```sh
python3 bench/report.py --policies bench/flow-x64.csv
```

### Shared declarations

Both implementations now also read [one declared source](declared.lisp).
This uses ordinary simple vectors, a bounded integer loop count, fixnum
operands and accumulator, and THE on the loaded value. There is no global
FTYPE. SBCL3 runs at speed 3, safety 1, debug 0 with NOTINLINE on BENCH-INC.
EGCL uses the guarded observation from the earlier protocol. Each validates
a one-unit integer mutation and observes redefinition. STATIC requests SBCL
inlining and omits redefinition. This is a separate ceiling comparison.

| Kernel | EGCL ns | SBCL ns | Paired EGCL/SBCL time, 95% interval |
|---|---:|---:|---:|
| Redefinable named call | 0.4372 | 0.9266 | 0.471 [0.469, 0.476] |
| Arithmetic | 0.3200 | 0.2102 | 1.521 [1.517, 1.544] |
| Guarded named call vs STATIC | 0.4372 | 0.2084 | 2.102 [2.090, 2.109] |

The [105 samples](declared-x64.csv) use the same machine and 21-block
protocol. SBCL3 retires 36 instructions per named element in this version,
compared with 31 in the separate FTYPE control. EGCL retains 19 named and
16 arithmetic instructions per iteration, matching its undeclared loops.
These results measure small hot loops with supplied observations. They
exclude workload training, promotion and the cost of actual collection.

```sh
python3 bench/pairs.py --declared build/declared.csv
python3 bench/report.py --declared build/declared.csv
```
