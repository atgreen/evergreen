# Recursive Fibonacci on Linux x86-64

## Script invocation cost after deferring package indexes

The matched batches below predate the package change. Profiling a tiny
call found roughly a microsecond preparing the runtime and hundreds of
microseconds inside Lisp. Each --next creates a new package registry.
The package library now defers building symbol indexes until first use.
The generated FIB body and the condition wrapper are unchanged.

Reproduce on an available CPU with each release binary. Check 31 pairs
of 1 and 196418 followed by 8.0 and 987, with 12 exits on the float
and zero on the following integer. Take the median invoke-cpu-ns for
each input separately after the initial FIB(20).

```bash
args=()
for ((i=0; i<31; i++)); do args+=(--next 1 --next 27); done
taskset -c 6 target/release/egcl --tier auto --trace --entry fib \
  --script tests/preview/real-fib.lisp 20 "${args[@]}" --next 6.0 --next 16
```

| Process in run order | FIB(1) ns | FIB(27) ns |
| --- | ---: | ---: |
| e65cea0 | 1034514 | 1540049 |
| Deferred | 25459 | 767125 |
| Deferred | 24699 | 769083 |
| e65cea0 | 1029603 | 1550760 |

These are single script invocations in a warm process. A program that
immediately queries every symbol table will still pay to populate them.

## Matched batches supersede earlier cross-system timings

Earlier automatic comparisons charged EGCL for a full script invocation
per FIB(27) and SBCL for one Lisp loop over 64 calls divided by 64.
Use the same [batch loop](batch.lisp) on both systems for throughput.
The difference between one and 64 calls includes all fixed work inside
the invocation timer. It doesn't isolate any particular runtime routine.

| Implementation | Calls per sample | Median CPU ms per FIB(27) |
| --- | ---: | ---: |
| EGCL auto, register result | 1 | 1.7988 |
| EGCL auto, register result | 64 | 0.8047 |
| EGCL auto, stack result | 64 | 0.8079 |
| SBCL 2.6.10, same undeclared source | 64 | 1.6381 |
| SBCL, fixnum input | 64 | 1.1904 |
| SBCL, bounded input and result | 64 | 1.1591 |

All SBCL runs use speed 3, debug 0 and safety 1 except the bounded
control, which trusts the ftype at safety 0. EGCL receives no declarations.
These are warm execution times. The opt-in auto script driver still uses
an SBCL-hosted compiler. Startup, training, compilation and publication are
outside the measured interval. This experiment exercises speculation and
deoptimization on a recursive kernel. It gives no OSR or REPL performance
result.

```sh
python3 bench/fib/interleave.py 6 > build/within.csv
python3 bench/fib/interleave.py 6 --identical > build/identical.csv
python3 bench/fib/interleave_summary.py build/within.csv build/identical.csv
```

Use an available CPU. Raw [experiment](interleave-x64.csv) and
[control](identical-x64.csv) times are totals in ns. Each of eight EGCL
processes trains once on FIB(20). EGCL_T2_PAIR selects A (configured)
or B (defaults) for each --next. The first hot definition supplies one
profile for both compilations. Both bodies use the same offset within
their pages. Reverse installation order on the second visit to each
offset. Warm each body and alternate ABBA or BAAB within each batch
size. Check sums, machine code, root maps, twelve deoptimizations per
float invocation and subsequent integer recovery. SBCL controls run in
separate processes with their order reversed on alternate rounds.

Take eight samples per mode and batch size per process, then the median
of the eight process medians. For ratios, divide within each round first.
Resampling the four offset pairs together with their reverse visits gives
a descriptive central 95% range. Register/stack CPU time for 64 calls
was 0.983 [0.865, 1.001]. Identical default bodies gave 1.003
[1.001, 1.003]. Four clusters cannot resolve tiny effects reliably.
Keep the outliers and avoid claiming a speedup from forwarding alone.

## Undeclared Fibonacci with automatic promotion

