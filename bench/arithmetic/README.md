# Arithmetic loop investigation

This experiment uses the [same declared source](../declared.lisp) on
EGCL and SBCL 2.6.10 with speed 3, safety 1 and debug 0. It follows the
[paired protocol](../early.md#protocol) on the same Intel Core Ultra 7
255H, CPU 0, Linux x86-64. Each study has 21 randomized complete blocks,
one fresh process per variant per block. The input is an ordinary simple
vector of 8,192 tagged fixnums. The kernels repeatedly read the mutable
vector and check a changed result after mutation. Type errors, overflow
and actual collection are outside the timed region.

## Why instruction count misled us

The [original loop](../flow-arithmetic.asm) took 16 instructions per
element. Typed SBCL used ten. Two of the six extra instructions implement
a poll and its conditional branch. We tested all combinations of three
changes with a poll on every iteration. The ratios below divide candidate
wall time by ORIGINAL within each block. Intervals are 95% paired bootstrap
intervals. See the [189 raw samples](loop-study.csv).

| Changes | Instructions | Median ns/element | Ratio to original |
|---|---:|---:|---:|
| Original | 16 | 0.3203 | 1.000 |
| Remove unnecessary operand snapshots | 15 | 0.2867 | 0.893 [0.890, 0.899] |
| Undo arithmetic only on overflow | 14 | 0.2840 | 0.884 [0.877, 0.889] |
| Rotate the loop test to the bottom | 15 | 0.2879 | 0.899 [0.893, 0.904] |
| Snapshots and overflow | 13 | 0.2820 | 0.880 [0.875, 0.883] |
| Snapshots and rotation | 14 | 0.2804 | 0.878 [0.868, 0.880] |
| Overflow and rotation | 13 | 0.2748 | 0.858 [0.854, 0.865] |
| All three | 12 | 0.3658 | 1.144 [1.135, 1.148] |

With all three changes, the overflow branch crossed a 64-byte boundary.
The [placement experiment](align-study.csv) varied body alignment while
keeping the loop instructions identical. The unaligned median was 0.3656
ns. Four-byte alignment helped at 0.3255 ns. Aligning to 8, 16, 32 or 64
bytes gave 0.3664–0.3690 ns. Placement alone does not explain the gap.
The 32- and 64-byte requests produced identical placement in this body.

## Poll frequency and exit tests

The [unrolling experiment](unroll-study.csv) retained a trip test before
every iteration. EACH polls before every copy. U polls on entry and on
each native backedge, so the straight-line interval between polls grows
with the number of copies. Each iteration still checks the loaded value
and arithmetic overflow. Times are medians in ns per element.

| Copies | EACH | U | U / SBCL, paired 95% interval |
|---:|---:|---:|---:|
| 1 | 0.3647 | 0.3647 | 1.739 [1.732, 1.752] |
| 2 | 0.3650 | 0.2332 | 1.120 [1.114, 1.124] |
| 4 | 0.3660 | 0.2166 | 1.040 [1.035, 1.043] |
| 8 | 0.3653 | 0.2094 | 1.006 [0.997, 1.009] |

U1 serves as the one-copy control for both columns. SBCL took 0.2083 ns.
Unrolling with every poll retained barely moved throughput. Changing poll
frequency also changes the instruction mix and layout. These measurements
cannot assign a fixed cycle cost to one poll on other workloads or CPUs.

## One exit test per group

Only group loops with a single unit increment and an invariant limit.
First test for exhaustion. The unsigned distance between the two tagged
values then determines whether the full group fits. Run the last copy
alone when fewer iterations remain. All paths back to the group test
poll, and every element still has a tag and overflow check.

| [Variant](group-study.csv) | Native bytes | ns/element | Time / SBCL, paired 95% interval |
|---|---:|---:|---:|
| Original | 448 | 0.3214 | 1.530 [1.517, 1.547] |
| Eight copies with individual trip tests | 869 | 0.2106 | 1.004 [0.998, 1.014] |
| Group of two | 500 | 0.2375 | 1.128 [1.118, 1.139] |
| Group of four | 592 | 0.2008 | 0.956 [0.946, 0.960] |
| Group of eight | 776 | 0.2000 | 0.948 [0.939, 0.952] |

SBCL took 0.2106 ns. The paired ratio for eight copies versus four was
0.995 [0.988, 1.0001]. Choose four for the shorter poll interval and 184
fewer code bytes. This is a provisional x86-64 choice for short, call-free
loops. The experiment does not measure pause latency under contention.

## Fresh run after selecting four

The [confirmation run](declared-final.csv) used the default compiler,
without experiment overrides, for both shared declared functions. In 21
new randomized blocks, the [four-copy body](group4.asm) took 0.2009 ns
per element against SBCL's 0.2102 ns. The paired time ratio was 0.952
[0.932, 0.964]. Counters showed 10 instructions on both sides, 2.75
versus 3 branches, and 1.002 versus 1.052 cycles per element. The EGCL
body matches the GROUP4 study disassembly.

Named EGCL took 0.3703 ns versus 0.9334 ns for redefinable SBCL, ratio
0.396 [0.392, 0.409]. Static SBCL inlining still won at 0.2096 ns, with
a guarded EGCL / STATIC ratio of 1.768 [1.748, 1.790]. Named calls
retain their binding guard and are excluded from grouping. The EGCL
compiler still receives a supplied callee observation. These narrow
results say little about whole applications or other processors.

## SSA rotation

[Raw samples](ssa-rotation-x64.csv) from Linux x86-64 on a Core Ultra 7
255H, pinned to CPU 0. Each of 21 randomized blocks used 14 fresh
processes and at least 200 ms per timing. Separate tests ran on CPU 6
during part of the experiment. This diagnostic uses untyped
[kernels](../kernels.lisp) and wall time without hardware counters.

BASE is T1. REG is the preview with no supplied inline observations,
including four-way grouping on ARITHMETIC. TOP and BOTTOM are general
T2 with arithmetic guards, generic AREF and no profile training. BOTTOM
rotates the loop. NAMED calls a T1 leaf unless marked T2, where the
same callable is promoted before timing. SIDE exits before adding a
sentinel. Timed data never hits it and a separate check forces the exit.

| Kernel | BASE | REG | TOP | BOTTOM | Paired BOTTOM/TOP (95% bootstrap CI) |
|---|---:|---:|---:|---:|---:|
| ARITHMETIC | 1.3504 | 0.2027 | 1.1471 | 1.1519 | 1.0044 [0.9926, 1.0176] |
| SIDE | 1.3899 | 0.3380 | 1.2397 | 1.2166 | 1.0043 [0.9814, 1.0205] |
| NAMED | 2.1154 | 1.3417 | 1.9736 | 1.9598 | 0.9950 [0.9856, 1.0059] |
| NAMED (T2 leaf) | — | — | 1.9951 | 2.3029 | 1.0198 [0.9955, 1.0242] |

Times are median ns per element. The last column takes the median of
within-block ratios, which can differ substantially from the ratio of
medians. Every interval includes one. Leave rotation opt-in. General
T2 still polls and checks the bound every iteration. Its arithmetic
loop also stores constants already selected as immediate operands.
This study does not isolate the cost of those stores or grouping.

```sh
python3 bench/pairs.py build/rotation.csv --rotation --blocks 21 --no-perf
python3 bench/report.py --rotation build/rotation.csv
```

## SSA grouping

[Raw samples](ssa-grouping-x64.csv) use the same untyped inputs, CPU,
pinned randomized process design and wall-time clock as the rotation
study. The 21 blocks each have eight samples. Other regression checks
were running during part of the study. TOP retains the scalar loop.
FOUR forces grouping with the same arithmetic guards and generic AREF.
Both use the top test. No profile training or rotation is enabled.
The table shows median ns per element and paired wall-time ratios.

| Kernel | T1 | Preview | TOP | FOUR | FOUR/TOP (95% bootstrap CI) |
|---|---:|---:|---:|---:|---:|
| ARITHMETIC | 1.3504 | 0.2023 | 1.1551 | 1.0840 | 0.9510 [0.9349, 0.9611] |
| SIDE | 1.3870 | 0.3377 | 1.1991 | 1.1248 | 0.9428 [0.9372, 0.9556] |

Arithmetic text grew from 725 to 2,197 bytes and median compile plus
install time rose from 459 to 715 microseconds. SIDE grew from 772 to
2,313 bytes and from 496 to 851 microseconds. The lower poll frequency
comes with replicated array dispatch and guard code. Grouping stays
opt-in. The separate profile selection policy needs its own study.

```sh
python3 bench/pairs.py build/grouping.csv --grouping --blocks 21 --no-perf
python3 bench/report.py --grouping build/grouping.csv
```

## Trained T2

At commit `4a60d25`, a separate instrumented T1 process runs each kernel once on 8,388,608
elements, checks its sum and drains the [profile batches](ssa-trained-x64.profiles).
Each fresh T2 compile reads its kernel's frozen observations. The training
process is outside the timing interval. The timed inputs have the same
distribution and seed. This measures steady state on a familiar workload.
Both profiled variants must select the expected number of AREF guards
and must recover once after a ratio replaces a fixnum.

[Raw counters and timings](ssa-trained-x64.csv) cover 21 randomized
blocks on CPU 0 of the same Linux x86-64 Core Ultra 7 255H. Other
validation ran on CPU 6 during part of the study. TOP and FOUR use forced
arithmetic guards with generic array access. PGO and PGO4 use feedback
for both arithmetic and array access. FOUR and PGO4 group four copies.
REG is preview T2. SBCL 2.6.10 uses speed 3, safety 1 and debug 0 for
both SPEED (same untyped source) and TYPED (declared input vector, loop
bound, accumulator and element type). Both read the same mutable simple
vector. SIDE has no matching SBCL source in this study.

Medians per element from 252 samples follow. Each time ratio is
the median of paired wall-time ratios with a 95% bootstrap interval.

| Kernel | Variant | ns | Instructions | Cycles | Variant / PGO |
|---|---|---:|---:|---:|---:|
| Arithmetic | TOP | 1.1496 | 52 | 5.567 | 0.9857 [0.9634, 0.9943] |
| | FOUR | 1.0868 | 49.5 | 5.224 | 0.9193 [0.9092, 0.9350] |
| | PGO | 1.1771 | 53 | 5.756 | 1 |
| | PGO4 | 1.0939 | 50.5 | 5.251 | 0.9274 [0.9143, 1.0483] |
| | REG | 0.2033 | 10 | 1.002 | 0.1718 [0.1708, 0.1729] |
| | SPEED | 2.5093 | 71 | 12.06 | 2.1324 [2.1207, 2.1400] |
| | TYPED | 0.2109 | 10 | 1.052 | 0.1789 [0.1783, 0.1806] |
| Side exit | TOP | 1.1999 | 56 | 5.796 | 0.7899 [0.7679, 0.8473] |
| | FOUR | 1.1235 | 53.5 | 5.413 | 0.7493 [0.7219, 0.7763] |
| | PGO | 1.5147 | 58 | 7.381 | 1 |
| | PGO4 | 1.3159 | 55.5 | 6.362 | 0.8875 [0.8196, 0.9333] |
| | REG | 0.3408 | 15 | 1.677 | 0.2267 [0.2097, 0.2377] |

The trained fast path still checks array tag, layout, index tag and
length every iteration. Generic AREF already tries simple vectors first.
The preview checks owner and minimum length at entry, keeps the running
sum and counter in registers and takes the slow poll out of line. In
PGO4 each copy materializes both folded constants, writes the unchanged
counter back and copies the addition result through a stack temporary.
Branch misses were below 0.00001 per element throughout (row medians).
The measurements do not isolate the cost of each instruction sequence.

```sh
python3 bench/pairs.py build/trained.csv --trained
python3 bench/report.py --trained build/trained.csv
```

## Assigned copies and constants

The [paired measurements](ssa-moves-x64.csv) use the same CPU, training
method and [profile data](ssa-moves-x64.profiles) as the trained study.
HOMES disables selection of copies and constants. PGO4 selects them,
allowing the allocator to keep values in registers and to reconstruct
constants on recovery. Both group four iterations. The 21 randomized
blocks ran from an isolated copy of the sources on CPU 0, with tests on
CPU 6 during part of the run. The measured compiler and driver files
were compared byte for byte with the working tree.

| Kernel | Median ns/element before → after | Instructions | Cycles | Paired PGO4/HOMES (95% bootstrap CI) |
|---|---:|---:|---:|---:|
| Arithmetic | 1.0798 → 0.7846 | 50.5 → 40.5 | 5.255 → 3.844 | 0.7221 [0.6278, 0.7273] |
| Side exit | 1.3055 → 0.9945 | 55.5 → 49.5 | 6.360 → 4.833 | 0.7612 [0.6779, 0.8068] |

On the first grouped arithmetic iteration the mask and increment no
longer have separate stack stores. The counter stays in a register
across the array load. The sum moves between registers instead of
passing through a stack temporary. Text shrank from 1,572 to 1,377
bytes. Array checks and 11.5 branches per element remain. These
measurements cover x86-64 only.

```sh
python3 bench/pairs.py build/moves.csv --moves
python3 bench/report.py --moves build/moves.csv
```

## Entry guards

[Observations](ssa-entry-x64.profiles) and [raw samples](ssa-entry-x64.csv)
use the trained protocol on Linux x86-64, Core Ultra 7 255H, CPU 0.
Other validation ran on CPU 6 during part of the study. Each of 21
randomized blocks pairs PGO with ENTRY and PGO4 with ENTRY4. The latter
pair groups four iterations. All four select copies and constants.

The entry variants check the vector tag, layout, minimum length of
8,192 and seed tag once. They propagate the accumulator tag around the
loop and keep per-element tag and overflow checks. Both optimizations
are switched together. This comparison measures their combined effect.
The table gives medians per element with 95% bootstrap intervals for
the paired time ratios.

| Kernel | Comparison | ns before → after | Instructions | Cycles | Paired ratio |
|---|---|---:|---:|---:|---:|
| Arithmetic | ENTRY/PGO | 0.9542 → 0.7363 | 46 → 33 | 4.603 → 3.583 | 0.7701 [0.7642, 0.7786] |
| Arithmetic | ENTRY4/PGO4 | 0.7827 → 0.5131 | 40.5 → 24.5 | 3.829 → 2.515 | 0.6575 [0.6510, 0.6612] |
| Side exit | ENTRY/PGO | 1.1247 → 0.9302 | 53 → 40 | 5.449 → 4.527 | 0.8234 [0.8145, 0.8297] |
| Side exit | ENTRY4/PGO4 | 1.0018 → 0.7416 | 49.5 → 33.5 | 4.830 → 3.574 | 0.7370 [0.7343, 0.7427] |

Grouped arithmetic falls from 11.5 to 4 branches per element.
The disassembly shows repeated register transfers through RAX and R11
and stack traffic around the header poll. Preview T2 retired 10
instructions per element in the separate trained study above.

```sh
python3 bench/pairs.py build/entry.csv --entry
python3 bench/report.py --entry build/entry.csv
```

## Assigned operands on x86-64

[84 samples](ssa-direct-x64.csv) in 21 randomized blocks on Linux,
Core Ultra 7 255H, CPU 0. Both variants replay the same [native T1
profiles](ssa-direct-x64.profiles) from one 8,388,608-element training
pass per kernel. Both group four iterations and hoist vector guards.
ENTRY4 uses scratch registers. DIRECT4 uses the assigned operands.
Each sample runs in a fresh process for at least 200 ms. Times are
medians per element. Ratios use paired blocks with 95% bootstrap intervals.

| Kernel | ns (ENTRY4 → DIRECT4) | Retired instructions | Cycles | DIRECT4 / ENTRY4 |
|---|---:|---:|---:|---:|
| Arithmetic | 0.5045 → 0.3843 | 24.5 → 17.25 | 2.516 → 1.900 | 0.7613 [0.7502, 0.7669] |
| Side exit | 0.7307 → 0.6616 | 33.5 → 27.25 | 3.568 → 3.234 | 0.9051 [0.8966, 0.9146] |

In the first arithmetic iteration, the vector load and guarded ADD
lose six register copies on the success path. The load reads directly
from `0x9(%rdi,%rdx,4)` into RDX. ADD consumes RSI and updates RDX.
JNO skips a recovery SUB that restores the element for T1. The copy
count comes from disassembly. Hardware counters measure total retired
instructions. This experiment has no SBCL or native Arm timing rows.

## Conditional poll saves on x86-64

[126 samples](ssa-polls-x64.csv) in 21 randomized blocks on the same
Linux x86-64 CPU 0, with fresh [T1 profiles](ssa-polls-x64.profiles).
Other tests ran on CPUs 6–9 during part of the measurement. DIRECT4
replays the previous implementation. TEST4 adds assigned operands for
the loop bounds, short-group test and equality branches. POLL4 also
keeps registers across disabled polls. All three run the same untyped
four-way grouped loop. Compare within this experiment because clock
speed and code placement can vary across runs.

| Kernel | Variant | Median ns/element | Instructions | Cycles | Relative to DIRECT4 (paired 95% bootstrap interval) |
|---|---|---:|---:|---:|---:|
| Arithmetic | DIRECT4 | 0.4016 | 17.25 | 1.897 | 1 |
| | TEST4 | 0.4349 | 17.25 | 2.061 | 1.0807 [1.0659, 1.1041] |
| | POLL4 | 0.3911 | 16.25 | 1.877 | 0.9736 [0.9620, 0.9796] |
| Side exit | DIRECT4 | 0.6907 | 27.25 | 3.247 | 1 |
| | TEST4 | 0.5036 | 19.75 | 2.413 | 0.7255 [0.7185, 0.7355] |
| | POLL4 | 0.4699 | 18.25 | 2.279 | 0.6796 [0.6775, 0.6883] |

Isolating the conditional saves gives POLL4/TEST4 ratios of 0.9053
[0.8956, 0.9161] and 0.9404 [0.9250, 0.9425] respectively. Assigned
tests alone slowed arithmetic by 8% with unchanged instruction count.
The combined change increased arithmetic text from 952 to 1,056 bytes.
The side-exit case benefits more because every copy tests equality.

In the measured arithmetic body, JE at 0x107 skips four stores, the
helper call and four reloads, landing at 0x15c. The header then uses
RBX and RSI directly. The scalar join and latch still spill the index
and accumulator. Three increments still materialize tagged one and
check overflow. No native Arm or SBCL timings were taken in this run.

## Group distance and counter overflow on x86-64

[84 samples](ssa-ranges-x64.csv) in 21 randomized blocks on Linux,
Core Ultra 7 255H, CPU 0. Both variants replay the same [native T1
profiles](ssa-ranges-x64.profiles) on the untyped four-way loop.
Validation ran on CPU 6 during part of the study. POLL4 uses signed
comparison facts alone. RANGE4 also uses the full-group distance on
the fallthrough edge. Reported times are medians per element, with
paired bootstrap intervals for the ratios.

| Kernel | ns (POLL4 → RANGE4) | Instructions | Cycles | RANGE4 / POLL4 (95%) |
|---|---:|---:|---:|---:|
| Arithmetic | 0.3805 → 0.2864 | 16.25 → 14.75 | 1.882 → 1.394 | 0.7480 [0.7443, 0.7578] |
| Side exit | 0.4567 → 0.3192 | 18.25 → 16.75 | 2.282 → 1.547 | 0.6993 [0.6943, 0.7051] |

Arithmetic text shrank from 1,056 to 882 bytes. All four increments
use ADD with immediate 2, the tagged unit. Each accumulator addition
still branches on overflow to preserve T1 recovery. The scalar join
and latch still store and reload the accumulator and index. The study
compares these T2 variants only. Arm validation ran under QEMU.

## Register allocation across joins on x86-64

[126 samples](ssa-phis-x64.csv) in 21 randomized blocks on Linux,
Core Ultra 7 255H, CPU 0. Validation ran on CPUs 6–15 during part of
the run. RANGE4 and PHI4 replay the same [native T1 profiles](ssa-phis-x64.profiles).
PHI4 propagates register demand across phi inputs and prefers one
register for their disjoint ranges. Times are medians per element.
Ratios use paired wall times with 95% bootstrap intervals.

| Kernel | Variant | ns | Instructions | Cycles | PHI4 / control |
|---|---|---:|---:|---:|---:|
| Arithmetic | RANGE4 | 0.3077 | 14.75 | 1.395 | 0.7833 [0.7725, 0.7883] |
| | PHI4 | 0.2368 | 12 | 1.103 | 1 |
| | SBCL SPEED | 2.7063 | 71 | 12.06 | 0.0883 [0.0869, 0.0898] |
| | SBCL TYPED | 0.2258 | 10 | 1.051 | 1.0592 [1.0425, 1.0653] |
| Side exit | RANGE4 | 0.3395 | 16.75 | 1.546 | 0.9053 [0.9013, 0.9223] |
| | PHI4 | 0.3072 | 14.5 | 1.425 | 1 |

SBCL 2.6.10 uses speed 3, safety 1 and debug 0 in both controls.
SPEED uses the same undeclared source as EGCL. TYPED declares the
trip range, vector length, seed, accumulator and element types. All
use mutable simple vectors. EGCL trains before timing and checks
deoptimization on a ratio after timing. TYPED checks a fixnum mutation.
The comparison measures steady-state execution of this specific loop.

The arithmetic body shrank from 882 to 778 bytes. The scalar join
at 0x265 and backedge at 0x2ca carry the index in RBX and sum in RDX.
No stack access remains on the successful full-group path with polling
disabled. Slow polls and overflow exits still publish roots. Two
register copies between additions and two header tag tests remain.

Median EGCL compile plus install time changed from 754.9 to 771.3 µs
on arithmetic (paired ratio 1.0036 [0.9656, 1.0151]) and from 854.5
to 847.7 µs on side exit (0.9855 [0.9709, 0.9990]). This includes
the hosted front end, T1 and T2 emission and code installation. It
excludes training and compiler startup.

## Loop comparison proofs on x86-64

BOUNDS4 changes PHI4 by applying fixnum proofs to hot signed loop
exits. Check the limit at entry and prove the index through all its
incoming values. The x86-64 header goes directly from the poll skip
to CMP and JGE at 0x14e. Individual element tags, accumulation overflow,
the remainder path and recovery remain checked. Arithmetic dropped from
12 to 11 retired instructions and from 3.5 to 3 branches per element.
Its text shrank from 778 to 760 bytes.

Two studies on Linux, Core Ultra 7 255H, CPU 0 used 21 randomized
blocks each. Each process executes a fresh variant. Both use SBCL
2.6.10 at speed 3, safety 1 and debug 0 with the same SPEED and TYPED
controls as the phi study. SPEED and EGCL use undeclared arithmetic.
Only TYPED receives explicit type information. No SBCL comparison
was made for the extra side exit. EGCL replays a separate T1 training
pass. Each EGCL variant checks the result after a ratio mutation
outside the timed region.

[First run](ssa-bounds-x64.csv) with [profiles](ssa-bounds-x64.profiles)
overlapped validation on CPUs 6–15. Paired wall ratios with 95%
bootstrap intervals were 0.9236 [0.9099, 0.9362] for BOUNDS4/PHI4 on
arithmetic and 0.8784 [0.8727, 0.8948] for the side exit. BOUNDS4/TYPED
was 0.9577 [0.9504, 0.9855] by elapsed time and 0.9579 [0.9568, 0.9591]
by cycles per element. The small margin prompted a repeat without
concurrent validation.

The [repeat](ssa-bounds-repeat-x64.csv) used the same randomization
seed and [training profiles](ssa-bounds-repeat-x64.profiles) without
concurrent validation. Medians per element were

| Kernel | Variant | ns | Cycles | Instructions | Branches |
|---|---|---:|---:|---:|---:|
| Arithmetic | PHI4 | 0.2341 | 1.112 | 12 | 3.5 |
| Arithmetic | BOUNDS4 | 0.2133 | 1.012 | 11 | 3 |
| Arithmetic | SPEED | 2.5870 | 12.05 | 71 | 20 |
| Arithmetic | TYPED | 0.2162 | 1.052 | 10 | 3 |
| Side exit | PHI4 | 0.2997 | 1.433 | 14.5 | 4.5 |
| Side exit | BOUNDS4 | 0.2610 | 1.263 | 13.5 | 4 |

Paired BOUNDS4/PHI4 wall ratios were 0.9127 [0.8923, 0.9436] on
arithmetic and 0.8707 [0.8465, 0.8946] on the side exit. Cycle ratios
were 0.9096 [0.9074, 0.9106] and 0.8801 [0.8795, 0.8824].
BOUNDS4/SPEED took 0.0822 [0.0807, 0.0833] of the time. Against
TYPED, the wall ratio of 0.9749 [0.9489, 1.0037] includes parity
even though cycles fell to 0.9628 [0.9603, 0.9640]. This comparison
covers one trained kernel with narrower EGCL language support.

Host compilation and installation medians rose from 668.8 to 684.8 µs
on arithmetic and 754.5 to 767.9 µs on the side exit. Paired ratios
were 1.0063 [0.9600, 1.0983] and 1.0151 [0.9737, 1.0423].
Only BOUNDS4 timed an extra schedule assertion, so these measurements
cannot isolate the cost of the pass.

## Register preferences and loop placement on x86-64

TIES4 enables copy and two-address preferences on top of BOUNDS4.
The arithmetic loop now holds its sum in RDX through all four additions.
Two copies to R8 at 0x1b4 and 0x208 disappeared, as did one preheader
copy. This shifts the poll from 0xf2 to 0xef. On SIDE the header shifts
from 0x106 to 0x100. Reassigning the trained graphs with each prefix of
the ten-register bank produced the same spill slot counts under either
policy. Arithmetic used five slots with zero registers and one fewer
per added register down to zero. SIDE started at six slots.

Both studies used the same Core Ultra 7 255H, Linux CPU 0, seed 771,
21 randomized blocks and T1 training protocol as the bounds study.
Each sample runs for at least 200 ms. Other verification ran on the
same machine during portions of the studies. Ratios below use paired
samples and 95% bootstrap intervals.

[Unpadded results](ssa-ties-x64.csv) and [profiles](ssa-ties-x64.profiles)
show a regression despite fewer instructions. Arithmetic shrank from
760 to 751 bytes and from 11 to 10.5 instructions per element. Median
time rose from 0.2311 to 0.2428 ns per element, paired ratio 1.0665
[1.0306, 1.0793]. Cycles rose from 1.010 to 1.077, ratio 1.0667
[1.0645, 1.0679]. SIDE shrank from 912 to 894 bytes and from 13.5 to
12.5 instructions. Its wall ratio was 1.0057 [0.9532, 1.0177] and its
cycle ratio was 1.0022 [1.0012, 1.0030]. Host compilation plus installation
took 737.3 to 829.0 µs on arithmetic (1.0584 [0.9917, 1.0945]) and
913.8 to 902.6 µs on SIDE (0.9994 [0.9776, 1.0464]).

[Matched results](ssa-matched-x64.csv) and [profiles](ssa-matched-x64.profiles)
use MATCH4, which requests padding before binding the header label.
The experiment checks the installed backedge targets against BOUNDS4.
The padding executes only on initial entry. These offsets are controls
specific to the measured kernels and stay in the benchmark driver.

Three bytes of padding on arithmetic and six on SIDE restore the
original header offsets. Arithmetic took 0.2125 to 0.2135 ns per element
(1.0013 [0.9528, 1.0383]) and 1.012 to 1.009 cycles (0.9970 [0.9943,
0.9980]). SIDE took 0.2647 to 0.2563 ns (0.9736 [0.9489, 1.0044])
and 1.263 to 1.262 cycles (0.9989 [0.9982, 0.9995]). Compile and
install ratios were 1.0240 [0.9507, 1.0660] and 0.9857 [0.9000, 1.0165].
The matched run emitted a host warning while loading an unrelated
rotation variant before timing. After fixing that variant, replay
checked all six installed disassemblies and both training profiles.

Both matched wall intervals include parity. The results show placement
sensitivity and leave the exact microarchitectural cause open. The
two studies ran separately. Keep the preference experimental until a
general placement policy works across kernels and caller layouts.

## Reproduce

From the repository root, choose unused output names. Each runner also
writes its installed code disassembly to the build directory.

```sh
mkdir -p build
for experiment in loops alignments unroll groups declared direct polls ranges phis bounds ties matched
do
  python3 bench/pairs.py --"$experiment" "build/$experiment.csv"
  python3 bench/report.py --"$experiment" "build/$experiment.csv"
done
python3 bench/test_report.py
cargo test --release --offline --test templates
```

Native tests cover all remainder positions, ratio and overflow misses in
each copy, nested counted loops, aliasing, mutable operands, forced poll
recovery and a two-register bank. The plan tests reject changing limits,
nonunit steps and multiple writes to the counter.

## Automatic entry pilot

Run `python3 bench/adaptive.py build/auto.csv --blocks 1` on Linux
x86-64. [Pilot CSV](adaptive-pilot-x64.csv) uses one randomized block
on CPU 0, Intel Core Ultra 7 255H, SBCL 2.6.10 and a release build.
Each offset pairs separate processes. One block has no useful confidence
interval and cannot pass the [removal gate](../../docs/validation.md#preview-t2-retirement).

| Kernel | Variant | Wall ns/element across offsets | Instructions/element |
|---|---|---:|---:|
| ARITHMETIC | SPEC | 0.199–0.203 | 10 |
| ARITHMETIC | AUTO | 0.271–0.278 | 15 |
| NAMED | SPEC | 0.364–0.367 | 15 |
| NAMED | AUTO | 1.086–1.103 | 49 |

AUTO starts with the original instrumented T1 bodies. The window owner
checks heat between invocations, at 1,024 entries or 16,384 backedges
per site. Both kernels triggered after two batches of 8,192 elements.
The SBCL process retains the exact input Core and compiles only after
receiving a frozen batch. The owner waits for the process, validates the
ticket, installs the object at the requested offset and publishes it
through the original callable. The benchmark fails on decline, stale
publication, missing promotion or wrong results. Each process verifies
ratio recovery after timing and NAMED also changes the callee.

The CSV separates T1 compilation, initial installation, warmup and
promotion from the first full invocation and the steady interval.
Publication time includes IPC, T2 compilation, compiler shutdown and
installation. T2 compile time is a subset. SPEC compiles both bodies
up front. Host compiler startup is outside both measurements.

ARITHMETIC selected ungrouped assigned code. The initial threshold
does not guarantee the 1,024 branch samples needed for grouping.
NAMED selected guarded inlining and still had a substantial instruction
gap. Both regressions persist across this sweep. These results apply to
an opt-in single-owner experiment. It lacks a background queue, concurrent
mutation, automatic OSR, repeated recompilation and production backoff.

## Promoted inline loops on x86-64

The [entry-check run](inline-entry-x64.csv) and [rotated run](inline-rotated-x64.csv)
each used two randomized blocks of `python3 bench/adaptive.py OUTPUT --blocks 2`
on a Linux Intel Core Ultra 7 255H. Each block visits all four offsets.
The first run used the compiler in d5f5de9. The second places identity
misses out of line, compares the poll slot directly, coalesces copies
and rotates counted inline loops. The accumulator stays in one register.
Profile counts follow the original body edge when rotation reverses the
branch. Every AUTO process checked ratio recovery and redefinition for
NAMED. The second run also exercised a short vector on the entry exit.

Across eight NAMED samples, AUTO went from 19 to 15 instructions per
element and from 2.371 to 1.805 median cycles per element. The latter
ranged from 1.781 to 1.912, with SPEC at 1.807 (1.801 to 1.900).
Median wall time fell from 0.476 to 0.394 ns per element. SPEC took
0.397 ns in the second run. The two runs used separate processes and
system load varied. Two blocks per offset provide pilot evidence only.
The full timing gate and SBCL comparisons remain open.

## Branch evidence at the first promotion

The [early branch pilot](early-branch-x64.csv) repeats the
[rotated run](inline-rotated-x64.csv) with 8–15 visits between
early branch samples and the usual 16–47 for other sites. Both
used two randomized blocks at four offsets on Linux x86-64,
Core Ultra 7 255H. All eight AUTO arithmetic processes selected
grouping after two T1 calls and 16,384 backedges. The earlier run
selected scalar code in all eight.

ARITHMETIC fell from 14 to 11.75 instructions per element. Median
cycles fell from 1.382 (1.371–1.386) to 1.184 (1.173–1.192) and
median wall time from 0.293 to 0.237 ns. Preview SPEC still took
10 instructions and 1.003 cycles in the second run. Median T1 warmup
rose from 61 to 71 µs and T2 compilation from 251 to 436 µs. NAMED
warmup rose from 87 to 94 µs and the inlined loop still retired 15
instructions per element. These separate runs measure the full policy
change, including the extra cost of compiling the grouped body.

## Register allocation at the first promotion

The [register preference pilot](early-ties-x64.csv) repeats the early
branch experiment with the x86-64 inliner's register preferences also
enabled for non-inlined AUTO bodies. Disassembly shows the grouped
loop keeps the accumulator in RSI and the index in RDX. Six register
moves disappear per four elements, taking ARITHMETIC from 11.75 to
10.25 instructions per element. SPEC retired 10.

Across two blocks, AUTO median cycles per element fell from 1.184
to 1.008 (1.004–1.013), versus 1.003 (1.002–1.006) for SPEC. Both
samples at each of the four offsets improved over the earlier run.
Median wall time fell from 0.237 to 0.202 ns and median T2 compile
time rose from 436 to 457 µs. NAMED still retired 15 instructions
per element. The two runs were separate and the ranges are sample
extrema. The 21-block paired gate with SBCL controls remains open.

## Measuring preview retirement

Run `python3 bench/adaptive.py build/parity.csv` on Linux x86-64 with
access to the PMU. Choose a new output name for each run. The driver
writes the installed bytes, disassembly and frozen AUTO batches under
`build/parity.evidence/BLOCK-ORDER/`. It aborts on decline, failed
publication or incorrect recovery. Each randomized block contains 16
fresh EGCL processes and six SBCL processes. Each kernel shares the
same three SBCL controls across its four placement comparisons within
a block. SPEED uses speed 3 and safety 1. TYPED adds type declarations
and NOTINLINE with the same mutable simple vector.

Run `python3 bench/parity.py build/parity.csv --archive build/parity.txt`.
The analyzer checks each recorded loop address against its disassembly
and compares installed text hashes across blocks before saving the
compact archive. It keeps one disassembly per kernel and tier at entry
offset zero and one verified common profile per kernel. Keep the full
artifacts if the profiles or code vary. Omit `--archive` to recompute
the timing decision from a saved CSV alone.

The timing check requires 21 complete blocks. It resamples paired
per-element ratios within each placement using the early experiment's
10,000-draw median bootstrap. An upper bound above 1 for AUTO/SPEC
on either CPU or wall time keeps the preview. For AUTO versus default
SBCL the upper wall bound must be strictly below 1. SPEED and TYPED
provide context. A nonzero exit can indicate a valid run that missed
the timing thresholds. The [other retirement checks](../../docs/validation.md#preview-t2-retirement)
still apply.

Startup includes compilation, installation, any T1 training and full
promotion round trip, then the first batch of 8,388,608 elements.
The crossover estimate divides any excess startup cost by the measured
steady wall saving per element in that pair. It reports the median
additional elements after the first batch. A slower steady rate has
no sustained crossover. Timings exclude starting the host Lisp and
loading the compiler. Each process makes one untimed full invocation
before counting steady T2 calls. Recovery counts cover the separate
ratio and, for NAMED, redefinition probes plus AUTO's short vector.

The [typed SBCL inlining comparison](inline-control.md) isolates the
effect of permitting SBCL to inline the named call.

## First complete automatic promotion comparison

At `96cf06f`, 21 blocks on Linux x86-64
(Core Ultra 7 255H, CPU 0, SBCL 2.6.10, Rust 1.94.1 release)
produced [462 samples](parity-x64.csv) and a [code and profile
archive](parity-x64.txt). The host was shared. All 168 AUTO processes
promoted after two T1 calls. ARITHMETIC grouped four iterations and
NAMED inlined the mutable global. No timed call deoptimized across
9,367 AUTO calls for ARITHMETIC and 5,142 for NAMED. Every process
passed its separate mutation and recovery probes.

Median paired wall and CPU ratios with 95% intervals follow. The
last three columns use wall time. Lower favors AUTO.

| Kernel | Offset | AUTO/SPEC wall | AUTO/SPEC CPU | AUTO/SBCL | AUTO/SPEED | AUTO/TYPED |
|---|---:|---:|---:|---:|---:|---:|
| ARITHMETIC | 0 | 1.0109 [1.0066, 1.0216] | 1.0106 [1.0065, 1.0208] | 0.0810 [0.0807, 0.0815] | 0.0814 [0.0811, 0.0820] | 0.9699 [0.9633, 0.9723] |
| ARITHMETIC | 16 | 1.0048 [0.9987, 1.0069] | 1.0048 [0.9996, 1.0060] | 0.0808 [0.0801, 0.0813] | 0.0812 [0.0807, 0.0816] | 0.9693 [0.9610, 0.9724] |
| ARITHMETIC | 32 | 1.0071 [1.0018, 1.0121] | 1.0099 [1.0042, 1.0179] | 0.0811 [0.0806, 0.0817] | 0.0814 [0.0809, 0.0819] | 0.9709 [0.9649, 0.9728] |
| ARITHMETIC | 48 | 1.0070 [0.9986, 1.0103] | 1.0064 [0.9997, 1.0104] | 0.0808 [0.0806, 0.0811] | 0.0812 [0.0807, 0.0814] | 0.9662 [0.9636, 0.9700] |
| NAMED | 0 | 1.0122 [1.0064, 1.0428] | 1.0124 [1.0060, 1.0416] | 0.1243 [0.1239, 0.1257] | 0.1262 [0.1256, 0.1278] | 0.4278 [0.4255, 0.4357] |
| NAMED | 16 | 0.9765 [0.9425, 0.9888] | 0.9857 [0.9747, 0.9890] | 0.1222 [0.1214, 0.1234] | 0.1238 [0.1232, 0.1248] | 0.4203 [0.4172, 0.4229] |
| NAMED | 32 | 0.9954 [0.9809, 1.0063] | 0.9968 [0.9861, 1.0233] | 0.1226 [0.1222, 0.1242] | 0.1246 [0.1244, 0.1254] | 0.4228 [0.4216, 0.4257] |
| NAMED | 48 | 1.0001 [0.9865, 1.0078] | 0.9911 [0.9832, 1.0022] | 0.1229 [0.1217, 0.1247] | 0.1245 [0.1230, 0.1254] | 0.4214 [0.4196, 0.4313] |

Only NAMED at offset 16 satisfied both SPEC bounds. Keep preview T2.
NAMED retired 15 instructions per element in both versions, with
placement-dependent results. ARITHMETIC retired 10.25 versus 10.
AUTO takes an unconditional jump to the poll after each four-element
group. SPEC falls through to that poll and uses the distance test
to branch back to the full body. AUTO also branches over recovery
code after each successful checked addition.

Across the 84 AUTO processes per kernel, median T1 training took 69 µs
for ARITHMETIC and 98 µs for NAMED. Median promotion took 4.42 and
4.39 ms, including 451 and 362 µs compiling T2. Median elapsed cost
through the first full invocation was 6.55 and 8.00 ms versus 3.20
and 8.47 ms for typed SBCL. Against default SBCL the median pair had
already broken even by that first batch at every offset. The typed
NAMED control explicitly forbids inlining. These restricted kernels
do not establish general Lisp performance.

## Rotating the grouped loop

On the same host, the [two-block rotation pilot](rotated-auto-x64.csv)
removed one unconditional jump per full group. Every ARITHMETIC AUTO
sample retired 10 instructions per element, down from 10.25 in the
complete comparison. At entry offset 48 both samples took over 1.07
cycles per element. Moving cloned recovery code out of line in a
separate experiment left that placement sensitivity. The compiler
keeps the original recovery layout.

The [alignment pilot](rotated-aligned-x64.csv) repeated two blocks
with only ARITHMETIC and its controls. Aligning the full body to 16
bytes added 12 bytes of skipped padding. At offset 48, AUTO fell to
1.006 and 1.008 cycles per element. All eight samples were between
1.004 and 1.012, with a median of 1.009, essentially unchanged from
the original 21-block median. The machine was busy and wall times
varied widely. Neither pilot establishes timing parity.

## Automatic promotion on the Core Ultra 7 255H

At revision `2a5b2507b` (the benchmark fix merged as #1062), run
`python3 bench/adaptive.py build/paired.csv --cpu 3` on Linux x86-64
with SBCL 2.6.10. The [462 samples](parity-255h.csv) cover 21 randomized
blocks. The [archive](parity-255h.txt) records installed code hashes,
profiles and disassemblies. All 168 AUTO processes promoted after two
T1 calls. Across 9,058 timed AUTO calls there were zero exits. Separate
recovery probes recorded 336 exits.

Each cell shows the median paired time ratio and its 95% interval.
Values below one favor AUTO. TYPED is the speed-3 SBCL control with
type declarations and NOTINLINE. The named-call benchmark measures
the benefit of guarded inlining against that explicit restriction.

| Kernel | Entry offset | AUTO/SPEC wall | AUTO/SPEC CPU | AUTO/TYPED wall |
|---|---:|---:|---:|---:|
| ARITHMETIC | 0 | 0.965 [0.954, 0.971] | 0.966 [0.956, 0.969] | 0.953 [0.947, 0.963] |
| ARITHMETIC | 16 | 0.947 [0.938, 1.069] | 0.948 [0.939, 1.052] | 0.965 [0.951, 0.991] |
| ARITHMETIC | 32 | 0.965 [0.957, 0.971] | 0.964 [0.961, 0.973] | 0.956 [0.945, 0.964] |
| ARITHMETIC | 48 | 0.963 [0.954, 0.965] | 0.963 [0.958, 0.966] | 0.953 [0.950, 0.957] |
| NAMED | 0 | 0.768 [0.764, 0.773] | 0.768 [0.763, 0.770] | 0.351 [0.347, 0.354] |
| NAMED | 16 | 0.788 [0.775, 0.794] | 0.790 [0.783, 0.793] | 0.366 [0.362, 0.368] |
| NAMED | 32 | 0.769 [0.767, 0.774] | 0.769 [0.767, 0.774] | 0.349 [0.344, 0.354] |
| NAMED | 48 | 0.774 [0.770, 0.781] | 0.773 [0.769, 0.779] | 0.351 [0.350, 0.358] |

ARITHMETIC retired 10 instructions per element in both compilers. On
NAMED, AUTO checks the binding on every iteration but shares the poll
and loop control across four iterations, retiring 13 instructions per
element versus 15 for SPEC. All placements beat the three SBCL controls
on these two kernels. Both intervals against SPEC cross one for
ARITHMETIC at offset 16, so the removal criterion remains unmet.

At that offset AUTO used fewer cycles per element in all 21 pairs
(AUTO/SPEC 0.970–0.974), yet lost seven pairs on CPU time. Dividing
cycles by CPU nanoseconds gives 2.28–2.76 cycles/ns for AUTO and
2.59–2.69 for SPEC. The effective clock rate varied enough to reverse
the ranking. The data do not establish why the rate varied. Keep all
samples and the original time criteria.

Reproduce the analysis with `python3 bench/parity.py bench/arithmetic/parity-255h.csv`.
The expected exit status is 1 for the inconclusive comparison.

To reproduce the aligned pilot from the repository root, run
`PYTHONPATH=bench python3 -c 'import adaptive as a; a.KERNELS=("ARITHMETIC",); a.run(a.Path("build/aligned.csv"), 2, 0)'`.
The complete gate still uses the default two kernels and 21 blocks.

## Grouping after inlining

The [NAMED pilot](inline-grouped-x64.csv) used the alignment pilot
command with NAMED as the only kernel. Passing the caller's completed
trip histogram to the flattened graph let the same grouping policy
select four iterations while retaining a callable check in every copy.
Across eight x86-64 AUTO processes the median fell to 13 instructions
and 1.492 cycles per element. Preview SPEC took 15 and 1.807. Median
wall times were 0.299 and 0.362 ns. Installed AUTO text grew from 821
to 1,886 bytes. Two blocks cannot pass the timing gate.

## Automatic loop register reuse

Use two profile bundles built with the same source and toolchain. Save
the baseline executable before rebuilding. Run from the repository root.

```sh
compiler/bootstrap/build-cold.sh --bundle --profile --preload tests/asdf/loop-worker.lisp
python3 tests/asdf/loop-worker.py
taskset -c 3 python3 bench/arithmetic/loop.py /path/to/baseline target/release/egcl
```

The benchmark trains ACCUMULATE-STEP with 20,000 iterations, waits for
background promotion, warms the installed code for 10 million iterations,
then times one REPL request with 1.25 billion iterations. It checks tier
2 before and after timing, the result 2,500,000,001 and the entry offset
and size from perf jitdump. CPU time uses Linux process ticks. Wall time
uses Python's monotonic clock. Startup and training are outside the timer.
Pass `sbcl` as the first argument for an undeclared SBCL control at speed
3, safety 1, debug 0. SBCL 2.6.10 emitted generic calls for comparison
and both additions. This loop isolates repeated arithmetic on runtime
inputs. It does not measure general application performance.

Against 9715c9b96 on Linux 7.3.4 x86-64, Core Ultra 7 255H, CPU 3,
powersave governor, the linked compiler's register preference removed
two moves per iteration. The sum remains in RDX across the backedge.
The overflow branch still restores the original sum before T1 resumes.
Installed text shrank from 668 to 662 bytes. For the second placement
only, both builds used `install_compilation_at_offset(&job, body, 16)`
in the saved application's publish function instead of the default
page-aligned installation. The measured low six address bits verified
each placement. Allocation and hardware counters were not collected.

| Entry mod 64 | Baseline median | Candidate median | Paired wall ratio (95% interval) |
| --- | ---: | ---: | ---: |
| [0](linked-ties-0.csv) | 270.51 ms | 265.37 ms | 0.9813 [0.9741, 0.9894] |
| [16](linked-ties-16.csv) | 270.92 ms | 265.55 ms | 0.9820 [0.9770, 0.9861] |

Each row uses 21 randomized fresh-process pairs and 10,000 bootstrap
resamples of the median paired ratio, seed 771. Both builds used the
release runtime and the same instrumented Lisp image sources.

## Linked arithmetic leaves

Use the profile bundles and machine setup from the preceding experiment.
The baseline is a643d0d19. For each measurement, the harness waits for
both SIGNAL-LOOP and UIOP's %SIGNAL-TO-EXIT-CODE to reach T2, warms the
loop, checks the result 38,400,000,007 and verifies both tiers again.

```sh
taskset -c 3 python3 bench/arithmetic/loop.py --signal /path/to/baseline target/release/egcl
```

Each timed request makes 300 million calls. The calling loop remains
326 bytes. In the callee, two unused slots were cleared on every entry.
T2 now clears the dead slot on the guard exit, after restoring the live
argument and constant. The callee shrank from 152 to 143 bytes. The CSV
reports the caller's size and entry offset. The placement experiment
shifted both functions using the same installation change as above.

| Entry mod 64 | Baseline median | Candidate median | Paired wall ratio (95% interval) |
| --- | ---: | ---: | ---: |
| [0](linked-leaf-0.csv) | 335.26 ms | 304.26 ms | 0.9097 [0.9042, 0.9195] |
| [16](linked-leaf-16.csv) | 341.53 ms | 317.21 ms | 0.9255 [0.9174, 0.9436] |

The 21 pairs per placement include outliers during other builds.
The ratios compare each pair before taking the median. These results
apply to this leaf-heavy workload. No allocation or hardware counters
were collected.

Three other experiments on the same baseline stayed out of the compiler.
Rotating ACCUMULATE-STEP gave a ratio of 1.0016 [0.9966, 1.0038].
Moving the poll callback outside the loop gave 1.0010 [0.9931, 1.0044].
Together they gave 0.9970 [0.9955, 0.9985] at the default placement,
too little evidence to change poll recovery layout. Forwarding the
SIGNAL-LOOP callee result from RAX after the required stack write gave
1.0083 [1.0003, 1.0233] and 1.0092 [0.9937, 1.0212] at offsets 0 and 16.

In [21 additional pairs](linked-leaf-sbcl.csv), using `--signal sbcl`
with the candidate as the second binary, SBCL 2.6.10 took 570.86 ms
and EGCL took 306.34 ms (paired ratio 0.5378 [0.5307, 0.5407]).
Both used the repository's ASDF 3.3.7 and undeclared loop source.
SBCL used speed 3, safety 1 and debug 0. Its disassembly calls generic
addition in %SIGNAL-TO-EXIT-CODE. The comparison includes the loop,
dispatch and callee together. Only the EGCL before/after pairs above
isolate the change in slot clearing.

### Incoming argument registers

Repeat the linked arithmetic leaf study above against 474228948 with
the same CPU, placement controls and 21 pairs per placement. Each
sample executes 300 million calls and returns 38400000007.

| Entry mod 64 | Baseline median | Candidate median | Paired wall ratio (95% interval) |
| --- | ---: | ---: | ---: |
| [0](linked-entry-0.csv) | 309.10 ms | 301.89 ms | 0.9851 [0.9717, 0.9984] |
| [16](linked-entry-16.csv) | 311.73 ms | 294.76 ms | 0.9443 [0.9338, 0.9510] |

In the promoted UIOP leaf, entry used to store RDI at -8(RBP) and
reload it into RBX. Replacing those instructions with a register move
alone gave ratios of 0.9994 [0.9827, 1.0030] and 0.9669 [0.9606, 0.9844].
With the allocation preference the test and add use RDI directly.
The leaf shrinks from 143 to 129 bytes including recovery. The CSV
code size measures the 326-byte caller, whose register choices also
change. These timings cover both functions together. Placement matters
and we did not collect hardware counters or allocation data.

In a [separate comparison](linked-entry-sbcl.csv) with the optimized
SBCL 2.6.10 configuration above, the median times were 572.17 ms for
SBCL and 309.57 ms for EGCL. The median of paired ratios was 0.5100
[0.4687, 0.5400]. This is the undeclared UIOP workload. The previous
EGCL version already beat SBCL here.

### Compact fixnum loads and poll layout

Repeat the linked UIOP study against 07f562779, with the same CPU 3,
ASDF 3.3.7, automatic promotion, 300 million calls per sample and 21
randomized pairs per row. Both functions have the indicated entry
offset. As above, the offset 16 test changes installation only, leaving
the compiler's assumed origin at zero. All results were 38400000007.

| Change | Entry mod 64 | Baseline ms | Candidate ms | Paired wall ratio (95% interval) |
| --- | ---: | ---: | ---: | ---: |
| [Compact only](linked-compact-0.csv) | 0 | 295.51 | 338.24 | 1.1447 [1.1417, 1.1531] |
| [Compact only](linked-compact-16.csv) | 16 | 291.05 | 307.64 | 1.0493 [1.0330, 1.0651] |
| [Compact and align poll](linked-poll-0.csv) | 0 | 299.21 | 297.75 | 0.9876 [0.9741, 1.0202] |
| [Compact and align poll](linked-poll-16.csv) | 16 | 293.33 | 297.28 | 1.0157 [0.9851, 1.0270] |

In %SIGNAL-TO-EXIT-CODE the tagged constant 128 becomes 256.
The load changes from ten bytes to five, shrinking the installed
leaf from 129 to 124 bytes, including recovery.

```asm
# Before
48 ba 00 01 00 00 00 00 00 00   movabs $0x100,%rdx
# After
ba 00 01 00 00 00               mov    $0x100,%edx
```

SIGNAL-LOOP also initializes the counter with a shorter move. With
the original one-byte padding limit, this moves the first eight-byte
poll compare from +128 to +122 and the caller shrinks from 326 to
320 bytes. At offset zero that compare straddles a cache line. At
offset 16 it fits, yet timing still regresses. The entire loop moved,
so this experiment cannot attribute the slowdown to one instruction.

Allowing seven bytes of padding at a poll header restores the original
loop position with six bytes of padding here. Both intervals now include
a tie. This is a code size win in the leaf with no established throughput
gain. No allocation or hardware counters were collected. To reproduce
the compact-only build, set the poll budget to 1 in x64-entry-layout.

The [T1 control](linked-poll-t1.csv) used the same profile bundles
at offset zero with `--signal --t1`. It omits background promotion
and checks both tiers before warmup and after timing. Baseline and
candidate took 987.85 and 1027.01 ms respectively, with a noisy paired
ratio of 1.0006 [0.9088, 1.1479]. These are steady-state samples after
the same 20,000 initial and 10 million untimed loop iterations. The
T1 and T2 rows are separate runs, not paired across tiers.

The [SBCL control](linked-poll-sbcl.csv) used `--signal sbcl` with
the final image at offset zero. SBCL 2.6.10 (speed 3, safety 1,
debug 0) took 684.40 ms versus 303.53 ms for EGCL, a paired ratio of
0.4445 [0.4016, 0.4823]. Both used undeclared source. SBCL times
varied substantially from the previous study. Use the paired EGCL
rows above to assess this change.

### Frameless offsets

The same undeclared UIOP loop and CPU 3 controls against 8d94b2e6d,
with 21 fresh-process pairs of 300 million calls at each placement,
returned 38400000007 throughout. The promoted caller remains 326 bytes.
The leaf grows from 124 to 149 bytes by keeping its full framed fallback.
On a fixnum hit it executes nine instructions instead of sixteen.

```asm
cmp  $1,%rcx
jne  framed
test $1,%dil
jne  framed
mov  %rdi,%rax
add  $0x100,%rax
jo   framed
clc
ret
```

| Entry mod 64 | Baseline ms | Candidate ms | Paired wall ratio (95% interval) |
| --- | ---: | ---: | ---: |
| [0](linked-return-0.csv) | 305.76 | 273.19 | 0.9022 [0.8817, 0.9297] |
| [16](linked-return-16.csv) | 294.60 | 268.53 | 0.9143 [0.9067, 0.9247] |

These timings include dispatch and the caller's loop. The [T1 control](linked-poll-t1.csv)
above exercises the unchanged T1 path. No allocation or hardware counters
were collected. The tradeoff favors frequent fixnum hits. A miss repeats
checks in the framed body.

In [21 more pairs](linked-return-sbcl.csv) at offset zero, optimized
SBCL 2.6.10 took 570.64 ms versus 271.88 ms for EGCL, a paired ratio
of 0.4743 [0.4713, 0.4785]. Both used the same undeclared ASDF 3.3.7
source and the SBCL settings from the preceding study.

### Local tail calls

[local.py](local.py) compares a recursive sum with a hand-written
TAGBODY loop using parallel assignment. Each driver calls its function
with 100 and adds the result to an accumulator. All sources are
undeclared. Compare 698c8fc9b with the shared LABELS conversion on the
same Linux x86-64 host and CPU 3 as the linked loop studies.

```lisp
(defun sum-down (n)
  (labels ((walk (i acc)
             (if (zerop i) acc (walk (1- i) (+ acc i)))))
    (walk n 0)))
```

Build a profile bundle at each revision. Save the resulting executable
as BEFORE or AFTER. The four definitions are compiled from source in
the REPL, so no benchmark definitions need preloading.

```sh
compiler/bootstrap/build-cold.sh --bundle --profile --preload tests/asdf/loop-worker.lisp
taskset -c 3 python3 bench/arithmetic/local.py BEFORE AFTER
taskset -c 3 python3 bench/arithmetic/local.py --t1 --iterations 500000 BEFORE AFTER
taskset -c 3 python3 bench/arithmetic/local.py sbcl AFTER
```

One process per build, eight untimed batches of 3,000 calls per
function, then 15 rounds with all four measurements shuffled in each.
Verify the tiers of both named functions and both drivers before and
after each measurement. The old local closure has no separate tier
assertion. Each T2 sample runs 1.6 million calls and returns 8080000000.
The T1 control runs 500,000 and returns 2525000000. Times include the
driver, any collection and one REPL round trip. The last column is the
median paired candidate/baseline ratio for SUM-DOWN with a bootstrap
95% interval. These intervals describe variation within a process.

| Comparison | Recursive before → after (ms) | Explicit loop before → after (ms) | Recursive ratio |
| --- | ---: | ---: | ---: |
| [T2 at 0](local-0.csv) | 2641.65 → 929.11 | 961.63 → 963.19 | 0.3523 [0.3400, 0.3549] |
| [T2 at 16](local-16.csv) | 2696.85 → 930.31 | 971.86 → 976.43 | 0.3488 [0.3387, 0.3621] |
| [T1 only](local-t1.csv) | 831.05 → 333.21 | 343.14 → 343.23 | 0.4021 [0.4012, 0.4044] |
| [SBCL → EGCL T2](local-sbcl.csv) | 254.26 → 927.42 | 254.08 → 964.45 | 3.6542 [3.6296, 3.6623] |

For the alternate placement change only the last argument of
`install_body` in `Arena::link_body` in runtime/src/code/helpers.rs
to `if baseline.is_some() { 16 } else { 0 }` in both builds. Confirm
the T2 addresses modulo 64 in separate JIT dumps. The default is zero.
The host also ran some builds and checks on other cores during sampling.

The outer T2 SUM-DOWN shrinks from 865 to 759 bytes and now jumps
back from +0x1dd to the poll at +0xa8. Promotion moves from function
entry heat to loop backedges. The old size excludes the separate local
function. The explicit loop remains 672 bytes. Both still issue named
calls in the loop. No allocation or hardware counters were collected.

Optimized SBCL 2.6.10 (speed 3, safety 1, debug 0) emits 115 bytes
for SUM-DOWN, with a backward JNE and generic arithmetic calls.
Converting the local call closes the gap with EGCL's explicit loop.
The gap between implementations remains.

### Checked unit steps and ZEROP in local loops

Using the same profile builds and driver above, compare against
2c0d40618 on Linux x86-64 (Core Ultra 7 255H, CPU 3). Both SUM-DOWN
and SUM-JUMP compute 5050 for input 100. Each row reports 15 shuffled
rounds after warmup, process wall medians in ms and the paired median
SUM-DOWN ratio with a 95% bootstrap interval. T2 promotion is automatic.
The T1 control disables promotion. SBCL 2.6.10-1.fc44 uses speed 3,
safety 1 and debug 0. EGCL uses its normal checked arithmetic. No unsafe
arithmetic declarations are used.

| Reference | EGCL | Offset | Calls (M) | Reference ms | EGCL ms | Ratio [95% interval] |
|---|---|---:|---:|---:|---:|---|
| Previous T2 | Unit steps only | 0 | 1.6 | 930.5 | 647.2 | 0.695 [0.695, 0.696] |
| Previous T1 | T1 | 0 | 1.6 | 1064.7 | 334.1 | 0.314 [0.313, 0.316] |
| Previous T2 | T2 | 0 | 3.2 | 1859.3 | 360.5 | 0.205 [0.193, 0.255] |
| Previous T2 | T2 | 16 | 3.2 | 1744.6 | 354.7 | 0.203 [0.191, 0.209] |
| SBCL | T2 | 0 | 3.2 | 506.8 | 354.6 | 0.701 [0.699, 0.703] |
| SBCL | T2 | 16 | 3.2 | 505.6 | 351.9 | 0.696 [0.693, 0.697] |
| Typed SBCL | Typed T2 | 0 | 8 | 243.4 | 895.8 | 3.676 [3.658, 3.741] |
| Typed SBCL | Typed T2 | 16 | 8 | 243.0 | 880.7 | 3.618 [3.603, 4.004] |

Use `--iterations 3200000` for ordinary T2, `--t1 --iterations 1600000`
for T1 and `--typed --iterations 8000000` for the typed comparison.
Shorter pilot samples fell below the driver's 200 ms floor. For the
shifted runs set the last argument of the helper install_body call in
runtime/src/code/helpers.rs to `if baseline.is_some() {16} else {0}`
in both builds. Jitdump confirmed T2 entries at 0 and 16 modulo 64.
The timings describe one kernel and include driver overhead. Some
runs overlapped builds pinned to other CPUs.

The old loop called ZEROP and 1- on each iteration. The new loop
checks the low tag bit and compares a fixnum with zero. For a nonzero
fixnum, the decrement subtracts tagged one (2) with SUB and JO.
ADD and JO accumulate the sum. The ordinary ZEROP call handles
non-fixnums. Arithmetic overflow and the poll still have cold calls.
The installed SUM-DOWN body grew from 759 to 990 bytes. SUM-JUMP grew
from 672 to 923 bytes and its untyped time relative to SBCL was 0.764
and 0.763 at the two placements.

The typed variant declares N and I in [0,100] and ACC in [0,5050].
Parameter declarations now survive LABELS conversion. Previously they
disabled the conversion. Both final EGCL loop bodies disassemble
identically with and without those declarations, including against the
ordinary runs recorded before the declaration fix. SBCL shrinks
SUM-DOWN from 115 to 59 bytes, replacing its two generic arithmetic
calls with LEA instructions and a range check. Propagating the bounds
in EGCL and removing redundant tag tests remain open.

### Branch directly on the fixnum tag

On top of f705f19e3, the positive SUM-DOWN iteration previously loaded
T, tested the tag, chose T or NIL and compared that value against the
NIL slot. The assigned x86-64 code now emits `test bl,1` and `jne`
to the generic predicate path. The Boolean is dead after the branch.
A bounded test, live predicate or intervening register shuffle keeps
the general sequence.

With the same setup and `--iterations 4000000`, SUM-DOWN shrank
from 990 to 957 bytes. T1 stayed at 1138 bytes. Across 15 paired
rounds, offset 0 went from 450.3 to 400.3 ms (median paired ratio
0.890, bootstrap 95% interval [0.793, 0.897]). At offset 16 the
medians were 447.4 and 393.3 ms (0.879 [0.801, 0.891]). SUM-JUMP
shrank from 923 to 890 bytes with ratios 0.893 and 0.902. All
four million sums returned a total of 20200000000 per sample.

### Branch directly on a failed interval test

On the Core Ultra 7 255H under x86-64 Linux, run
`taskset -c 3 python3 bench/arithmetic/local.py --typed --iterations 4000000 BEFORE AFTER`
with profile bundles and automatic T2. Both builds enforce the declared
integer intervals from #1179. Each sample returned 20200000000. Repeat
with both builds shifting the T2 installation by 16 bytes as above.

| T2 shift | SUM-DOWN median before → after | Paired ratio (95% bootstrap CI) | SUM-JUMP before → after |
|---|---|---|---|
| 0 | 636.3 → 534.2 ms | 0.8412 (0.8408–0.8424) | 676.3 → 542.9 ms |
| 16 | 666.2 → 530.2 ms | 0.7942 (0.7914–0.7963) | 661.0 → 534.1 ms |

The installed SUM-DOWN body shrank from 1453 to 1341 bytes. After the
tag test, `cmp rbx,0xc8` and `ja` reject values outside 0..100 directly.
Negative fixnums compare above the tagged upper bound as unsigned words.
All 15 pairs still perform checks in the loop. These timings measure
the cost of branching without constructing a Lisp Boolean.

### Carry checked intervals into T2 arithmetic (eg2-v0pt)

Repeat the checked run above against 2e53e8b1b. On the same x86-64
machine, the automatically promoted SUM-DOWN body shrank from 1341
to 993 bytes. The checks prove that subtracting one from 0..100
and adding 0..100 to 0..5050 fit in a fixnum. The loop now uses
`sub` and `add` without overflow branches. A sum of 5051 still
fails its declaration on the next iteration.

| T2 shift | SUM-DOWN median before → after | Paired ratio (95% bootstrap CI) | SUM-JUMP before → after |
|---|---|---|---|
| 0 | 535.0 → 407.0 ms | 0.7609 (0.7507–0.7631) | 537.2 → 406.6 ms |
| 16 | 574.5 → 531.4 ms | 0.8021 (0.7797–1.0718) | 530.0 → 420.1 ms |

The shifted interval includes parity. Other builds and tests overlapped
that run. Treat it as inconclusive.

Against SBCL at speed 3, safety 1, using `--typed --iterations 8000000`
and `sbcl` as the baseline, EGCL/SBCL paired SUM-DOWN ratios were
3.3228 (3.2995–3.5066) and 3.9100 (3.3017–4.0861) at 0 and 16 bytes.
The overflow checks are gone, but repeated declaration checks remain.

Without declarations the 957-byte SUM-DOWN disassembly was identical
before and after at both placements.