Run `python3 bench/fib/auto.py 6` with an available CPU. To see the
transitions on a single CLI process, use

```sh
target/release/egcl --tier auto --trace --entry fib \
  --script tests/preview/real-fib.lisp 16 --next 20 --next 20 --next 6.0 --next 16
```

The script driver retains Core in the bootstrap compiler process.
Between invocations it checks user definitions for 1,024 entries or
16,384 backedges. When arithmetic runs, wait for a site to collect
256 samples or for heat to reach 16,384. Waiting preserves counters.
Compilation blocks this boundary while the host emits a body. The
owner verifies and installs it against the original binding. No
replay of user definitions, speculative inlining or OSR is involved.
`auto-generic` uses the same weights without arithmetic or direct-call
speculation. Set `EGCL_DISABLE_DIRECT_SELF_CALLS=1` under `auto` to
keep the arithmetic guards alone.
Successful publication ends training for that definition in this driver.

In the example, T1 sees 3,193 entries followed by 21,891 more. Assigned
T2 takes over once, before the third call. Integer runs return 987,
6765 and 6765. The float call returns 8.0 after twelve exits to T1
with speculation enabled and zero with it disabled. The last integer
call returns 987. The driver is opt-in and does not run in the REPL.

The [first pilot](auto-library-x64.csv) trained with FIB(20) and
timed nine FIB(27) calls per process. On Linux x86-64 the median CPU
times were 82.23 ms with speculative arithmetic, 82.77 ms without and
2.49 ms in SBCL 2.6.10 at speed 3, safety 1. Both EGCL bodies still
called the variadic comparison library. One placement and one process
per mode give no reliable evidence of an arithmetic speedup. Trace
times exclude host startup. Compiler time includes transport and
publication. The guards column counts static frame exits.

With the [direct comparison branch](auto-branch-x64.csv), the same
protocol measured 2.359 ms with speculation, 2.357 ms without and
1.635 ms for SBCL. Both EGCL modes test the operand tags and compare
small integers directly. Other real numbers go through the exact
comparison helper. Avoiding a variadic call on every recursive entry
benefits both modes. These samples show no clear advantage from
speculation and EGCL still takes about 44% longer than SBCL.

With [out-of-line overflow recovery](auto-cold-exits-x64.csv), the
medians were 5.831 ms speculative, 5.741 ms generic and 3.955 ms
for SBCL. The change puts recovery instructions outside the hot
path and keeps the speculative body at 548 bytes. SBCL also slowed
by a factor of 2.4 between runs. These timings cannot establish a
speedup from code placement. EGCL took 1.47 times SBCL's CPU time
with speculation in this run.

### Comparing installed code with Evergreen

Set `EGCL_DUMP_PROMOTIONS=1` on the example above to send each
newly installed T2 body to stderr. Repeat with `--tier auto-generic`.
The program still runs and prints its answers on stdout. Leave the
variable unset when timing. Ordinary `--disassemble` stops before
execution, so it cannot observe these promotion decisions.

On x86-64 at ff61090 with listing enabled, following the successful
integer path for one non-base invocation gave these counts, excluding
the bodies of both children. Frame references count instructions with
an explicit negative RBP displacement, including frame initialization,
argument staging and result loads. They are not all allocator spills.

| Mode | Bytes | Instructions | Tag tests | Frame references | Overflow branches | Indirect calls |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| auto-generic | 651 | 77 | 8 | 20 | 3 | 2 |
| auto | 548 | 69 | 5 | 20 | 3 | 2 |

Count inclusive offsets 0000–0023, 0033–007e, 00a3–00a6, then
027f–0286 and 00bf–01ae for generic or 0218–021f and 00bf–0190
for speculative. The base case takes 14 instructions in either mode.
The speculative path checks N at 0015, the pair for N < 2 at 007c
and N again at 00c9. A float can reach the full body on a prefix miss
and pass the real comparison, so the first two tests give no proof of
N's tag there. The first successful guarded subtraction supplies that
proof for the second one. Both operands of the final sum still need checks.

With conditional range proofs enabled, the promoted body is 497 bytes.
The first subtraction still tests the type and the second has no exit.
Only the final addition checks overflow. The hot recursive path now has
67 instructions, five tag tests and 20 frame references (same offsets
through 00a6, then 01e5–01ec and 00bf–0184). The float probe still
exits to T1 twelve times. Median CPU times for nine FIB(27) calls were
2.315 ms [with the change](auto-range-x64.csv) and 2.216 ms
[on the earlier local build](auto-before-range-x64.csv). The candidate
ran first from an isolated tree. The earlier binary also included
local compiler work. Generic took 2.368 and 2.284 ms respectively,
SBCL 1.636 ms in both runs. These single-process samples establish
the code size reduction only. They show no timing win.

### Guarded direct self calls

On the same undeclared source, automatic T2 now loads the current
callable at both recursive sites, checks its entry against the running
body and calls offset zero directly. For example, the first call uses

```asm
mov rdi,rax                  ; forward n-1 in a register
mov ecx,1
mov rax,[rel slot]
lea r11,[rel body]
cmp r11,[rax+5]
jne resume_before_call
call body
jb transfer
```

In the original framed build, the calls at 0100 and 0149 both execute.
No subtrees are precomputed.
The non-base integer path has 71 instructions and 16 frame references
versus 67 and 20 before the change. Count through 00a6 as above, then
0235–023c and 00bf–0194. The two binding checks add two static
before-call exits. The body grows from 497 to 577 bytes. The 6.0 probe
still takes twelve arithmetic exits and the next integer run takes none.

| Nine FIB(27) calls per process | Generic median CPU | Automatic median CPU | SBCL median CPU |
| --- | ---: | ---: | ---: |
| [Direct calls](auto-direct-x64.csv) | 3.519 ms | 3.204 ms | 2.840 ms |
| [Earlier local binary](auto-before-direct-x64.csv) | 3.858 ms | 4.058 ms | 2.487 ms |

The direct build ran first in an isolated tree. The earlier binary
included unrelated local compiler changes. Both controls moved between
processes, in opposite directions. This is a pilot, insufficient to
attribute the timing difference to direct calls. The generic mode
disables both arithmetic specialization and direct recursion. The
automatic run still took about 13% longer than its SBCL control.

Evergreen at c0926876 materializes entry and operand guards in
[speculate.rs](https://github.com/atgreen/evergreen/blob/c0926876/crates/egcl-compiler/src/t2/speculate.rs#L1854-L1862).
Its [emitter](https://github.com/atgreen/evergreen/blob/c0926876/crates/egcl-compiler/src/t2/emit.rs#L2539-L2600)
folds immediate operands and omits overflow branches only with a
range proof. For a checked fixnum N on the N >= 2 edge both N-1
and N-2 fit. That says nothing about the sum of recursive results.

The [ordinary call path](https://github.com/atgreen/evergreen/blob/c0926876/crates/egcl-compiler/src/t2/ordinary_call.rs#L1310-L1377)
checks recursive argument contracts and can answer a pure return
before entering the child. Its [bounded constant evaluation](https://github.com/atgreen/evergreen/blob/c0926876/crates/egcl-compiler/src/t2/ordinary_prefix.rs#L527-L588)
can also skip recursive work. Measure that separately from call cost.
Evergreen's [30 ms versus 33 ms report](https://github.com/atgreen/evergreen/blob/c0926876/tests/benchmarks/results/2026-10-14-fib-range-proofs.md)
used FIB(35), a bounded parameter and a tuned SBCL unsigned helper
at safety 0. It cannot establish a win on this undeclared workload.

### Placement-controlled self calls

Run the following on an available logical CPU. Supply the same release
binary throughout and keep other work off that CPU.

```sh
python3 bench/fib/auto.py 6 --pairs > build/fib-pairs.csv
python3 bench/fib/pairs.py build/fib-pairs.csv
```

Each pair starts two fresh EGCL processes with automatic arithmetic
specialization. Only the direct-call optimization (including argument
forwarding) changes. The driver verifies both calls in the installed
assembly, one overflow branch, integer answers, twelve deoptimizations
on a float and successful recovery. It times nine warm FIB(27) calls
per process, then runs the SBCL control. Each of four T2 page offsets
appears once in each run order. The SBCL layout is uncontrolled.

Compare the medians within each process, then take the geometric mean
of the direct/indirect ratios. Resample the four placements, keeping
the two orderings together. The descriptive interval uses all 256
ordered bootstrap samples. Four placements provide limited evidence.
The calls within a process share code and do not count as independent
experiments. This experiment does not satisfy the larger thesis gate.

In the [first eight pairs](auto-pairs-x64.csv) the direct variant won
all eight comparisons on both clocks. The median within-pair ratio was
0.9653 for CPU time and 0.9738 for wall time. Use these to describe the
typical change. Pair 5 at offset 32 had an unusually slow indirect
process (5.210 ms CPU versus 2.180 ms for the other indirect process
at that offset). Its cause is unknown. All samples remain included.

| Metric | Indirect | Direct | SBCL |
| --- | ---: | ---: | ---: |
| Median of process medians, CPU ms | 2.201 | 2.116 | 1.636 |
| Median of process medians, wall ms | 2.223 | 2.157 | 1.641 |

The outlier strongly influences the geometric mean. Direct/indirect
CPU ratios at offsets 0, 16, 32 and 48 were 0.967, 0.946, 0.622 and
0.977 respectively. The overall geometric mean was 0.864 with a
descriptive placement bootstrap interval of [0.695, 0.972]. The
paired geometric mean for direct/SBCL was 1.290 on CPU and 1.305 on
wall time. Results apply to this host and undeclared recursive kernel.

### Returning before frame setup

Run `python3 bench/fib/auto.py 6 --frames > build/frames.csv` and
`python3 bench/fib/pairs.py build/frames.csv` for the same placement
protocol with direct calls enabled in both variants. The driver sets
`EGCL_DISABLE_FRAMELESS_RETURNS=1` for the framed control. It verifies
the installed return path and both recursive call targets in each
process. All timed invocations still compute the full recursion tree.

The [first attempt](auto-frames-first-x64.csv) moved the count check,
tag test, comparison and early return ahead of frame allocation. This
reduced the base case from 14 instructions to nine, but a non-base
invocation then checked the argument count twice. The median paired
CPU ratio was 1.020 and only one of eight pairs favored the change.

The [revised run](auto-frames-x64.csv) keeps the count check for
ordinary callers. The two guarded direct calls have already proved
the arity, so they enter at +0006 and execute seven instructions on
the base case. The installed body shrinks from 577 to 570 bytes.
Both modes still have four static exits, one overflow branch, twelve
exits for FIB(6.0) and none on the subsequent integer call.

| Median of process medians | Framed | Frameless | SBCL |
| --- | ---: | ---: | ---: |
| CPU ms | 2.111 | 2.091 | 1.636 |
| Wall ms | 2.118 | 2.117 | 1.641 |

The new path won four of eight pairs. Median paired ratios were 0.999
on CPU and 1.000 on wall time. Keep the geometric CPU ratio of 0.887
in context. One framed process took 5.101 ms against 2.055 ms in its
partner. In the first attempt the outlier went the opposite way.
All samples are retained. The revised placement bootstrap interval
[0.704, 1.002] includes parity. There is no demonstrated timing win.

### Reusing the entry comparison

Run `python3 bench/fib/auto.py 6 --reuse > build/reuse.csv` and
`python3 bench/fib/pairs.py build/reuse.csv`. Both modes have the same
frameless entry and guarded direct recursion. The repeat control sets
`EGCL_DISABLE_ENTRY_REUSE=1`. The older placement controls also set it
to preserve their original comparison.

For FIB(27), count instructions along the installed integer path,
including both recursive call instructions but counting callees separately.
These are assembly counts, independent of timing and hardware counters.
The root adds two arity instructions. Each of the 317,811 leaves takes
seven instructions from +0006. The 317,810 internal invocations take
these inclusive spans in execution order.

| Mode | Spans in hex | Per internal invocation | Total | Text bytes |
| --- | --- | ---: | ---: | ---: |
| Repeat | 0006–0010, 0017–0077, 009c–009f, 022e–0235, 00b8–018d | 71 | 24,789,189 | 570 |
| Reuse | 0006–0010, 0017–006e, 0224–022b, 00ae–0183 | 66 | 23,200,139 | 560 |

The [Linux x86-64 run](auto-reuse-x64.csv) used CPU 6, both orders at
each of four offsets, and the same undeclared source for speed-3 SBCL.
All eight pairs favored reuse. The median paired ratio was 0.928 on CPU
and 0.936 on wall time. Two repeat processes took 4.072 and 4.395 ms
of CPU time. Those outliers pull the geometric CPU ratio down to 0.787
with a descriptive placement bootstrap interval of [0.668, 0.926].
The sample is too small to estimate how often such outliers recur.

| Median of process medians | Repeat | Reuse | SBCL |
| --- | ---: | ---: | ---: |
| CPU ms | 2.130 | 1.983 | 1.637 |
| Wall ms | 2.160 | 2.009 | 1.641 |

### Deferring the comparison literal

Run `python3 bench/fib/auto.py 6 --literal > build/literal.csv` and
`python3 bench/fib/pairs.py build/literal.csv`. Both modes reuse the
entry comparison. The store control sets `EGCL_KEEP_ENTRY_LITERAL=1`,
as does the earlier `--reuse` experiment. Deferring the literal moves
its tagged immediate into the numeric helper path. Integer calls skip
the former MOV and stack store. The 543-byte body executes spans
0006–0010, 0017–005d, 0213–021a and 009d–0172 on each internal call,
64 instructions instead of 66. FIB(27) takes 22,564,519 instructions
in the installed body, down from 23,200,139.

The [Linux x86-64 comparison](auto-literal-x64.csv) shows no clear
timing improvement. Deferral won five of eight pairs. The median paired
CPU ratio was 0.982. Placement ratios ranged from 0.633 to 1.027,
with a geometric mean of 0.890 and descriptive bootstrap interval
[0.707, 1.015]. Both versions still took about 20% more CPU time than
speed-3 SBCL on the same undeclared source.

| Median of process medians | Store | Defer | SBCL |
| --- | ---: | ---: | ---: |
| CPU ms | 1.966 | 1.959 | 1.635 |
| Wall ms | 1.980 | 1.980 | 1.641 |

### Sparse return maps

Run `python3 bench/fib/auto.py 6 --roots > build/roots.csv` and
`python3 bench/fib/pairs.py build/roots.csv`. The dense control sets
`EGCL_DENSE_RETURNS=1`, as do earlier paired experiments. Both arms
defer the literal. The sparse listing must report return masks 0x1
and 0x10 and omit frame-clearing MOVUPS instructions at entry.

In the [Linux x86-64 run](auto-roots-x64.csv), the integer path
skipped seven instructions per internal invocation. Count 0006–0010,
0017–003e, 026c–0273 and 007e–0153 inclusive, giving 57 instructions
and 20,339,849 total for FIB(27), down from 22,564,519. Moving the
initialization to the four cold exits grew text from 543 to 632 bytes.
The two masks take eight additional bytes in the object.

| Median of process medians | Dense | Sparse | SBCL |
| --- | ---: | ---: | ---: |
| CPU ms | 1.944 | 1.855 | 1.635 |
| Wall ms | 1.982 | 1.877 | 1.641 |

Sparse won five of eight pairs. The median paired CPU ratio was
0.952. The first sparse process took 4.556 ms versus 1.949 ms for
its partner at offset zero. Keeping all processes yields a geometric
CPU ratio of 1.073 with a descriptive placement bootstrap interval
[0.927, 1.357]. This run does not establish a timing win.

The [packed exit run](auto-roots-packed-x64.csv) repeats the same
dense versus sparse comparison after replacing 28 individual zero
stores across the four sparse exits with 12 pairs and four singles.
The sparse body shrinks from 632 to 588 bytes. The two instructions
at 026c–0273 move to 0240–0247. All 57 instructions on the recursive
path remain. The listing now checks for MOVUPS and MOVLPS after entry.

| Median of process medians | Dense | Sparse with packed exits | SBCL |
| --- | ---: | ---: | ---: |
| CPU ms | 1.918 | 1.889 | 1.635 |
| Wall ms | 1.942 | 1.914 | 1.641 |

Sparse won five of eight pairs, with a median paired CPU ratio of
0.989 and geometric mean of 0.977. The placement bootstrap interval
[0.936, 1.015] includes parity. These timings compare frame policies.
The size comparison isolates the exit encoding.

### Forming arguments with LEA

Run `python3 bench/fib/auto.py 6 --offsets > build/offsets.csv` and
`python3 bench/fib/pairs.py build/offsets.csv`. Both modes use sparse
maps and packed exits. The separate control and earlier paired tests
set `EGCL_DISABLE_ARGUMENT_OFFSETS=1`. The driver checks both installed
calls, the two root masks, overflow handling and float recovery.

Each subtraction previously loaded a tagged literal, copied RBX into
RAX, subtracted and moved the result to RDI. The signed lower bound
proves that neither subtraction can overflow on the fixnum path.
The installed instructions are now `lea rdi,[rbx-2]` and
`lea rdi,[rbx-4]`. The first subtraction still tests the tag and its
miss reconstructs the tagged literal before resuming T1. Text falls
from 588 to 568 bytes. Counting 0006–0010, 0017–003e, 022c–0233
and 007e–0135 gives 51 instructions per internal invocation and
18,432,989 total in the installed body for FIB(27).

| Median of process medians | Separate | LEA | SBCL |
| --- | ---: | ---: | ---: |
| CPU ms | 1.906 | 1.891 | 1.636 |
| Wall ms | 1.923 | 1.910 | 1.641 |

The [Linux x86-64 run](auto-offsets-x64.csv) split four pairs each way.
The median paired CPU ratio was 1.008. One LEA process at offset 32
took 4.440 ms against 1.900 ms. Including it gives a geometric mean
of 1.104 and placement bootstrap interval [0.958, 1.397]. This
experiment establishes an instruction and text reduction only.

### Forwarding the primary result

Run `python3 bench/fib/auto.py 6 --results > build/results.csv` and
`python3 bench/fib/pairs.py build/results.csv`. Both arms use LEA.
The stack control and previous paired tests set
`EGCL_STORE_CALL_RESULTS=1`. FIB still saves the first result across
the second call. After the second carry check, a single `mov rbx,rax`
replaces the store and reload through [RBP-40h]. The listing records
`resume AfterCall 10, primary=RBX`. The installed body shrinks from
568 to 557 bytes. Counting 0006–0010, 0017–003e, 0221–0228 and
007e–012a gives 50 instructions per internal invocation and
18,115,179 in the installed body for FIB(27).

| Median of process medians | Stack | Register | SBCL |
| --- | ---: | ---: | ---: |
| CPU ms | 1.9012 | 1.8565 | 1.6364 |
| Wall ms | 1.9053 | 1.8688 | 1.6406 |

In the [Linux x86-64 run](auto-results-x64.csv), the register variant
won five of eight pairs. The median paired CPU ratio was 0.992, with
a geometric mean of 0.898 and placement bootstrap interval [0.644,
1.251]. The two slow stack processes (pairs 4 and 6) and the slow
register process (pair 5) all took over 4.3 ms. Their T1 training
also took over 2.5 ms versus under 1.4 ms in all other processes.
The slowdown was visible before promotion. Keep all samples and
make no timing claim.

## Declared argument with forced compilation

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
