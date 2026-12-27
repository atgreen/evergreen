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
interval and cannot pass the [removal gate](../../docs/developer/validation.md#preview-t2-retirement).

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
The analyzer runs objdump again at each recorded entry address, checks
the saved disassembly and loop address, and compares installed text
hashes across blocks. It keeps one disassembly per kernel, tier and
placement and one verified common profile per kernel. Keep the full
artifacts if the profiles or code vary. Omit `--archive` to recompute
the timing decision from a saved CSV alone.

The timing check requires 21 complete blocks. It resamples paired
per-element ratios within each placement using the early experiment's
10,000-draw median bootstrap. An upper bound above 1 for AUTO/SPEC
on either CPU or wall time keeps the preview. For AUTO versus default
SBCL the upper wall bound must be strictly below 1. SPEED and TYPED
provide context. A nonzero exit can indicate a valid run that missed
the timing thresholds. The [other retirement checks](../../docs/developer/validation.md#preview-t2-retirement)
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

## Automatic promotion after binding guard reuse

At `2dcc379b3` on Linux x86-64, Core Ultra 7 255H, CPU 3, powersave,
SBCL 2.6.10, run `python3 bench/adaptive.py build/paired.csv --cpu 3`.
Use the analyzer from `d3c21a6f` or later with
`python3 bench/parity.py build/paired.csv --archive build/paired.txt`
to retain disassembly for every placement. The [462 samples](parity-2dcc379b3.csv)
cover 21 randomized blocks. The [archive](parity-2dcc379b3.txt) contains
16 verified listings, text hashes and the two common T1 profiles.

All 168 AUTO processes promoted after two training calls. There were
zero steady exits across 15,676 timed AUTO calls and
336 expected exits in separate AUTO recovery probes.
Each cell gives the median paired ratio and 95% bootstrap interval.
Values below one favor AUTO. Cycles help explain timing variation.
Only wall and CPU time decide parity with SPEC.

| Kernel | Offset | AUTO/SPEC wall | AUTO/SPEC CPU | AUTO/SPEC cycles | AUTO/TYPED wall |
|---|---:|---:|---:|---:|---:|
| ARITHMETIC | 0 | 1.0033 [0.9981, 1.3905] | 0.9987 [0.9978, 1.3913] | 0.9996 [0.9994, 1.0000] | 0.9536 [0.9451, 0.9599] |
| ARITHMETIC | 16 | 0.9716 [0.9644, 0.9748] | 0.9720 [0.9680, 0.9737] | 0.9721 [0.9719, 0.9724] | 0.9539 [0.9509, 0.9556] |
| ARITHMETIC | 32 | 0.9968 [0.9831, 1.0647] | 0.9970 [0.9811, 1.0631] | 0.9988 [0.9986, 0.9991] | 0.9575 [0.9456, 1.0247] |
| ARITHMETIC | 48 | 1.0011 [0.9873, 1.0150] | 0.9992 [0.9892, 1.0016] | 0.9998 [0.9994, 1.0000] | 0.9546 [0.9459, 0.9570] |
| NAMED | 0 | 0.6396 [0.6373, 0.6415] | 0.6390 [0.6372, 0.6398] | 0.6387 [0.6360, 0.6390] | 0.2833 [0.2806, 0.2852] |
| NAMED | 16 | 0.6312 [0.6303, 0.6337] | 0.6322 [0.6305, 0.6342] | 0.6325 [0.6310, 0.6329] | 0.2825 [0.2805, 0.2837] |
| NAMED | 32 | 0.6610 [0.6343, 0.6645] | 0.6618 [0.6346, 0.6664] | 0.6602 [0.6562, 0.6622] | 0.2941 [0.2922, 0.2962] |
| NAMED | 48 | 0.6392 [0.6338, 0.6409] | 0.6386 [0.6368, 0.6403] | 0.6390 [0.6372, 0.6405] | 0.2827 [0.2817, 0.2860] |

NAMED passes at every placement. Its four-element AUTO group checks
the binding at the first element and again at the scalar tail entry.
It retires 11.5 instructions per element against SPEC's 15. ARITHMETIC
retires 10 in both tiers. Only offset 16 passes both timing bounds for
ARITHMETIC. At offset zero the median cycle ratio is close to one,
but effective cycles per CPU nanosecond range from 2.29 to 4.77 for
AUTO and 4.65 to 4.76 for SPEC. The measurements leave the cause of
the frequency variation unresolved.

All placements beat default and speed-3 SBCL on wall time. The typed
SBCL comparison is inconclusive for ARITHMETIC at offset 32. TYPED
uses NOTINLINE for NAMED. Keep all samples and retain SPEC. Running
`python3 bench/parity.py bench/arithmetic/parity-2dcc379b3.csv`
returns 1 because the timing criteria remain unmet.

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

### Checked loop branches on x86-64 (eg2-foa4, eg2-00p0, eg2-js21)

The checked SUM-DOWN loop used to test the index tag again before
ZEROP, load a zero into a register for comparison, and jump over two
error paths on each trip. Reusing the interval proof removed the
second tag check (993 to 983 bytes). Its timing alone was inconclusive
at offset zero, paired ratio 0.9217 (95% interval 0.7810–1.0252).

The next change folds an adjacent dead zero into a full-width
`test rbx,rbx` (978 bytes). The final change moves terminal error
blocks after the normal return (956 bytes). The tag and bounds
checks still branch to the same failure code. A valid iteration
falls through to the next check.

Run the pinned `local.py --typed --iterations 4000000` comparison
above for each adjacent pair of builds. Each row uses 15 pairs on
CPU 3 of the Core Ultra 7 255H. Jitdump confirmed both offsets.

| Change | T2 shift | SUM-DOWN median before → after | Paired ratio (95% bootstrap CI) | SUM-JUMP median before → after |
|---|---|---|---|---|
| Compare with zero | 0 | 377.5 → 365.8 ms | 0.9648 (0.9640–0.9712) | 412.0 → 404.7 ms |
| Compare with zero | 16 | 371.3 → 366.3 ms | 0.9882 (0.9846–0.9906) | 405.9 → 403.2 ms |
| Move failure blocks | 0 | 366.2 → 331.0 ms | 0.9043 (0.9018–0.9062) | 404.0 → 349.7 ms |
| Move failure blocks | 16 | 366.3 → 323.9 ms | 0.8867 (0.8824–0.8906) | 402.3 → 345.5 ms |

For a direct comparison at offset zero, use `--typed --iterations 8000000`
with SBCL (speed 3, safety 1) as the baseline and the final build as
candidate. SUM-DOWN medians were 242.9 ms for SBCL and 674.9 ms for
EGCL, paired ratio 2.7748 (2.7659–2.7967). The remaining difference
includes checks on each trip and the cost of the driver.

### Countdown range proof (eg2-9n3l)

The zero exit narrows the checked index from 0..100 to 1..100 on
the continuing edge. Subtracting one yields 0..99. Only the initial
index now needs checking. The accumulator still needs its own check
because its next value could exceed 5050. The checked SUM-DOWN body
shrank from 956 to 926 bytes. The worker test checks the installed
code and exercises invalid arguments after automatic promotion.

The same 15-pair, four-million-call comparison on CPU 3 produced:

| T2 shift | Typed SUM-DOWN before → after | Paired ratio (95% bootstrap CI) | Typed SUM-JUMP before → after |
|---|---|---|---|
| 0 | 326.0 → 314.0 ms | 0.9609 (0.9546–0.9642) | 346.7 → 331.9 ms |
| 16 | 325.7 → 295.2 ms | 0.9092 (0.9068–0.9123) | 349.0 → 322.0 ms |

At offset zero with eight million calls, typed SBCL at speed 3,
safety 1 took 243.7 ms versus 610.6 ms for EGCL on SUM-DOWN,
paired ratio 2.4943 (2.4804–2.5144). These runs precede the extra
widening thresholds for constant limits. The latter produced
identical checked SUM-DOWN disassembly at offset zero.

Untyped SUM-DOWN fell from 952 to 945 bytes. The frame lost one
initialization store. The loop kept the same instruction sequence,
but its tag-test branch moved from 0x105 to 0xfe. The first offset-zero
timing ratio was 1.0383 (1.0026–1.0884). A repeat gave 1.0176
(0.9971–1.0276), and offset 16 gave 0.9953 (0.9917–0.9984).
Some controls overlapped builds. The timing effect varies with
placement and does not establish a general speedup for untyped code.

### Equality against a runtime limit (eg2-9n3l)

```lisp
(defun walk-limit (n)
  (declare (type (integer 0 100) n))
  (let ((i 0))
    (tagbody
     again
       (if (eq i n) (return-from walk-limit i))
       (setq i (+ i 1))
       (go again))))
```

The input check bounds N. Every trip tests equality before stepping
by one, so I is in 0..99 at the addition. Automatic x86-64 T2 went
from 686 to 526 bytes. The increment became `add rdx, 2` (tagged one),
dropping the tag test and overflow branch. The live worker test checks
0, 71, 100 and a type error at 101. The proof is disabled for OSR
imports because they can bypass the initial value.

For a timing probe, substitute this body for SUM-DOWN in local.py,
run only that kernel, and change the driver's expected multiplier
from 5050 to 100. Compare the builds immediately before and after
the runtime-limit proof on CPU 3 with 15 randomized pairs of eight
million calls each. The first paired median wall ratio was 0.8418
(95% bootstrap interval 0.8339–1.0094), overlapping a self-host build.
A repeat after the rebuild gave 0.8552 (0.8440–0.8624). This measures
one small loop at the default code placement, with no SBCL comparison.

### Walking to an array length (eg2-9n3l, eg2-cvav)

```sh
taskset -c 3 python3 bench/arithmetic/local.py --walk-array --iterations 8000000 sbcl target/release/egcl
```

WALK-ARRAY uses the same equality exit with N bound once to the
length of a declared simple double-float vector. It measures loop
control only. No element is loaded. Each driver call allocates one
100-element vector and checks the total across all traversals.

On x86-64, the size bound and tracking copies through LET reduced
the automatically installed body from 727 to 567 bytes. The loop
uses `add rdx, 2` without a tag test or overflow branch. The live
worker test also exercises lengths 0, 1 and 513. Generic LENGTH
can include a list walk whose count still lacks this proof.

On a heavily loaded machine, the 567-byte build took 0.8037 times
the previous build's wall time (15 paired samples, bootstrap 95%
interval 0.6664–1.0344). Versus SBCL at speed 3, safety 1 the
ratio was 0.6786 (0.5485–0.8062). Treat these as exploratory.
Eliminating the discarded IF result subsequently removed the NIL
load and frame store, leaving 533 bytes. The ratios above predate
that change.

### Keeping the counter in one register (eg2-cvav, eg2-nvr6)

The REPL helper compiler now requests the register preferences already
used by linked T2. A lexical right operand of EQ no longer forces a
snapshot of its left operand. A right operand that can mutate the left
one still requires that snapshot. The x64 layout pass moves a terminal
loop return after the body. WALK-ARRAY shrank from 533 to 506 bytes.
Following a continuing iteration in the installed code gives

```asm
poll:
    cmpb $0,0x157(%r15)
    je   test_limit
    # Slow poll saves registers, calls the runtime and restores roots.
test_limit:
    cmp  %rbx,%rdx
    je   exit
    add  $2,%rdx
    jmp  poll
```

The following commands use background promotion, a fresh driver in each
process, and 15 randomized pairs. Both the driver and kernel must reach
T2. On Linux, --cpu records the child process clock for all threads as
well as elapsed time. Each sample must exceed 200 ms on both clocks.

```sh
taskset -c 3 python3 bench/arithmetic/local.py --cpu --walk-array --iterations 8000000 BEFORE AFTER
taskset -c 3 python3 bench/arithmetic/local.py --cpu --walk-array --iterations 8000000 sbcl AFTER
taskset -c 3 python3 bench/arithmetic/local.py --cpu --walk-array --typed --iterations 8000000 sbcl AFTER
```

Paired median AFTER / baseline, with 95% bootstrap intervals on a busy
x86-64 Linux host. SBCL 2.6.10 used speed 3, safety 1 and debug 0.

| Baseline | CPU | Elapsed |
|---|---|---|
| EGCL 533-byte body | 0.9182 [0.9154, 0.9207] | 0.9120 [0.8860, 1.0667] |
| SBCL, declared array only | 0.5599 [0.5497, 0.5682] | 0.5650 [0.4781, 0.7103] |
| SBCL, array and FIXNUM index, before eg2-d9ly | 1.9627 [1.9563, 1.9669] | 1.9528 [1.6557, 2.0555] |
| SBCL, array and FIXNUM index, after eg2-d9ly | 1.7873 [1.7859, 1.7901] | 1.8096 [1.4807, 1.9224] |

SBCL calls GENERIC-+ in the first array-only version. Adding
`(declare (type fixnum i))` after the LET changes its loop to ADD,
JO, CMP, JNE. With safety 0, SBCL also drops JO (assembly inspection
only). T2 infers the index range without the index declaration. Its
unit step from zero must reach the invariant length before the addition
could overflow. A step of two can miss an odd length, invalidating the
proof. With an explicit FIXNUM index, the declaration failure path
loads a symbol instead of a compound type literal. Moving that terminal
block out of line removes a second jump from the continuing path.
The 687-byte typed body has the same six hot instructions as the
inferred loop, including the safepoint. These results cover loop
control on one machine, not array element access or overall performance.

### Fall-through x86-64 polls (eg2-a00g)

Using the typed WALK-ARRAY command above, compare identical inputs and
drivers with the poll helper inline or placed after the main body.
Both perform 101 request checks per call, including the terminating
test. The new code adds a five-byte jump to the slow path and grows
from 687 to 692 bytes. The continuing path now takes one branch per
trip instead of two.

```asm
poll:
    cmpb $0,0x157(%r15)
    jne  slow_poll
    cmp  %rsi,%rbx
    je   exit
    add  $2,%rbx
    jmp  poll
```

For the placement control, build both variants with promoted helper
bodies installed 16 bytes into the page in Window's helper installer.
Jitdump confirmed both entry offsets and body sizes. Same CPU and
sample protocol as above. Ratios are outlined / baseline.

| Baseline | CPU | Elapsed |
|---|---|---|
| Inline poll at offset 0 | 0.9679 [0.9648, 0.9687] | 0.9679 [0.9644, 0.9694] |
| Inline poll at offset 16 | 0.9631 [0.9621, 0.9649] | 0.9628 [0.9619, 0.9649] |
| SBCL, FIXNUM index, EGCL offset 0 | 1.7335 [1.7295, 1.7415] | 1.7289 [1.7258, 1.7317] |

The remaining difference includes the driver and both calling conventions.
The measurement does not attribute all of it to polling.

### Rotated equality exit (eg2-thgk)

The x64 layout pass uses the single latch and outlined terminal exit
to place the step before the poll. A one-time entry jump preserves
the zero-trip check. The original exit still runs its assigned moves.
The five instructions from step through JNE replace the six-instruction
continuing path. The complete typed body grows from 692 to 697 bytes.

```asm
    jmp  poll
step:
    add  $2,%rbx
poll:
    cmpb $0,0x157(%r15)
    jne  slow_poll
    cmp  %rsi,%rbx
    jne  step
    jmp  exit_stub
```

Same 15-pair, eight-million-call protocol and FIXNUM index as above.
Run with --t1 on both binaries for the unpromoted control.

| Baseline | CPU | Elapsed |
|---|---|---|
| Previous T2, offset 0 | 0.9762 [0.8583, 0.9847] | 0.9757 [0.8575, 0.9845] |
| Previous T2, offset 16 | 0.9399 [0.9382, 0.9433] | 0.9400 [0.9378, 0.9440] |
| Previous T1 vs current T1, offset 0 | 0.9881 [0.9839, 0.9909] | 0.9876 [0.9836, 0.9925] |
| SBCL, offset 0 for EGCL | 1.6812 [1.6733, 1.6823] | 1.6777 [1.6696, 1.6809] |

The T1 control moved about 1% despite unchanged T1 loop generation.
The speedup depends on placement. This remains a loop-control probe.

### Inferred DOTIMES index on x86-64

Run local.py with --dotimes --cpu. Only the array type is declared.

```lisp
(defun walk-array (a)
  (declare (type (simple-array double-float (*)) a))
  (dotimes (i (length a) i)))
```

Each call counts to 100 without reading the elements. T2 uses the
successful length result and the induction proof to omit both repeated
tag checks. Compiling the discarded body for effect removes the NIL
store. Installed code shrank from 449 to 398 bytes. The loop now runs
CMPB/JNE (safepoint), CMP/JGE, ADD, JMP. Optimized SBCL uses ADD, CMP, JL.

15 paired samples pinned to CPU 3. Ratios are candidate time divided by
baseline time with 95% intervals. The T1 control is inconclusive.

| Baseline | Calls per sample | CPU | Elapsed |
|---|---:|---|---|
| Previous T2, offset 0 | 8M | 0.8014 [0.7971, 0.8040] | 0.8013 [0.7982, 0.8033] |
| Previous T2, offset 16 | 8M | 0.8036 [0.8012, 0.8136] | 0.8037 [0.7992, 0.8134] |
| Previous T1 vs current T1 | 4M | 0.9559 [0.9137, 1.1221] | 0.9552 [0.9134, 1.0996] |
| Optimized SBCL vs automatic T2 | 12M | 2.5060 [2.4863, 2.5108] | 2.5026 [2.4793, 2.5230] |

### Rotated DOTIMES on assigned x86-64

Repeat the protocol above with --dotimes or --sum-index. The latter
replaces the loop with the following, still declaring only the array.

```lisp
(let ((s 0))
  (dotimes (i (length a) s) (incf s i)))
```

Each call sums 0 through 99 and returns 4950. The driver checks the
aggregate after each sample. Both the driver and kernel promote
automatically. SBCL uses speed 3, safety 1, debug 0. No accumulator
declaration is supplied to either compiler. SBCL calls GENERIC-+.
EGCL tests the accumulator tag and uses ADD with an overflow branch.
The initial jump skips the body once. The hot counting path becomes
ADD, CMPB, JNE, CMP, JL. Keeping the exit shuffle behind an additional
cold jump costs five bytes (398 to 403 counting, 575 to 580 summing).

15 pairs, 8M calls per sample against the previous T2, 12M against
SBCL, 4M for the T1 control. Placement is the EGCL entry offset.
Ratios below one favor the candidate.

| Loop | Baseline | Offset | CPU | Elapsed |
|---|---|---:|---|---|
| Count | Previous T2 | 0 | 0.9619 [0.9526, 0.9692] | 0.9626 [0.9287, 0.9685] |
| Count | Previous T2 | 16 | 0.9616 [0.9506, 0.9697] | 0.9597 [0.9403, 0.9692] |
| Count | SBCL | 0 | 2.4452 [2.4276, 2.4612] | 2.4442 [2.4161, 2.4607] |
| Sum | Previous T2 | 0 | 0.9565 [0.9555, 0.9599] | 0.9566 [0.9550, 0.9586] |
| Sum | Previous T2 | 16 | 0.9601 [0.8632, 0.9790] | 0.9597 [0.8629, 0.9785] |
| Sum | SBCL | 0 | 0.8957 [0.8927, 0.8990] | 0.8960 [0.8920, 0.8991] |
| Sum | SBCL | 16 | 0.9031 [0.8658, 0.9895] | 0.9032 [0.8516, 0.9723] |
| Sum | Previous T1 vs current T1 | 0 | 1.0079 [0.9995, 1.0551] | 1.0080 [0.9987, 1.1368] |

Intel Core Ultra 7 255H, Linux CPU 3, SBCL 2.6.10-1.fc44. The T1
control is inconclusive. The result against SBCL applies to this
arithmetic workload with an inferred accumulator. It neither measures
array access nor establishes an advantage with a declared fixnum sum.

### Short backward jumps in rotated T2 loops

Same 15-pair, 8M-call protocol as above against the rotated T2 with
six-byte branches. The installed counting function fell from 403 to
399 bytes at both offsets. The JL at 0xf1 now encodes as 7c e9 and
targets 0xdc. This also removes a local fixup. Both versions execute
the same instructions and retain the same poll.

| Loop | Offset | CPU | Elapsed |
|---|---:|---|---|
| Count | 0 | 1.0064 [0.9952, 1.0093] | 1.0055 [1.0025, 1.0086] |
| Count | 16 | 1.0152 [0.9954, 1.0183] | 1.0154 [0.9960, 1.3230] |
| Sum | 0 | 0.9948 [0.9892, 0.9959] | 0.9952 [0.9898, 0.9969] |
| Sum | 16 | 0.9917 [0.9864, 0.9973] | 0.9936 [0.9857, 0.9980] |

Counting CPU intervals include parity. Elapsed counting time regressed
slightly at offset zero. Summation improved by under one percent.
The reliable benefit here is smaller generated code.

### Joining undeclared LENGTH paths

Run local.py with --generic-length vector or --generic-length list and
--cpu. The input is a length-100 double vector or a 100-element list,
allocated once per driver call. No declarations are supplied.

```lisp
(defun walk-array (a)
  (dotimes (i (length a) i)))
```

The list version walks the list and then counts up to its length.
The vector version reads the logical length and counts up to it.
The previous T2 checked the list counter tag on every CDR and the
length tag on every DOTIMES trip. The new automatic helper retains
JO on the list increment. Both paths now feed a known nonnegative
fixnum to the loop. Installed size fell from 736 to 697 bytes,
including the new Lisp condition path for an improper tail.

15 paired samples pinned to CPU 3, same host and SBCL options as above.
Vectors use 6M calls against previous T2 and 12M against SBCL. Lists use
2M calls. Ratios compare the new automatic T2 to each baseline.

| Input | Baseline | Offset | CPU | Elapsed |
|---|---|---:|---|---|
| Vector | Previous T2 | 0 | 0.8998 [0.8922, 0.9034] | 0.8998 [0.8905, 0.9049] |
| Vector | Previous T2 | 16 | 0.8929 [0.8594, 1.0780] | 0.8934 [0.8584, 1.0772] |
| Vector | SBCL | 0 | 2.4196 [2.4090, 2.4287] | 2.4134 [2.4085, 2.4252] |
| List | Previous T2 | 0 | 0.9443 [0.9408, 0.9458] | 0.9446 [0.9391, 0.9465] |
| List | Previous T2 | 16 | 0.9743 [0.9723, 0.9791] | 0.9740 [0.9730, 0.9803] |
| List | SBCL | 0 | 1.2916 [1.2108, 1.2961] | 1.2901 [1.2059, 1.3440] |

The shifted vector interval crosses parity. The list improvement holds
at both placements. Optimized SBCL wins both workloads.

A subsequent refinement preserves the lower endpoint of the checked
increment during widening. Comparing the installed default bodies
showed only relocated addresses (two RIP-relative loads and the T1
resume jump) changed. The T1-only control against this final build
used 3.2M vector calls and 1.6M list calls. Vector CPU ratio was
1.0017 [0.9770, 1.0074], list 0.9841 [0.9730, 0.9865]. The CDR
condition link also changes T1 code, so the whole speedup cannot be
attributed to the T2 counter guard alone.

### SVREF with an inferred index

Use local.py --sum-vector --cpu --iterations 3500000 with the same
CPU affinity, SBCL flags and 15-pair protocol. Each driver builds
a simple vector containing integers -40 through 59. Each traversal
reads all 100 elements. A sample must return 3,325,000,000.

```lisp
(defun walk-array (a)
  (let ((s 0))
    (dotimes (i (length a) s)
      (incf s (svref a i)))))
```

The automatic x86-64 T2 body shrank from 1133 to 1108 bytes. The
assigned load falls through on a simple-vector layout, consumes the
index tag proof and writes the assigned register directly. It retains
the unsigned bounds check. Installed sizes include alignment padding.
SBCL checks the vector type each trip, omits the bounds comparison
and calls generic addition. EGCL still takes longer on this workload.

| Baseline | Offset | CPU ratio | Elapsed ratio |
|---|---:|---|---|
| Previous T2 | 0 | 0.8563 [0.8523, 0.8584] | 0.8562 [0.8515, 0.8592] |
| Previous T2 | 16 | 0.8862 [0.7142, 0.8898] | 0.8856 [0.7143, 0.8899] |
| SBCL | 0 | 1.2830 [1.2562, 1.2947] | 1.2808 [1.2676, 1.2943] |
| Previous T1 vs current T1 | 0 | 1.0087 [0.9810, 1.1472] | 1.0090 [0.9802, 1.1478] |

The T1 interval crosses parity. The shifted baseline predates the
counter lower-bound refinement. The combined change in code layout
and instruction selection prevents attributing the gain to a single
removed check.

### SVREF bounded by the same vector's length

Repeat --sum-vector --cpu with --iterations 4000000. Each of the
15 paired samples must return 3,800,000,000. At both offsets the
promoted body shrank from 1108 to 1095 bytes. The former inner loop
copied RSI into R11, compared it against the length and jumped to the
error path on an unsigned out-of-range result. After the layout check
the load now uses RSI directly.

```asm
cmpl $0x3,-0x7(%rax)
jne  bad_owner
mov  0x9(%rax,%rsi,4),%rdx
```

| Baseline | Offset | CPU ratio | Elapsed ratio |
|---|---:|---|---|
| Previous T2 | 0 | 0.9154 [0.9102, 0.9188] | 0.9151 [0.9140, 0.9193] |
| Previous T2 | 16 | 0.9132 [0.9101, 0.9143] | 0.9123 [0.9106, 0.9130] |
| SBCL | 0 | 1.1882 [1.1815, 1.1945] | 1.1867 [1.1241, 1.1923] |
| Previous T1 vs current T1 | 0 | 1.0109 [1.0031, 1.0279] | 1.0113 [1.0033, 1.0274] |

The unchanged T1 path measured about 1% slower. Interpret small effects
with care. Both automatic T2 placements improved, and optimized SBCL
still wins this sum.

### Simple-vector guard at entry

Repeat --sum-vector --cpu --iterations 5000000 with 15 pairs on CPU 3.
Each sample sums 500 million elements and must return 4,750,000,000.
The kernel and driver both promote automatically. The new helper
checks the argument tag and layout once on entry. This removes the
per-element tag mask and both layout branches. Installed size changed
from 1095 to 1096 bytes. The start of the hot body now reads

```asm
mov  %r8,%rdx
mov  0x9(%rdx,%rsi,4),%rdx
```

The accumulator and element still have tag tests, and the ADD retains
its overflow branch. The loop still polls every trip. A miss at the
entry guard resumes T1 before any effects.

| Baseline | Offset | CPU ratio | Elapsed ratio |
|---|---:|---|---|
| Previous T2 | 0 | 0.8491 [0.8441, 0.8516] | 0.8494 [0.8465, 0.8519] |
| Previous T2 | 16 | 0.8577 [0.8552, 0.8605] | 0.8583 [0.8518, 0.8612] |
| SBCL | 0 | 0.9937 [0.9656, 1.0079] | 0.9932 [0.9635, 1.0045] |
| SBCL | 16 | 1.0110 [1.0067, 1.0234] | 1.0086 [1.0065, 1.0231] |
| Previous T1 vs current T1 | 0 | 0.9685 [0.8136, 1.0508] | 0.9683 [0.8131, 1.0164] |

Both T2 placements improved. The SBCL interval includes parity at
offset zero and favors SBCL at offset 16. The unpromoted control is
inconclusive. A subsequent restriction on rotation for unrelated
entry checks left the default kernel unchanged except for relocations.

### Sampling the vector element instead of the loop index

Repeat the preceding experiment with the same inputs and optimized
SBCL (speed 3, safety 1, debug 0). No operand declarations. The
previous T2 already hoisted the vector layout check. With T1 samples
from the addition, the installed body shrinks from 1096 to 972 bytes.
After the vector load the hot path contains

```asm
test $0x1,%dl
jne  element_miss
add  %rdx,%rbx
jo   overflow
add  $0x2,%rsi
```

The final ADD increments the tagged index. Only the element needs a
tag test. Both exits reconstruct the inputs for T1. Ratios below are
candidate time divided by baseline time with 95% intervals.

| Baseline | Offset | CPU ratio | Elapsed ratio |
|---|---:|---|---|
| Previous T2 | 0 | 0.9409 [0.9370, 0.9419] | 0.9401 [0.9367, 0.9431] |
| Previous T2 | 16 | 0.9305 [0.9279, 1.0069] | 0.9302 [0.9284, 0.9331] |
| SBCL | 0 | 0.9694 [0.9612, 0.9727] | 0.9690 [0.9603, 0.9753] |
| SBCL | 16 | 0.9341 [0.8924, 0.9390] | 0.9327 [0.9230, 0.9375] |
| Previous T1 vs current T1 | 0 | 1.1511 [1.0228, 1.2663] | 1.1516 [1.0223, 1.2671] |

Both placements beat SBCL here. The shifted CPU comparison with
previous T2 includes parity. T1 alone regressed. Sampling all arithmetic
in these loops cost 1.3606 [1.1232, 1.5151] CPU relative to previous
T1. Restricting samples to direct SVREF consumers reduced the point
estimate but still incurs overhead (eg2-imux).

### Bounded helper sampling (eg2-imux)

Same --sum-vector --cpu --iterations 5000000 protocol, 15 pairs on
CPU 3, default placement. For live definitions with no background
worker the compiler now emits only the original heat probes. With a
worker, each sampled operation stops updating after 16384 visits in
the current epoch. The promoted body remains 972 bytes.

| Candidate and baseline | CPU ratio | Elapsed ratio |
|---|---|---|
| Bounded T1 vs continuous T1, probes enabled | 0.9063 [0.8534, 0.9927] | 0.9056 [0.8533, 0.9948] |
| Bounded T1 vs heat only, probes enabled | 1.1190 [1.0552, 1.2567] | 1.1184 [1.0298, 1.2588] |
| Final live T1 vs original heat only | 0.9991 [0.9894, 1.0076] | 0.9990 [0.9896, 1.0071] |
| Final auto vs continuous auto | 1.0061 [0.9942, 1.0127] | 1.0052 [0.9939, 1.0102] |
| Final auto vs optimized SBCL | 0.9730 [0.9391, 0.9771] | 0.9717 [0.9372, 0.9781] |

The first two rows use an intermediate build that always emits the
bounded probes, with promotion disabled. This isolates the probe
cost, including the remaining comparison and branch. Live T1 and
automatic T2 are both consistent with their respective controls.
The final comparison covers warmed execution, excluding startup,
compilation and promotion latency. Files always include probes for
eligible loops. The live T1 result does not measure FASL execution.

### Forward the vector register (eg2-c2mb)

The temporary used by SVREF dies at the read. Its recovery home still
exists in the assignment. With the entry guard and bounds proof the
load cannot exit, so x86-64 can use the original vector directly. Skip
this shortcut for forced exits, split shuffles between the operations,
a spilled base or a later use of the temporary.

```asm
; before
mov %r8,%rdx
mov 0x9(%rdx,%rsi,4),%rdx
; after
mov 0x9(%r8,%rsi,4),%rdx
```

Both installed placements shrank from 972 to 969 bytes. The positive
fixnum iteration now executes ten instructions, including the poll,
element tag test and overflow check. No extra spill or call.

Repeat --sum-vector --cpu --iterations 5000000, 15 pairs pinned to CPU
3. Both EGCL functions promoted automatically except in the --t1
control. SBCL 2.6.10-1.fc44 used speed 3, safety 1 and debug 0. Neither
source declares operand types. Ratios exclude warmup.

| Baseline | Offset | CPU ratio | Elapsed ratio |
|---|---:|---|---|
| Previous T2 | 0 | 0.9882 [0.9811, 1.0025] | 0.9872 [0.9815, 1.0008] |
| Previous T2 | 16 | 0.9670 [0.9576, 1.0089] | 0.9661 [0.9590, 1.0096] |
| SBCL | 0 | 0.9319 [0.9199, 0.9382] | 0.9299 [0.9152, 0.9353] |
| SBCL | 16 | 0.8982 [0.8804, 0.9061] | 0.8963 [0.8797, 0.9089] |
| Previous T1 vs current T1 | 0 | 0.9981 [0.9783, 1.1014] | 0.9982 [0.9858, 1.1023] |

The two comparisons with previous T2 include parity. This demonstrates
a smaller loop, with no conclusive change in time from forwarding alone.
Both comparisons with SBCL favor EGCL on this particular input.

### Worker helper backoff (eg2-or1f)

After promotion on integer input, call the same function on
`#(1 2.5 4)` in batches of 1, 32, 256 and 16 calls. Before the change
the event recorder reported 1, 32, 256 and 16 deoptimizations. With
the eight-miss budget it reported 1, 7, 0 and 0. Each batch still
returned 7.5. The loop-worker regression also saves a function object
across redefinition and counts its visible effects across 304 calls.

Repeat the preceding 15-pair steady-state comparison with integer
inputs. The three cold notifications add 72 bytes (969 to 1041).
The successful iteration remains ten instructions. Timing builds used
the new service before bumping the primitive version. The final
version 55 build produced identical installed bytes at offset zero.

| Baseline | Offset | CPU ratio | Elapsed ratio |
|---|---:|---|---|
| Previous T2 | 0 | 0.9568 [0.9470, 0.9746] | 0.9562 [0.9548, 0.9620] |
| Previous T2 | 16 | 1.0009 [0.9988, 1.0135] | 1.0017 [0.9990, 1.0138] |
| SBCL | 0 | 0.8884 [0.8842, 0.8971] | 0.8874 [0.8829, 0.8984] |
| SBCL | 16 | 0.9009 [0.8970, 0.9252] | 0.9001 [0.8947, 0.9245] |

The default-placement difference against previous T2 does not
reproduce at offset 16. The result to rely on is bounded fallback
after an input change. The time ratios cover only the steady integer
case and do not measure switching costs.

For a separate mixed-input check keep WALK-ARRAY above and replace the
driver with the following. It returns the last result instead of
performing additional arithmetic on floats.

```lisp
(defun many-walk-array (n v)
  (let ((r 0))
    (dotimes (i n r)
      (setq r (walk-array v)))))
```

Use the profiled REPL with EGCL_AUTO_T2=background. Call the driver
with 20000 and #(1 2 4) until both functions are T2. Check 7 on each
call. Switch to 32 and #(1 2.5 4), checking 7.5. Keep that vector
for 15 paired process-CPU samples pinned to CPU 3, two million calls
per sample. Randomize order with Python Random(123). Check 7.5 and
both function tiers around each sample. The earlier build stayed at
T2/T2. The new build ran WALK-ARRAY in T1 with the driver still in T2.
The median paired CPU ratio was 0.9750 [0.9513, 0.9850] with 10000
bootstrap resamples. The shortest sample took 353 ms rounded.
A preliminary one-million-call run dropped below 200 ms and was
excluded. The long run measures the phase after switching. The event
test above separately checks the transition itself.

### Recovering T2 after an input change (eg2-7mgq, eg2-qcxm)

Use the same two undeclared functions as in the mixed-input check.
The driver returns the last sum. Warm on #(1 2 4) until both functions
reach T2. Check for demotion after 32 calls on mixed inputs, then wait
for a generic retry with fresh T1 heat. Before and after every measured
sample check the driver is T2 and the reduction is at its expected tier.
Short uses #(1 2.5 4), long uses 99 ones followed by 2.5. The required
answers are 7.5 and 101.5 respectively. SBCL uses the same source with
speed 3, safety 1, debug 0 (2.6.10-1.fc44).

```sh
taskset -c 3 python3 bench/arithmetic/local.py sbcl "$candidate" --mixed-vector long --cpu --iterations 4000000
taskset -c 3 python3 bench/arithmetic/local.py sbcl "$candidate" --mixed-vector short --cpu --iterations 32000000
```

15 paired steady-state samples on x86-64 Linux. Ratios are candidate
time divided by baseline time with 95% intervals. For the retry-only
comparison use --fallback-baseline with the earlier EGCL profiled
bundle. This requires the earlier reduction to stay in T1 with its
driver in T2. For the conversion comparison both EGCL builds retry.
The new conversion avoids creating a rational for a fixnum within the
exact range of the peer float. Both tiers use the same numeric service.

| Change | Input | Calls per sample | CPU ratio | Elapsed ratio |
|---|---|---:|---|---|
| Generic retry vs fallback | short | 2M | 0.9968 [0.9712, 1.0945] | 0.9955 [0.9698, 1.0949] |
| Generic retry vs fallback | long | 2M | 0.5559 [0.5543, 0.7140] | 0.5559 [0.5549, 0.5566] |
| Exact conversion vs retry alone | short | 6M | 0.3711 [0.3676, 0.3718] | 0.3715 [0.3698, 0.3732] |
| Exact conversion vs retry alone | long | 4M | 0.5711 [0.5694, 0.5717] | 0.5711 [0.5698, 0.5713] |
| Final EGCL vs SBCL | short | 32M | 9.4150 [9.2251, 10.3690] | 9.4102 [9.2124, 10.3639] |
| Final EGCL vs SBCL | long | 4M | 0.8393 [0.7337, 0.8627] | 0.8379 [0.7344, 0.8532] |

The generic retry helps the longer loop. The short case remains
expensive because two mixed operations occur in just three elements.
The final EGCL runs against SBCL spent 295 ms (short) and 275 ms
(long) warming after definition, including the harness polling sleeps.
Switching and reaching the required tier took another 36 and 41 ms.
SBCL spent under 3 ms in each of these phases. These are individual
harness observations, not estimates of compiler service time.
Shorter pilot samples below 200 ms were discarded and the paired runs
restarted with the iteration counts above.

### Direct mixed ADDSS (eg2-pprg)

Repeat the mixed-vector protocol with the same source and compiler
settings. The installed retry of the short loop now has one ADDSS
in its numeric stub. The first version has none. The long input
normally yields too few mixed pairs to select this path.

| Baseline | Input | Calls per sample | CPU ratio | Elapsed ratio |
|---|---|---:|---|---|
| Prior EGCL | short | 16M | 0.6112 [0.6091, 0.6242] | 0.6113 [0.6084, 0.6239] |
| Prior EGCL | long | 4M | 1.0012 [0.9977, 1.0056] | 1.0022 [1.0005, 1.0093] |
| SBCL | short | 36M | 5.1925 [5.1840, 5.6694] | 5.1920 [5.1713, 5.6284] |
| SBCL | long | 4M | 0.8417 [0.7834, 0.9004] | 0.8410 [0.7826, 0.9004] |

In the comparisons with SBCL, EGCL warmup and transition took 322
and 41 ms respectively on the short case, 281 and 42 ms on the long
case. SBCL spent under 3 ms in each phase. These times include driver
overhead and polling sleeps. The short case still trails SBCL despite
the reduction in helper calls. The long CPU comparison with prior
EGCL includes parity.

As a control, --sum-vector --iterations 5000000 --cpu reported
1.0183 [1.0159, 1.2559] against the prior automatic build and
0.9882 [0.9503, 1.0364] with --t1. Other validation jobs were active.
The promoted integer loop has the same instructions and both installed
bodies are 1047 bytes. Only relocation fields differ.
After the validation jobs finished, a repeat with 21 pairs of 8M
calls gave CPU 1.0017 [0.8901, 1.0041] and elapsed 1.0020
[0.8908, 1.0043]. The earlier slowdown did not reproduce.

### Reuse the Lisp entry rounding mode (eg2-1jos)

Same automatic promotion protocol, x86-64 Linux, CPU 3, 15 paired
samples. The previous build saved and restored MXCSR on each mixed
addition. The candidate checks for nonfinite single operands instead.
An isolated register-only probe showed very unstable costs for the
old sequence (7 to 120 ns per operation). Use the Lisp measurements
below for the effect of the complete change.

| Baseline | Input | Calls per sample | CPU ratio (95% interval) |
|---|---|---:|---|
| Prior EGCL | short | 24M | 0.7791 [0.7759, 0.8775] |
| Prior EGCL | long | 4M | 0.9670 [0.9642, 0.9699] |
| SBCL | short | 36M | 4.0351 [3.9798, 4.5420] |
| SBCL | long | 4M | 0.8431 [0.8029, 0.8686] |

The short input is #(1 2.5 4). EGCL warmup and transition took
247 and 34 ms against SBCL, excluded from steady-state samples.
For the long input (99 ones followed by 2.5) they took 286 and
43 ms. SBCL spent under 3 ms per phase. The long case usually
does not select this stub. Treat its small shift against prior EGCL
as a control. Other validation jobs ran during the comparisons.

Integer controls (--sum-vector --cpu --iterations 5000000) against
prior EGCL gave automatic 0.9777 [0.9727, 0.9818] and T1 1.0053
[0.9457, 1.0309]. Both promoted integer bodies measured 1047 bytes
and the inner loop disassembled identically. No speedup attributed
to this change on integer inputs.

### Live named linkage (eg2-v3f1, eg2-59xy)

The short mixed-vector gap was mostly in the call. Reusing the same
mixed-capable body with #(1 2 4) still cost about 30 ns, as did calling it
with an empty vector. The old caller's MOV/CALL reached a Lisp forwarding
closure that resolved the symbol and repacked arguments. Optimized SBCL
called LENGTH and GENERIC-+ inside the reduction, yet finished sooner.

With perf record -e cpu_core/cycles/u -c 400009 on CPU 3 over startup,
promotion and 90M short calls, symbol_link, symbol_cell and five packet
functions (save_rest, pop_value, reserve_packet, restore, prepare)
accounted for 53.5% of samples before and 0.16% after linking the
caller directly through the [shared slot](../../docs/developer/abi.md#named-linkage).
These sample shares include warmup. They are not exact cycle counts.

Use the preceding automatic promotion protocol on x86-64 Linux. Run
local.py with --mixed-vector MODE --cpu on CPU 3, 15 randomized pairs.
The driver and callee must both reach T2. First, last and integers
change the input only after training the same short retry. SBCL used
speed 3, safety 1 and debug 0. Times are median process CPU ns per
call, ratios are medians of paired ratios with 95% bootstrap intervals.

| Baseline | Mode | Calls/sample | Baseline ns | EGCL ns | CPU ratio |
|---|---|---:|---:|---:|---|
| Previous EGCL | short | 56M | 32.36 | 5.05 | 0.1562 [0.1434, 0.1646] |
| Previous EGCL | long | 6M | 84.21 | 58.40 | 0.6926 [0.6261, 0.6956] |
| SBCL | long | 6M | 101.39 | 58.25 | 0.5745 [0.5641, 0.5987] |
| SBCL | short | 56M | 7.74 | 5.06 | 0.6618 [0.5822, 0.6643] |
| SBCL | short repeat | 66M | 7.61 | 5.05 | 0.6641 [0.6622, 0.6652] |
| SBCL | first | 66M | 8.25 | 6.11 | 0.7399 [0.6919, 0.7417] |
| SBCL | last | 66M | 5.85 | 4.44 | 0.7586 [0.7548, 0.7654] |
| SBCL | integers | 66M | 4.69 | 3.79 | 0.8022 [0.7871, 0.8086] |
| SBCL | short, shifted | 56M | 7.60 | 5.63 | 0.7407 [0.7376, 0.7478] |

The repeat and order controls follow a linker refactor. For the
placement control, rebuild with the last install_body argument in
Arena::link_body set to 16 for promoted bodies only. The installed
initial and retry bodies both began at page offset 16 in the JIT dump.
Validation jobs overlapped some runs. Results cover warmed calls only.
EGCL still took hundreds of milliseconds to promote and retry, including
the driver's sleeps. SBCL was ready in under 3 ms.

EGCL 0.1.0 and SBCL 2.6.10-1.fc44 used undeclared Lisp. EGCL warmup
and phase change were 291 and 32 ms for the short repeat and 286 and
41 ms for the long comparison. As an independent control, --sum-vector
--iterations 6000000 --cpu against previous EGCL gave automatic T2
0.5691 [0.5654, 0.5722] and --t1 0.8277 [0.7737, 0.8877]. Both tiers
benefit from resolving names at link time. This comparison does not
isolate speculative arithmetic or establish a whole-application gain.

### Forward calls (eg2-whxe)

Add --forward to local.py to define MANY-WALK-ARRAY before WALK-ARRAY.
Previously the call used a forwarding closure forever, even when the
target was available by the time T2 compiled the caller. In a diagnostic
build, increment a dynamically bound counter at entry to the forwarding
closure in helper-callable. A thousand calls through a forward reference
to a one-argument increment produced 1,000 wrapper entries with early
reservation disabled and zero with reservation enabled. The live JIT test
checks that the T1 forward caller, its T2 replacement and a second T2
caller defined after publication load the same slot.

Uninstrumented binaries, same x86-64 CPU 3, versions, undeclared
source and safety settings as above. Use --forward --cpu, 15 paired
samples. Median CPU ns/call and paired CPU ratios with 95% intervals.

| Mode | Baseline | Calls/sample | Baseline ns | EGCL ns | Ratio |
|---|---|---:|---:|---:|---|
| --mixed-vector short | previous EGCL | 56M | 33.36 | 5.07 | 0.1549 [0.1512, 0.1624] |
| --mixed-vector short | SBCL | 56M | 7.60 | 5.06 | 0.6647 [0.6629, 0.6660] |
| --sum-vector --t1 | previous EGCL | 3.6M | 185.70 | 156.09 | 0.8342 [0.8236, 0.8407] |

Warmup and phase change for the SBCL comparison took 238 and 30 ms
on EGCL and under 1 ms each on SBCL. Other validation work overlapped.
Normal-order and forward-order EGCL now have similar short-vector times.

In the same counter experiment, 1,000 conversions of "Héλ🌲" with
BABEL:STRING-TO-OCTETS and :ENCODING :UTF-8 returned 9,000 octets
in total. Both driver and conversion reached T2. Neither configuration
entered the forwarding closure during these conversions. No Babel
speedup is inferred from the named-call benchmark.

### Live generic dispatch (eg2-e5i1, eg2-9172)

Run taskset -c 3 python3 bench/arithmetic/dispatch.py sbcl "$candidate".
The harness reads the BENCH-ADDER definitions from bench/thesis.lisp.
BENCH-METHOD repeatedly calls BENCH-ADD, whose one method calls the
BENCH-DELTA slot reader. Each iteration adds 3 to the previous result.
There are no type declarations. SBCL 2.6.10-1.fc44 uses speed 3,
safety 1, debug 0. EGCL 0.1.0 uses a profiling image, ordinary checking
and background promotion. Each comparison uses 15 randomized pairs,
process CPU time and a minimum 200 ms per sample. SBCL uses 80M
iterations to clear the timing floor. Compare time per iteration.

Before the change, the live generic installer published a native
entry without retaining its Core. HELPER-T2-INPUT returned NIL and
the worker reported Stale. With --baseline-t1-generics the old driver
must reach T2 while both generic entries stay at T1. The candidate
must promote all three. This check covers the generated dispatchers,
not inlining or independent compilation of the method bodies.

| Change | EGCL iterations | Baseline ns | Candidate ns | Paired CPU ratio (95% interval) |
|---|---:|---:|---:|---|
| Retain dispatcher Core | 600k | 588.77 | 558.88 | 0.9471 [0.9037, 0.9771] |
| Direct one/two-argument primary after matching | 800k | 558.98 | 439.10 | 0.7919 [0.7819, 0.8006] |
| Drop resident compile-binding wrapper | 1.1M | 437.10 | 249.17 | 0.5720 [0.5623, 0.5794] |
| All three vs original | 1.2M | 643.42 | 253.23 | 0.4238 [0.3859, 0.4332] |
| All three vs SBCL | 1.1M | 5.29 | 251.06 | 47.2712 [47.0248, 49.1857] |

Warmup took 394 and 304 ms in the combined comparison. In the SBCL
comparison it took 0.1 and 328 ms. Warmup includes polling sleeps.
Overlapping validation work and placement can affect absolute times.
The old live method wrapper gathered rest arguments and invoked
CALL-WITH-COMPILE-BINDINGS even though its resident case simply
reapplied them. FASL methods already bypassed this wrapper.

### Receiver lookup (eg2-272i)

In the preceding build, sampling 3M warmed iterations with perf on CPU 3
and resolving PCs with the JIT map put 16.1% of samples in
%OBSERVE-RECEIVER and 6.5% in Objects::symbol_plist. The generated
generic now roots a shared receiver vector as a literal. Diagnostics
resolve the name separately. Replacing the user plist does not affect it.

Repeat the dispatch.py protocol with --iterations 1700000. Only the
original comparison needs --baseline-t1-generics. Warmup took 409 ms
for the original and 296 ms for the candidate. Against SBCL, warmup
was 0.1 and 324 ms respectively. These comparisons include the full
loop and both method calls.

| Baseline | Baseline ns | Candidate ns | CPU ratio (95% interval) |
|---|---:|---:|---|
| Previous, per-call profile lookup | 253.39 | 187.71 | 0.7419 [0.7363, 0.7519] |
| Original, both generics in T1 | 602.35 | 186.75 | 0.3114 [0.3068, 0.3269] |
| Optimized SBCL | 5.29 | 186.70 | 35.2589 [34.9878, 35.3150] |

The installed x86-64 BENCH-METHOD driver measured 387 bytes. BENCH-ADD
and BENCH-DELTA each measured 486 bytes. Both generated entries bind
&REST, pushing R10, R9, R8, RDX, RSI and RDI before SAVE-REST at
0xf8(R15). POP-VALUE at 0xe0(R15) feeds a cons loop. The GC refill
branch is cold. SBCL's driver also calls BENCH-ADD, but its warmed
discriminating function probes a dispatch cache. Promotion alone does
not eliminate argument-list construction or general CLOS dispatch.

### Direct generic arguments and empty rest packets (eg2-o8sj)

Continue the same dispatch.py comparison on CPU 3. The generated live
entries for one and two required arguments pass the values directly for
an exact call. A separate emitter change skips saving and draining a
packet when there are no surplus arguments. The installed-code test in
tests/asdf/loop-worker.py checks the branches around SAVE-REST, POP-VALUE
and RESTORE in both T1 and promoted T2. The fallback remains present
for extra arguments. In particular, a two-argument entry grew from 486
to 1,337 bytes in the instrumented comparison. This trades extra code
for less work and allocation on each exact call.

| Comparison | EGCL iterations | Baseline ns | Candidate ns | CPU ratio (95% interval) |
|---|---:|---:|---:|---|
| Direct arguments only vs previous | 1.8M | 188.36 | 143.75 | 0.7730 [0.6626, 0.7808] |
| Empty packet bypass vs direct only | 2.6M | 166.48 | 135.08 | 0.8092 [0.8034, 0.8163] |
| Both vs previous, final drain matcher | 2.7M | 188.36 | 133.88 | 0.7108 [0.7043, 0.7144] |
| Both vs optimized SBCL | 2.7M | 5.29 | 134.37 | 25.4192 [25.3079, 25.5176] |
| Full series vs original T1 generics | 2.5M | 601.17 | 151.24 | 0.2512 [0.2444, 0.2534] |

Use --baseline-t1-generics only on the last row. Warmup took
412 and 417 ms there, versus 0.1 and 311 ms on the SBCL comparison.
Validation overlapped the measurements. In a separate 3M iteration
perf run, %OBSERVE-RECEIVER accounted for 20% of samples and
%DISPATCH-ONE and %DISPATCH-TWO together for 24.8%. These library
helpers still ran in T1 even though the generic entries reached T2.

### Guarding repeated CLOS calls (eg2-vfdd)

Run dispatch.py BASELINE CANDIDATE --iterations 4800000 on CPU 3
with the profile bundles described above. Use sbcl as BASELINE for
the third row (80M iterations). Each row uses 15 randomized pairs.
The driver, generic and slot reader all reached T2 automatically.
One iteration calls BENCH-ADD and, inside it, BENCH-DELTA. Times
therefore include method bodies and slot access. The --alternate
control alternates a parent and subclass with different slot values
and checks the resulting sum. Validation ran concurrently.

| Comparison | Baseline ns | Candidate ns | Paired CPU ratio (95% interval) |
|---|---:|---:|---|
| One class vs previous | 136.50 | 82.70 | 0.6036 [0.5963, 0.6064] |
| --alternate vs previous | 140.78 | 80.47 | 0.5739 [0.5193, 0.6686] |
| One class vs optimized SBCL | 5.29 | 80.54 | 15.1806 [15.0631, 15.3586] |

A first experiment cleared the cached target on a second receiver
class. It helped one class (0.5840 [0.5287, 0.5931], 5.2M) but hurt
alternating calls (1.6302 [1.5214, 1.6482], 2.5M). The revised
dispatcher validates two classes independently and checks the live
method list. It still calls the method. A separate perf run attributed
27.3% of samples to the two T2 dispatchers and 22.7% to T1 slot
lookup (%SLOT-OFFSET, %SLOT-VALUE, %SLOT-FIELDS, %REQUIRED-OFFSET).
These results cover a single primary, with no auxiliary methods.

### Generated slot readers (eg2-2w1q)

Repeat dispatch.py on Linux x86-64 CPU 3 with --iterations 6500000,
15 randomized pairs, using --alternate for the second row. The SBCL
control uses 80M calls with speed 3, safety 1 and debug 0. These are
warm process CPU times per iteration, including both generic calls.

| Case | Baseline ns | Candidate ns | Paired CPU ratio (95% interval) |
|---|---:|---:|---|
| One class vs previous | 81.09 | 44.91 | 0.5535 [0.4797, 0.5580] |
| Alternating vs previous | 81.94 | 47.78 | 0.5831 [0.5796, 0.5850] |
| One class vs SBCL | 5.29 | 44.77 | 8.4667 [8.4405, 8.4777] |
| Integrated with main at 231a55ee4, vs SBCL | 5.29 | 40.75 | 7.6851 [7.6555, 7.7284] |

The final row also includes the same-session COMPILE-FILE fix. It is
a separate comparison with SBCL. No timing difference is attributed
to that fix. Warmup took 290 ms for EGCL and under 1 ms for SBCL.

### Calling a function object directly (eg2-9tqb)

Use dispatch.py BASELINE CANDIDATE with --funcall function
--iterations 180000000 or --funcall symbol --iterations 7000000.
For the SBCL rows use sbcl as BASELINE and --sbcl-iterations 160000000.
The CLOS control uses the original harness with --iterations 8000000.
The loop and callee both reach T2 automatically. Each iteration calls
the supplied OP on the previous result. The harness checks the final
sum on every sample.

```lisp
(defun bench-add (x) (+ x 3))
(defun bench-method (n op)
  (let ((x 0)) (dotimes (i n x) (setf x (funcall op x)))))
```

Linux x86-64, CPU 3, 15 randomized pairs per row. Median warm process
CPU ns per iteration and median paired ratios with 95% bootstrap
intervals. Baseline EGCL is b922af0c0. SBCL uses speed 3, safety 1
and debug 0 on the same undeclared Lisp.

| OP | Baseline | Baseline ns | Candidate ns | CPU ratio |
|---|---|---:|---:|---|
| #'bench-add | EGCL | 4.659 | 1.605 | 0.3440 [0.3437, 0.3453] |
| #'bench-add | SBCL | 2.099 | 1.607 | 0.7657 [0.7639, 0.7677] |
| 'bench-add | EGCL | 44.678 | 43.263 | 0.9670 [0.9600, 0.9774] |
| 'bench-add | SBCL | 2.310 | 45.432 | 19.6720 [19.5571, 19.7443] |
| BENCH-METHOD CLOS | EGCL | 40.696 | 38.581 | 0.9479 [0.9460, 0.9556] |

The installed T2 function grew from 547 to 644 bytes. In the new body
a callable jumps from +0xd6 to +0x10c, skipping the resolver call at
+0xee. The ordinary invocation still tests the callable tag and executes
CALL *0x5(%rax) at +0x130. The backedge at +0x167 returns to the poll.
Symbols still need the resolver. See eg2-mk71 for their remaining cost.

### Loading the class and fields directly (eg2-pinv)

Use dispatch.py BASELINE CANDIDATE --iterations 10500000 with the
profile bundles on Linux x86-64 CPU 3. Baseline is f31ff70e0. Use
--alternate for two receivers and sbcl as BASELINE for 80M calls at
speed 3, safety 1 and debug 0. Each row reports median warm CPU ns
per iteration and 15 paired ratios with a 95% bootstrap interval.
The driver and both generic entries reached T2 automatically.

| Case | Baseline ns | Candidate ns | CPU ratio |
|---|---:|---:|---|
| One class | 46.21 | 31.81 | 0.7133 [0.6595, 0.8254] |
| One class repeat | 38.76 | 31.79 | 0.8239 [0.8135, 0.8282] |
| Alternating classes | 38.28 | 31.61 | 0.8262 [0.7982, 0.8385] |
| One class vs SBCL | 5.29 | 31.93 | 5.9935 [5.1130, 6.0154] |

Validation overlapped some measurements. The baseline varied in the
first row, so use the repeat for the size of the improvement. A separate
20M iteration perf cpu-clock run attributed 39.9% to BENCH-DELTA and
28.1% to BENCH-ADD. The generated code still checks layout on reads.
Both T1 and T2 load the class and field vector at byte displacements
3 and 11 from the tagged pointer. The image builder verifies the private
instance slot order and supplies the layout number at link time.

### Forwarding a method's results (eg2-9hkn)

On Linux x86-64, compare 022779a80 to the adjacent return change with
`dispatch.py BASELINE CANDIDATE --iterations 16000000` pinned to CPU 3.
Use `--alternate` for two receiver classes. Both builds promoted all
three functions automatically. Each row uses 15 randomized pairs.
Medians are CPU ns per iteration, including both BENCH-ADD and its
BENCH-DELTA reader. Ratios use paired measurements.

| Receiver | Baseline | Candidate | Ratio and 95% interval |
|---|---:|---:|---:|
| One class | 31.77 | 28.18 | 0.8880 [0.8846, 0.8936] |
| Alternating classes | 31.58 | 27.93 | 0.8835 [0.8813, 0.8863] |
| One class vs SBCL 2.6.10 | 5.29 | 28.22 | 5.3315 [5.3136, 5.3401] |

In the installed BENCH-ADD code, the method call now goes through the
carry check directly to the epilogue. The result count, registers and
scratch tail can pass through unchanged. T1 retains a separate entry
for recovery with saved values. Calls with intervening work can still
need a packet. Some validation ran alongside the measurements.

At speed 3, safety 1 and debug 0, the warmed SBCL discriminating
functions reported CACHING for BENCH-ADD and ONE-CLASS for BENCH-DELTA.
The latter checks the receiver layout and loads the slot directly.
The timing covers the entire iteration and cannot isolate the reader.

### Smaller live generic dispatch frames (eg2-fcip)

Apply the existing local home packer when installing a generated
dispatcher, before T1 emission and retention for T2. A temporary can
reuse a slot once its last use has passed within a single-entry region.
Arguments and values crossing region boundaries keep dedicated homes.
The collector still sees a fully initialized dense frame.

| Installed x86-64 T2 code | Frame bytes before → after | 16-byte zero stores before → after |
|---|---:|---:|
| BENCH-ADD | 976 → 240 | 58 → 12 |
| BENCH-DELTA | 1056 → 224 | 64 → 12 |

Use the preceding protocol with baseline ac2b12d55 and 22 million
iterations per EGCL sample. All three functions promoted automatically.
Some validation overlapped the first comparisons. Times include all
effects of packing, including code placement and stack displacements.

| Receiver | Baseline ns | Candidate ns | Paired CPU ratio and 95% interval |
|---|---:|---:|---:|
| One class | 28.36 | 17.61 | 0.6189 [0.6090, 0.6236] |
| Alternating classes | 30.59 | 19.99 | 0.7059 [0.6088, 0.8179] |
| One class vs SBCL 2.6.10 | 6.45 | 18.99 | 3.3101 [2.7617, 3.7597] |
| One class vs SBCL repeat | 5.29 | 17.68 | 3.3354 [3.3175, 3.3442] |

### Exact register argument counts with an empty rest list (eg2-35jq)

Compare 55051034c with the exact-count path on Linux x86-64, pinned
to CPU 3. Use `dispatch.py BASELINE CANDIDATE --iterations 26000000`
and add `--alternate` for two receiver classes. All three Lisp functions
promoted automatically. The T1 control uses two profiled EGCL builds
with `--t1 --iterations 10000000` and checks all three tiers. Each row
has 15 randomized pairs. The first two runs overlapped validation and
their intervals include 1. The repeats ran after validation finished.

| Receiver | Baseline ns | Candidate ns | Paired CPU ratio and 95% interval |
|---|---:|---:|---:|
| One class | 17.80 | 17.62 | 0.9554 [0.8678, 1.1989] |
| One class repeat | 17.58 | 16.86 | 0.9605 [0.9474, 0.9739] |
| Alternating classes | 18.31 | 17.50 | 0.9548 [0.9482, 1.0418] |
| Alternating repeat | 18.18 | 17.42 | 0.9581 [0.9556, 0.9610] |
| One class T1 | 27.03 | 26.86 | 0.9946 [0.9914, 0.9962] |
| One class vs SBCL 2.6.10 | 5.29 | 17.14 | 3.2430 [3.2294, 3.2659] |
| One class, both shifted 16 bytes | 17.63 | 17.01 | 0.9683 [0.9644, 0.9729] |

For the placement control, two scratch builds passed offset 16 to
`install_body` in `runtime/src/code/helpers.rs` when the baseline was
present. JIT dumps verified that all three T2 entries moved from page
offset 0 to 16. Changing only application publication left all three
at offset 0 and gave a paired ratio of 0.9586 [0.9552, 0.9670].

The old two-argument path walked both optional tests and the empty
packet loop. After the range checks and dense frame initialization,
BENCH-ADD now checks RCX against 2, stores both arguments, NIL and
two supplied flags, then jumps directly to the allocator's reloads.
Other counts use ordinary argument setup. The compiler requires live
values in canonical homes at the join. A separate 20M-iteration
cpu-clock profile collected 453 samples, 45.9% in BENCH-DELTA, which
still repeats vector checks on the receiver profile.

### Reusing successful simple-vector checks (eg2-132m)

The new `dispatch.py BASELINE CANDIDATE --vector --iterations 120000000
--sbcl-iterations 120000000` mode passes an ordinary simple vector to
a named, non-inlined call with a running sum. It reads slots 3, 0, 1
and 2 in that order. The caller verifies 3 times the iteration count.
Add `--declared` for a simple-vector declaration, a signed 40-bit
accumulator and THE signed-byte 8 on each element. Use 160 million
iterations for declared SBCL. The T1 control uses `--t1` and 65 million
iterations. Both EGCL functions promoted automatically in T2 runs.
The first before/after vector pair warmed up in 312 and 288 ms.

Linux x86-64, CPU 3, 15 randomized pairs per row. Baseline 3fb119e1a.
SBCL 2.6.10 used speed 3, safety 1 and debug 0. Times are median CPU
ns per iteration, excluding warmup. The intervals use paired ratios.

| Four reads and sum | Baseline | Candidate | Ratio and 95% interval |
|---|---:|---:|---:|
| T1 | 5.14 | 5.15 | 1.0008 [0.9963, 1.0025] |
| T2 | 3.20 | 2.54 | 0.7951 [0.7903, 0.8024] |
| T2 shifted 16 bytes | 3.20 | 2.57 | 0.8066 [0.8013, 0.8094] |
| Checks removed only vs full change | 2.59 | 2.54 | 0.9816 [0.9717, 0.9899] |
| SBCL vs T2 | 3.36 | 2.54 | 0.7576 [0.7543, 1.0667] |
| SBCL vs T2 repeat | 3.36 | 2.54 | 0.7554 [0.7534, 0.7586] |
| Declared T2 | 3.61 | 2.76 | 0.7656 [0.7603, 0.9353] |
| Declared SBCL vs T2 | 2.07 | 2.76 | 1.3312 [1.2766, 1.4895] |

JIT dumps confirmed entry offsets 0 and 16 using the preceding
placement protocol. BENCH-ADD shrank from 985 to 837 bytes. The
successful read at index 3 proves the layout and minimum length for
the same SSA value. Three direct loads at displacements 9, 17 and 25
follow. Each still reads the current element. The arithmetic fast path
has four native additions with overflow branches. SBCL's undeclared
body already checks the vector once but calls GENERIC-+ four times.
Its declared body uses native arithmetic. EGCL currently drops the
element THE assertions during lowering and still tests arithmetic
operands. The declared comparison measures this limitation (eg2-4966).

| CLOS control | Baseline | Candidate | Ratio and 95% interval |
|---|---:|---:|---:|
| One class T1 | 26.86 | 26.87 | 1.0002 [0.9980, 1.0128] |
| One class T2 | 16.81 | 16.67 | 0.9774 [0.8306, 1.2509] |
| One class repeat | 16.78 | 16.41 | 0.9780 [0.9715, 0.9800] |
| Alternating T2 | 17.43 | 17.19 | 0.9870 [0.9837, 0.9955] |
| One class vs SBCL | 5.29 | 16.37 | 3.0986 [3.0855, 3.1109] |

Use the eg2-35jq CLOS protocol. The repeat measures a smaller effect
in dispatch. The combined BENCH-ADD and BENCH-DELTA disassemblies
contain 9 vector layout comparisons, down from 23 across all paths.

### Checked integer THE and smaller frames (eg2-4966, eg2-dm1e)

Repeat the declared vector comparison above on Linux x86-64, CPU 3,
with baseline 7fe51e3f7. Use profiled bundles with loop-worker.lisp
preloaded, and run `dispatch.py BASELINE CANDIDATE --vector --declared
--iterations 120000000 --sbcl-iterations 160000000`. For the SBCL
rows use SBCL 2.6.10 as BASELINE (speed 3, safety 1, debug 0).
Both EGCL functions automatically promoted. For the T1 control use
`--t1 --iterations 45000000`. The placement control changes only the
live T2 installation offset in LinkMode::Helper. Jitdump confirmed
page offsets of 16 for both caller and callee instead of zero.

| Comparison | Baseline ns | Candidate ns | Paired CPU ratio and 95% interval |
|---|---:|---:|---:|
| Main vs checked T2 | 2.76 | 2.10 | 0.7632 [0.7604, 0.7659] |
| Main vs checked T2 shifted 16 bytes | 2.76 | 2.08 | 0.7554 [0.7525, 0.7586] |
| SBCL vs checked T2 | 2.07 | 2.10 | 1.0181 [1.0112, 1.0202] |
| SBCL vs shifted checked T2 | 2.06 | 2.08 | 1.0088 [1.0067, 1.0107] |
| Main vs checked T1 | 5.54 | 6.58 | 1.1832 [1.1768, 1.1914] |

Times include the loop and call. Each comparison used 15 randomized
pairs. Some runs overlapped builds and validation. Main dropped the
element assertions, so it did less checking. T1 now pays for the extra
work (eg2-5k2r). This benchmark uses single values. Checking an unknown
number of results currently builds a temporary list (eg2-u1qe).

The assigned x86-64 body checks each signed byte with a bias of 256
and a TEST against -511. Only bits 1 through 8 may be set. Four ADDs
need no overflow branches because even the largest possible sum fits
a fixnum. The combined mask alone shrank the checked body from 961
to 865 bytes with no clear timing gain (3.59 ns both ways, ratio
0.9985 [0.9934, 1.0000]). Packing temporary homes across private
error branches then reduced the frame from 352 to 80 bytes and the
body to 755 bytes. Entry dropped from 21 SIMD clears to four. The
packed version took 2.10 ns against 3.59 ns for the unpacked checks
(0.5856 [0.5842, 0.5873]).

### Sharing the tagged interval test with T1 (eg2-5k2r)

Use the preceding declared vector protocol with 2bb85413c as the
baseline. Run 60 million iterations with `--t1` and 160 million for
the automatic T2 control. A shorter T2 pilot fell below the 200 ms
sample minimum and was discarded. Both T1 runs checked both functions'
tiers. The T1 callee shrank from 2009 to 1921 bytes. Each signed-byte
assertion now uses a biased TEST, retaining the ordinary boolean result
and error handling. This recovers only part of the T1 cost of checking
the four assertions. The T2 callee remains 755 bytes.

| Comparison | Baseline ns | Candidate ns | Paired CPU ratio and 95% interval |
|---|---:|---:|---:|
| Checked T1 | 6.56 | 6.35 | 0.9672 [0.9545, 0.9693] |
| Checked T1 repeat | 6.57 | 6.36 | 0.9708 [0.9624, 0.9758] |
| Automatic T2 | 2.11 | 2.10 | 1.0015 [0.9948, 1.2282] |

### Distinct primary methods for two sibling classes (eg2-151b)

The existing `--alternate` workload calls the same inherited method
on a parent and child. With `--siblings`, two subclasses share the
slot reader and define separate BENCH-ADD methods. Both instances
store 3. The second method also adds 1, so using the wrong method
changes the checksum. Both workloads expect 3*n + floor(n/2).

Compare profiled bundles against fa9aa7cad on Linux x86-64, CPU 3.
Use `dispatch.py BASELINE CANDIDATE --siblings --iterations 22000000
--baseline-iterations 1800000` to keep sample durations comparable.
For optimized SBCL 2.6.10 use 65 million SBCL iterations and 19 million
EGCL iterations. Controls use 25 million iterations on both builds.
BENCH-METHOD, BENCH-ADD and BENCH-DELTA all promoted automatically
except in the explicit T1 control (1.25 million baseline and 14 million
candidate iterations). The SBCL repeat and T1 control ran during local
validation. Each comparison used 15 randomized pairs. Times are process CPU
ns per iteration, including the loop and reader.

| Comparison | Baseline ns | Candidate ns | Paired CPU ratio and 95% interval |
|---|---:|---:|---:|
| Siblings | 220.92 | 17.86 | 0.0817 [0.0805, 0.0832] |
| Siblings vs SBCL | 6.32 | 17.86 | 2.8215 [2.8115, 2.8354] |
| Siblings vs SBCL repeat | 6.35 | 17.92 | 2.8276 [2.8117, 2.8376] |
| Siblings T1 | 231.70 | 28.47 | 0.1228 [0.1199, 0.1239] |
| One class | 16.42 | 16.46 | 1.0061 [0.8751, 1.0104] |
| Parent and child | 17.18 | 17.46 | 1.0176 [1.0104, 1.0207] |

The second hit now checks a separate function slot after matching
the receiver class. The parent-and-child control regressed slightly.
Previously every sibling call went through general applicability and
method selection. The live entry can now cache a different validated
primary for each of its two receiver keys. EQL constraints, auxiliary
methods, dispatch on a second argument and method chains still use
the general path. The generated dispatcher still calls the method.

### Two specialized arguments (eg2-64tw)

Run `dispatch.py BASELINE CANDIDATE --class-pairs --baseline-iterations
1450000 --iterations 14000000` on Linux x86-64, CPU 3, against bb979283e.
The first receiver stays fixed. The second alternates between two sibling
classes that both store 3. Only one method adds 1 to the reader result.
Check 3*n + floor(n/2) and the tiers of the driver, generic and reader.
Use `--t1` for the T1 control and `--sbcl-iterations 65000000` for SBCL
2.6.10 (speed 3, safety 1, debug 0). Use 24 million iterations per
binary for one-class and sibling controls. Each row reports median
process CPU ns per iteration and a paired ratio over 15 randomized
pairs. Local verification overlapped the T1 and receiver controls.

| Comparison | Baseline ns | Candidate ns | Paired CPU ratio and 95% interval |
|---|---:|---:|---:|
| Class pairs T2 | 227.52 | 29.75 | 0.1306 [0.1285, 0.1517] |
| Class pairs T1 | 243.84 | 39.68 | 0.1628 [0.1622, 0.1630] |
| Class pairs vs SBCL | 6.46 | 29.99 | 4.5582 [4.4492, 4.6008] |
| One class T2 | 16.42 | 16.51 | 1.0047 [0.9959, 1.0088] |
| Siblings T2 | 17.83 | 17.83 | 1.0008 [0.9947, 1.0105] |

The outer dispatcher checks the current method list and receiver
class. A closure then checks the second class and calls the validated
primary. Both tiers avoid repeated applicability calculations. These
figures include the closure and ordinary method call. They measure
the benefit of caching, with no claim of method inlining.

### Wider second-argument histories (eg2-ttpr)

Use `dispatch.py BASELINE CANDIDATE --second-classes N --fixed-reader
--baseline-iterations B --iterations C` against 1c12e17e3 with profiled
bundles on x86-64 Linux, CPU 3. A vector rotates N objects past the
same first receiver using a masked index. Method i adds i to the slot
value 3. Check the sum over full cycles and any remaining prefix.
The fixed reader always reads the first receiver. Omit `--fixed-reader`
to also rotate the reader's receiver. The one-class case has a single
method and uses a different dispatch path (eg2-ueuq).

Rows give median CPU ns per iteration over 15 randomized pairs with
paired candidate/baseline ratios. All three functions reached T2
automatically except in the `--t1` control. The SBCL comparison uses
`--sbcl-iterations 60000000` at speed 3, safety 1 and debug 0. Local
builds and validation overlapped some runs.

| N and mode | B / C millions | Baseline | Candidate | Ratio and 95% interval |
|---|---|---:|---:|---:|
| 1 fixed | 3 / 3 | 74.08 | 73.85 | 0.9968 [0.9942, 1.0013] |
| 2 fixed | 11 / 11 | 29.26 | 27.14 | 0.9268 [0.9199, 0.9327] |
| 4 fixed | 2.3 / 10.5 | 163.68 | 37.42 | 0.2285 [0.2195, 0.2307] |
| 16 fixed | 0.65 / 9 | 668.27 | 54.05 | 0.0812 [0.0803, 0.0814] |
| 16 rotating | 0.5 / 2.8 | 820.45 | 180.80 | 0.2208 [0.2188, 0.2221] |
| 16 fixed T1 | 0.65 / 7.6 | 690.84 | 64.36 | 0.0930 [0.0928, 0.0936] |
| 16 fixed vs SBCL 2.6.10 | 60 / 9 | 7.45 | 54.05 | 7.2498 [7.1999, 7.2707] |

A 16-class fixed-reader experiment compared a flat list with straight-line
vector tests at 10 million iterations each. The vector took 45.18 ns
against 50.11 ns (0.9038 [0.8985, 0.9045]). Keeping all miss handling
in the closure cost 5.2% at two classes. Moving it into a separate
function favors the common case, with an extra call on wider hits.
A third eligible class allocates a 29-element simple vector. Each
subsequent eligible addition up to 16 classes copies the vector so
old readers can finish using their snapshot. The rotating reader
remains a separate cost (eg2-j2du).

### Cache admission for one method (eg2-ueuq)

Use the fixed-reader protocol above against 613796b9d on Linux x86-64, CPU 3.
A single method specialized on both
arguments used a shortcut that never installed the second class
check. Allow the shortcut to use the same admission rules as general
selection. Both specializers must match before warming the cache.
The table gives 15 randomized pairs, process CPU ns per iteration and
the paired candidate/baseline ratio. The last row uses the existing
one-receiver workload without a second argument specializer.

| Case | B / C millions | Baseline | Candidate | Ratio and 95% interval |
|---|---|---:|---:|---:|
| 1 fixed T2 | 5 / 14 | 74.14 | 26.62 | 0.3583 [0.3048, 0.3608] |
| 1 fixed T1 | 5 / 10 | 83.70 | 37.11 | 0.4433 [0.4424, 0.4441] |
| 1 fixed vs SBCL 2.6.10 | 60 / 14 | 5.93 | 26.60 | 4.4844 [4.4602, 4.5036] |
| 2 fixed | 14 / 14 | 27.03 | 27.21 | 1.0080 [1.0004, 1.2065] |
| 2 fixed repeat | 16 / 16 | 27.04 | 27.18 | 1.0041 [0.9961, 1.0076] |
| Receiver only | 22 / 22 | 16.43 | 16.52 | 1.0050 [1.0023, 1.0117] |

### Reader offsets beyond the first two classes (eg2-j2du)

Compare against 12e9ed6c5 with the preceding `--second-classes N`
protocol on Linux x86-64, CPU 3. In the rotating case both method
selection and the reader see N different classes. The fixed control
uses `--fixed-reader`. The final control omits both flags. The table
reports median process CPU ns per iteration and paired ratios over
15 randomized pairs. All three functions promoted automatically in
the EGCL runs except with `--t1`. Validation overlapped some runs.

| N and mode | B / C millions | Baseline | Candidate | Ratio and 95% interval |
|---|---|---:|---:|---:|
| 2 rotating | 14.5 / 14.5 | 26.83 | 26.90 | 1.0018 [0.9987, 1.0052] |
| 4 rotating | 3.9 / 8.5 | 123.46 | 51.04 | 0.4136 [0.4128, 0.4160] |
| 16 rotating | 2.5 / 5.6 | 183.14 | 75.60 | 0.4122 [0.3456, 0.4154] |
| 16 rotating T1 | 2.6 / 5.1 | 197.10 | 86.20 | 0.4373 [0.4297, 0.4433] |
| 16 rotating vs SBCL 2.6.10 | 55 / 5.6 | 8.23 | 75.56 | 9.1838 [9.1689, 9.1948] |
| 16 fixed | 8.3 / 8.3 | 53.87 | 53.30 | 0.9884 [0.9871, 0.9923] |
| One receiver | 23 / 23 | 16.53 | 16.44 | 0.9954 [0.9912, 0.9977] |

Attach `perf record -e cpu-clock:u -c 250000` after promotion and
match sample IPs against EGCL_PERF_MAP for ten million iterations
with 16 rotating classes. Of 6,391 baseline samples, 13.5% landed in
%OBSERVE-RECEIVER, 7.5% in %SLOT-OFFSET and 5.1% in %MATCHES.
None of the 2,849 candidate samples landed in those routines.
%DISPATCH-ONE still took 20.9% of samples and the shared class
lookup took 20.3%. Both helpers ran in T1. The three automatically
promoted benchmark entries still call into these helpers.

### Sustained CLOS dispatch (eg2-uvtq)

Compare profiled loop-worker bundles on Linux x86-64 with
`taskset -c 3 python3 bench/arithmetic/dispatch.py BEFORE AFTER --warm-batches 24 --second-classes 16 --iterations 5700000 --pairs 1`.
Repeat in 12 fresh process pairs, alternating binary order. Each batch
adds 50,000 checked iterations after the three benchmark entries reach
T2. All 12 candidates logged seven saved MOP promotions before timing.
Median process CPU ns/iteration went from 75.41 to 64.33, but only
eight pairs improved. Candidate results ranged from 63.83 to 90.95.
One warmed process pair with 15 samples gave 75.65 and 64.26.
A separate 15-pair comparison against SBCL 2.6.10 (speed 3, safety 1,
debug 0, --sbcl-iterations 56000000) gave 75.73 and 8.24 respectively.
Repeated samples in the same process understate the variation.

Including launch, definitions, worker time and shutdown without waiting
for promotion (seven runs each, 50,000 iterations per request), median
CPU ms before/after were 645/644 at one batch, 727/736 at 20 and
1625/1603 at 200. Median MOP installs were zero, zero and seven after
the change. These data do not establish a startup or total runtime win.

After a million iterations on SBCL, inspect
`(type-of (sb-pcl::gf-dfun-info #'bench-add))` and disassemble
`(car (sb-pcl::safe-gf-dfun-state #'bench-add))`. Repeat for BENCH-DELTA.
BENCH-ADD used CACHING, hashing the pair of layouts and checking both
keys. BENCH-DELTA used ONE-INDEX, checking layout membership and then
loading the same slot position for all 16 classes. EGCL still compares
up to fourteen extra class keys in sequence after its first two.

### Reusing the reader's class (eg2-ea98)

Repeat the eg2-uvtq protocol against 33633105f for 24 fresh process
pairs. The unary generic now passes the class it has already checked
to the wide reader path. Binary dispatch retains its previous scope.
18 pairs improved. The median paired CPU ratio was 0.957 (95% bootstrap
interval [0.811, 0.976], 10,000 draws). Separate medians were 73.49
and 62.68 ns/iteration. Their quotient exaggerates the paired effect.

A separate CPU 5 run with seven pairs per process and ten million
iterations showed why placement and run length matter. Two classes
went from 26.46 to 26.87 ns (ratio 1.017 [1.010, 1.021]), four from
45.44 to 45.25 and sixteen from 69.62 to 69.01 (paired ratio 1.049
[0.991, 1.076]). In a separate seven-pair comparison using 5.7M EGCL
and 56M SBCL iterations, EGCL took 75.07 ns versus SBCL 2.6.10 at 8.23.

Attach perf stat -e instructions:u,branches:u,branch-misses:u,cycles:u
to each warmed child PID around one checked request (10M iterations,
50M for SBCL). Retired instructions per iteration on CPU 5 went from
872 to 878 at two classes, 1219 to 1186 at four and 1573 to 1510 at
sixteen. SBCL used 206 at sixteen. Passing the class costs a little
on direct hits and avoids a helper on wider hits.

A discarded alternative (eg2-r06f) used a class hint into a 16-bucket
open-addressed table. At sixteen classes the common probe reduced
instructions to 1432 but raised branch misses from 0.07 to 0.59 per
iteration in a CPU 5 sample. It lost 11 of 12 fresh CPU 3 pairs.

### Keeping registers across structure predicates (eg2-ogvm, eg2-ksaw)

Against bda180a93 on Linux x86-64, repeat the eg2-uvtq protocol in 12
fresh pairs per width, alternating launch order. Use --second-classes 2
with --iterations 11000000 and --second-classes 16 with --iterations
5700000. Both use --warm-batches 24. CPU 3 medians and paired candidate
ratios (95% bootstrap intervals from 10,000 draws) were

| Classes | Before ns | After ns | Paired ratio | Faster pairs |
|---|---:|---:|---:|---:|
| 2 | 26.96 | 25.31 | 0.934 [0.918, 0.940] | 12/12 |
| 16 | 62.12 | 60.31 | 0.970 [0.910, 0.999] | 9/12 |

The wider result is marginal. On CPU 5, perf stat around a warmed
10M-iteration request gave 878 to 850 and 1510 to 1482 instructions
respectively. In the two-class jitdump, objdump shows BENCH-DELTA
shrinking from 4015 to 3919 bytes and BENCH-ADD from 3692 to 3596.
Each has 13 fewer static RBP-relative memory references. Simply moving
the class load ahead of the profile loads saved fewer instructions
and did not improve measured cycles, so that change was discarded.

Separate CPU 5 runs with --pairs 7 --iterations 11000000
--sbcl-iterations 65000000 compared the candidate against SBCL 2.6.10
(speed 3, safety 1, debug 0). Medians were 25.32 vs 7.11 ns for two
classes and 60.35 vs 8.23 for sixteen.

### Checked tagged field loads (eg2-ydod)

Repeat the eg2-ogvm protocol against the predicate-only change (#1209).
Two classes improved in 11 of 12 fresh pairs, from 25.20 to 23.24 ns,
paired ratio 0.921 [0.916, 0.925]. Sixteen classes improved in only
six pairs, from 60.48 to 62.61 ns by separate medians, paired ratio
1.003 [0.973, 1.134]. There is no clear timing gain at that width.

The two widths retired 850 to 822 and 1482 to 1458 instructions per
iteration respectively. Separate warmed comparisons with optimized
SBCL 2.6.10 gave 23.40 vs 7.11 ns and 58.66 vs 8.24 ns. Only a single
layout with an ordinary tagged representation is eligible. The original
object reaches the type error path on either a tag or layout mismatch.

### Checking the highest class key first (eg2-huww)

Fill each 14-pair snapshot backwards, preserving insertion order and
the two direct keys. The first SVREF now proves all subsequent accesses
in bounds. On Linux x86-64 against #1210, objdump of the installed
T2 %LOOKUP-CLASS-ENTRY shows one JAE instead of 28 and 1253 bytes
instead of 1739. Two classes bypass this routine entirely.

Repeat the eg2-ogvm fresh-pair protocol with four classes at 7.8M
iterations and sixteen at 5.7M. Four classes were inconclusive
(42.36 to 42.29 ns, ratio 0.999 [0.908, 1.003]). Sixteen improved in
10 of 12 pairs (59.08 to 58.33 ns, ratio 0.990 [0.917, 0.995]).
A CPU 5 perf stat sample at sixteen classes retired 1458 vs 1410
instructions per iteration. The smaller code change is more reliable
than the timing effect. Separate CPU 5 comparisons with SBCL 2.6.10
using the eg2-ogvm settings gave 42.22 vs 7.58 ns at four classes and
68.08 vs 8.24 at sixteen.

### Large leaves with no suspended roots (eg2-g99v)

Repeat the eg2-ogvm fresh-pair protocol against b4b608041 on Linux
x86-64. Use CPU 3, --warm-batches 24 and one pair per launch, alternating
launch order. Ratios use the median of paired CPU times with a 95%
bootstrap interval from 10,000 draws. Times are ns per iteration.

| Classes | Iterations | Faster pairs | Before | After | Paired ratio |
|---|---:|---:|---:|---:|---:|
| 2 | 11M | 6/12 | 23.24 | 23.23 | 1.000 [0.996, 1.003] |
| 4 | 7.8M | 12/12 | 42.52 | 33.57 | 0.791 [0.786, 0.792] |
| 16 | 5.72M | 26/36 | 58.14 | 47.07 | 0.809 [0.804, 0.930] |

The first two keys bypass %LOOKUP-CLASS-ENTRY. Its automatic T2 body
shrank from 1253 to 887 bytes. The entry no longer issues 50 MOVUPS
stores. The only call is the terminal SVREF failure handler, so the
suspended frame has no roots. With 16 classes, perf stat on CPU 5
reported 1410 to 1312 instructions per iteration (10M trips).

Process variation persists. In separate CPU 5 comparisons with
--pairs 7 --iterations 11000000 --sbcl-iterations 65000000, medians
for two, four and sixteen classes were 23.10, 33.49 and 63.74 vs
7.11, 7.58 and 8.24 in SBCL 2.6.10 (speed 3, safety 1, debug 0).

### Direct constant vector loads beyond slot 14 (eg2-y04r)

For a previously checked simple vector, T2 can encode slot 15 as
[base + 129] with a signed 32-bit displacement. It still uses the
short form for slot 14 and keeps indexed addressing if the displacement
would overflow. The first read still guards layout and length.

Against #1212 on Linux x86-64, objdump of %LOOKUP-CLASS-ENTRY showed
887 to 815 bytes and 256 to 232 instructions across the entire body.
A CPU 5 perf stat sample at 16 classes fell from 1312 to 1294 retired
instructions per trip. Repeating the eg2-g99v protocol gave inconclusive
timing at both widths. Four classes (12 pairs) went from 33.57 to
33.71 ns, ratio 1.005 [0.999, 1.014]. Sixteen (24 pairs) went from
47.23 to 46.38 ns, ratio 0.979 [0.927, 1.128]. Separate CPU 5
comparisons with optimized SBCL gave 33.79 vs 8.77 ns at four and
46.48 vs 8.23 ns at sixteen.

### Keep selection out of wide CLOS hit frames (eg2-4ub8)

Repeat the eg2-g99v protocol against 66be1e0ab on Linux x86-64 with
automatic T2. Both builds keep the first two classes on the direct path.

| Classes | Iterations | Faster pairs | Before | After | Paired ratio |
|---|---:|---:|---:|---:|---:|
| 2 | 11M | 6/12 | 23.26 | 23.20 | 1.000 [0.996, 1.003] |
| 4 | 7.8M | 12/12 | 33.60 | 31.27 | 0.930 [0.924, 0.935] |
| 16 | 5.72M | 20/24 | 60.03 | 44.84 | 0.748 [0.743, 0.960] |

At 16 classes both builds have separate timing clusters near 45 and
60 ns. The median moves between clusters. Do not assume a repeatable
25% gain. CPU 5 perf stat (10M trips) measured 1294 to 1272 instructions
per iteration at 16 classes and 822 on both builds at two.

Disassembly of the installed %DISPATCH-ONE and %SECONDARY-MISS shows
4206 to 2770 and 2271 to 971 bytes respectively. MOVUPS stores clearing
stack roots fell from 64 to 40 and 28 to 10. The cold helpers now own
the space for selection and cache updates. A miss pays an extra call.

Separate seven-pair CPU 5 runs (11M EGCL, 65M SBCL iterations) gave
23.32, 31.26 and 44.99 ns vs 7.11, 7.58 and 8.22 in SBCL 2.6.10
(speed 3, safety 1, debug 0) at two, four and sixteen classes.

### Reuse a checked vector read for a later store (eg2-hwoj)

Repeat the eg2-g99v fresh-pair protocol against eb88b8a69 on Linux
x86-64 with automatic T2. The two-class control uses the same counter
updates as the wider dispatchers, without their class history search.

| Classes | Iterations | Faster pairs | Before | After | Paired ratio |
|---|---:|---:|---:|---:|---:|
| 2 | 11M | 12/12 | 23.22 | 21.27 | 0.9156 [0.9147, 0.9215] |
| 4 | 7.8M | 12/12 | 31.33 | 30.10 | 0.957 [0.955, 0.962] |
| 16 | 5.72M | 17/24 | 44.70 | 44.21 | 0.991 [0.982, 0.999] |

For (incf (svref profile 7)), the read proves that profile is a
simple vector with at least eight slots. T2 can now use a fixed
displacement for the write. Where three private copies die at the
store, the original locations supply its operands. The SATB log
still sees the old word and the card barrier sees the new value.

In the installed code BENCH-ADD shrank from 3511 to 3137 bytes and
BENCH-DELTA from 3803 to 3426. CPU 5 perf stat (10M trips) measured
822 to 759, 1056 to 994 and 1272 to 1223 instructions per iteration.
The sixteen-class timing change is small relative to placement noise.

Separate seven-pair CPU 5 runs (11M EGCL, 65M SBCL iterations) gave
21.24, 29.99 and 44.42 ns vs 8.57, 7.59 and 8.24 in SBCL 2.6.10
(speed 3, safety 1, debug 0) at two, four and sixteen classes.

### Branch directly on a callable tag (eg2-7t4k)

The FUNCALL loop passes either #'bench-add or 'bench-add to the same
function. In the former case T2 can skip symbol resolution by branching
on the callable tag. The installed BENCH-METHOD shrank from 644 bytes
(133 instructions) to 612 (126). The conditional branch now consumes
the tag comparison flags directly. Symbol resolution and the guard at
the actual indirect call remain.

Linux x86-64, profiled bundles, automatic T2. Run dispatch.py with
--funcall function --iterations 160000000 or --funcall symbol
--iterations 6000000, --warm-batches 24 --pairs 1. Alternate order
over 12 fresh launches. Times are median process CPU ns per iteration.
Ratios use the median of paired times and a 10,000-draw bootstrap.

| Designator | CPU | Baseline | Before | After | Faster pairs | Ratio and 95% interval |
|---|---:|---|---:|---:|---:|---:|
| Function | 4 | 94574dd55 | 1.612 | 1.524 | 12/12 | 0.944 [0.938, 0.955] |
| Symbol | 4 | 94574dd55 | 43.71 | 44.48 | 5/12 | 1.013 [0.966, 1.050] |
| Function | 3 | SBCL | 2.103 | 1.525 | 11/12 | 0.724 [0.722, 0.730] |

SBCL 2.6.10 used speed 3, safety 1, debug 0 and --sbcl-iterations
175000000. Seven pairs within one process pair per designator on CPU 5
gave 1.53 vs 2.10 ns (EGCL vs SBCL) for functions and 43.74 vs 2.31 ns
for symbols. The latter still pays the resolver cost (eg2-mk71).

### Remember a missing symbol override (eg2-mk71)

Use the eg2-7t4k protocol against 4938cb171 with both bundles promoted
automatically. For --funcall symbol, measure 6M iterations on main and
45M on the candidate, using --baseline-iterations for the first binary
and --iterations for the second. Reverse those counts when reversing
launch order. The function control uses 160M on both. Each row uses
12 independent pairs on CPU 4, in ns per iteration.

| Designator | Before | After | Faster pairs | Ratio and 95% interval |
|---|---:|---:|---:|---:|
| Symbol | 45.27 | 6.00 | 12/12 | 0.137 [0.127, 0.184] |
| Function | 1.530 | 1.521 | 9/12 | 0.993 [0.991, 1.004] |

CPU 5 perf stat measured 1126 to 202 instructions per symbol iteration
(55M trips) and 58 on both builds for function objects. Seven pairs in
one process pair per designator on CPU 5 measured EGCL vs SBCL 2.6.10
(speed 3, safety 1, debug 0, 175M iterations) at 5.96 vs 2.31 ns for
symbols and 1.52 vs 2.10 for function objects.

The symbol loop repeatedly uses one user-defined name. A single cached
miss belongs to the session's helper table. Alternating names can evict
each other and positive helper matches still pay for lookup. Native
dispatch continues to read the current function cell on every miss.

### Catchable unbound designators (eg2-epv9)

Compare main 78782fcd7 with the resolver that reads the current binding
and keeps missing-function signaling in a separate Lisp function.
Use the profiled worker builds and dispatch.py as above, CPU 4, 24
warmup batches, 12 fresh process pairs in alternating order, one sample
per process. Both builds use 45M symbol or 160M function iterations.
Ratios are medians of paired CPU times with a 95% percentile bootstrap
interval (10,000 resamples, seed 1).

| Designator | Main ns | Candidate ns | Faster pairs | Ratio and interval |
|---|---:|---:|---:|---:|
| Symbol | 5.989 | 5.572 | 12/12 | 0.930 [0.925, 0.934] |
| Function | 1.525 | 1.527 | 6/12 | 1.000 [0.997, 1.008] |

The symbol case repeats one name with no helper override. The binding
itself is never cached. Tests exercise removal and redefinition separately.

### Inline symbol resolution (eg2-9k6j)

Compare ffc2aa633 with the checked x86-64 session probe. Repeat the
preceding dispatch.py procedure on CPU 4, increasing both symbol rows
to 120M iterations to clear the 200 ms timing floor. Function-object
rows remain at 160M. Both tiers emit the probe. These measurements
require automatic T2 promotion of the caller and callee.

| Designator | Main ns | Candidate ns | Faster pairs | Ratio and 95% interval |
|---|---:|---:|---:|---:|
| Symbol | 5.561 | 2.420 | 12/12 | 0.436 [0.385, 0.437] |
| Function | 1.530 | 1.525 | 8/12 | 0.997 [0.988, 1.006] |

Using separate homes for the resolver, probe and fallback grew the loop
frame from 112 to 128 bytes and slowed the function control to about
1.69 ns. Sharing their home restored the original frame size. A CPU 5
perf stat sample measured 197 to 103 instructions per symbol iteration
and 58 on both builds for function objects. The worker test checks
the installed T2 probe and exercises argument effects, allocation,
helper insertion, removal, redefinition and multiple values.

On CPU 5, dispatch.py with SBCL 2.6.10 (speed 3, safety 1, debug 0)
first and the candidate second used 175M iterations each, 24 warmup
batches and nine pairs per process pair. EGCL took 2.424 ns versus
SBCL's 2.310 for one repeated symbol and 1.524 versus 2.099 for a
function object. SBCL retired 68 and 57 instructions respectively.
Alternating symbols and positive helper lookups can still miss every
time and pay the extra probe cost. These numbers measure steady
repeated calls only.

### Two symbol misses per session (eg2-61rb)

Against 5a721a206, keep a second absent name in the ticket's CDR.
Probe it only after a mismatch. The first implementation branched
on a first-name hit and slowed repeated single-name calls by 9%.
The final layout falls through on the first match and puts the
second comparison after the successful binding lookup.

Use the preceding CPU 4 procedure with 12 fresh pairs after four
pilot pairs. Add dispatch.py --funcall two-symbols, which calls
two functions adding 3 and 4, checks 7n and waits for all three
definitions to reach T2. Use 3.5M iterations on main and 65M on
the candidate. For this row divide the reported iteration time by
two. Both calls share one helper table. The other rows retain 120M
symbol and 160M function iterations.

| Designator | Main ns/call | Candidate ns/call | Faster pairs | Ratio and 95% interval |
|---|---:|---:|---:|---:|
| Two symbols | 47.409 | 2.252 | 12/12 | 0.048 [0.031, 0.048] |
| One symbol | 2.422 | 2.323 | 12/12 | 0.961 [0.956, 0.963] |
| Function | 1.524 | 1.520 | 8/12 | 0.997 [0.995, 1.008] |

Two distinct misses now fit without allocating another object.
Cycling through three or more symbols can still evict on every call.

On CPU 5, nine pairs per process pair with 160M iterations each,
24 warmup batches and optimized SBCL 2.6.10 first gave the following
medians per call. The first run overlapped other validation. Keep both
runs because shared-host timing varied, particularly for two symbols.

| Workload | SBCL / EGCL ns, overlapping | SBCL / EGCL ns, separate | Separate paired EGCL/SBCL 95% interval |
|---|---:|---:|---:|
| Two symbols | 2.013 / 2.516 | 2.227 / 2.247 | [0.896, 1.125] |
| One symbol | 2.311 / 2.315 | 2.311 / 2.319 | [0.862, 1.005] |
| Function | 2.099 / 1.527 | 2.100 / 1.522 | [0.718, 0.729] |

Only the function-object comparison consistently favors EGCL.

### Symbol lookup in Alexandria CONJOIN (eg2-ieo7, eg2-hygn)

Use bench/arithmetic/designators.py with the pinned Alexandria ec09d23
source registry and profiled EGCL bundles. Each trial starts in a fresh
home and loads Alexandria before warmup. Its CONJOIN predicates all
succeed on 7. The driver checks the total and its own tier. This does
not imply that its closure or every predicate reached T2.

With --counts, promotion is disabled and the script counts whole-process
T1 entries to %LOOKUP-DESIGNATOR. Main 07e403182 made 1, 2, 30000,
40000 and 50000 lookups for 10000 invocations of one through five
user predicates by name. The same functions passed as objects made
none. Built-in symbols made one lookup per predicate per invocation
even at width one. In contrast, using the same T1 counter with the
pinned ASDF source and cached load forms, Alexandria took 0 and 0
lookups and Babel took 1 and 0. This targets callback workloads.

Run the following on Linux x86-64 with REG pointing at the absolute
build/babel-ports/ocicl directory. OLD and NEW are the two bundles.

```sh
taskset -c 4 python3 bench/arithmetic/designators.py "$REG" "$OLD" "$NEW" --widths 3 --iterations 1500000 --pairs 7
taskset -c 5 python3 bench/arithmetic/designators.py "$REG" sbcl --widths 3 --sbcl-iterations 50000000 --pairs 7
```

Times are median process CPU ns per three-predicate invocation.
Alternate EGCL launch order. Ratios are median paired times with
95% percentile intervals from 10000 bootstrap resamples, seed 1.
SBCL 2.6.10 used speed 3, safety 1 and debug 0. All drivers and user
predicates are undeclared. SBCL ran separately with longer loops.

| Predicates | Main | Candidate | Paired ratio [95%] | SBCL |
|---|---:|---:|---:|---:|
| User symbols | 463.24 | 410.55 | 0.886 [0.871, 0.944] | 7.87 |
| Function objects | 260.62 | 262.16 | 1.001 [0.991, 1.014] | 6.30 |
| Built-in symbols | 226.45 | 182.00 | 0.802 [0.660, 0.809] | 7.66 |

Warmup CPU ms (main / candidate / SBCL) was 443 / 419 / 1.24,
395 / 383 / 1.03 and 362 / 357 / 1.20 respectively. EGCL warms until
driver promotion plus another 100000 trips. SBCL warms 120000 trips.
The loop cost includes the rest-argument closure and APPLY. The large
remaining gap even for function objects is tracked in eg2-ulzo.

### Binary real comparisons in CONJOIN (eg2-v5qf, eg2-ulzo)

Repeat the three-predicate EGCL comparison above with 379110ce6 as
main and 2M invocations per process. Each user predicate compares its
argument with a small integer using >. On main the T2 body for CHECK-1
loaded a linkage slot and called the variadic function. In a separate
perf record at 2000 Hz on the object workload, data::exact accounted
for 1142 of 6901 samples and code::arithmetic for 1019 more. The JIT
dump also located 463 samples in %ORDERED and %> combined. The driver
and predicates reached T2. No T2 body for the anonymous CONJOIN
closure was identified.

Both tiers now branch around the general numeric helper for two
fixnums. CHECK-1 emitted this sequence on Linux x86-64, comparing
the literal against the input because 1 < x is equivalent to x > 1.

```asm
mov    %esi,%eax
or     %edx,%eax
test   $0x1,%al
je     0x86
# General real comparison and condition transfer on a tag miss
# ...
0x86: cmp %rdx,%rsi
0x89: jge 0xa2
```

| Predicates | Main ns | Candidate ns | Paired ratio [95%] | Warmup CPU ms, main / candidate |
|---|---:|---:|---:|---:|
| User symbols | 408.72 | 215.91 | 0.530 [0.515, 0.532] | 464 / 370 |
| Function objects | 260.71 | 76.13 | 0.293 [0.289, 0.298] | 386 / 324 |
| Built-in symbols | 182.09 | 175.48 | 0.966 [0.948, 0.977] | 367 / 352 |

All seven pairs improved in each case. The built-in predicates do
not use the same user-defined comparison bodies. Do not attribute
that small change to the same instruction sequence. The preceding
SBCL control is still much faster. In a follow-up 2593-sample object
run, packet combination, capture and list extension alone accounted
for 708, 303 and 235 samples. GC pause logs during that interval
totaled 61.7 ms out of 1.35 seconds of process CPU time. The pauses
are elapsed times, not an exclusive CPU attribution.

### Forwarding a singleton rest list (eg2-ojbm)

Repeat the preceding width-3 CONJOIN test on CPU 4 with
`--widths 3 --iterations 7000000 --pairs 7`, comparing 36492ca03 and
the shared front end's guarded APPLY path. Each row measures one
successful invocation of all three predicates. The driver reached T2.
The tier of the anonymous closure was not independently established.

| Designator | Before ns | After ns | Paired after/before, median [95% bootstrap CI] |
|---|---:|---:|---:|
| Function objects | 74.97 | 31.61 | 0.419 [0.388, 0.422] |
| User symbols | 227.69 | 179.22 | 0.839 [0.766, 0.906] |
| Built-in symbols | 192.95 | 139.97 | 0.734 [0.686, 0.783] |

All seven pairs improved in each row. EGCL checks the current list
on every APPLY and passes a sole argument through the ordinary call
ABI. Entry still builds the rest list. In a separate 40M object run,
save_rest and pop_value accounted for 543 of 2421 cycle samples.

For comparison, disassembling the same object closure on SBCL 2.6.10
(speed 3, safety 1, debug 0) shows stack argument copies from a saved
context and count, indirect calls and a final jump to TAIL-CALL-CALL.
After 100,000 warm-up calls, TIME reported zero bytes consed across
50M calls of the closure, including the driver. This excludes creation
of the closure. The earlier SBCL timing remains the comparison control.

### Keeping the first rest argument in a positional slot (eg2-azuv)

Same width-3 protocol and CPU as above, comparing d9b4c7c48 and a
build that keeps one argument in a GC-tracked home when all uses of
the rest list are private copies for APPLY. The benchmark driver
reached T2. The anonymous closure's tier was not measured separately.

| Designator | Before ns | After ns | Paired after/before, median [95% bootstrap CI] | Faster pairs |
|---|---:|---:|---:|---:|
| Function objects | 33.05 | 19.53 | 0.593 [0.585, 0.599] | 7/7 |
| User symbols | 178.50 | 153.63 | 0.861 [0.746, 0.930] | 7/7 |
| Built-in symbols | 141.79 | 126.40 | 0.888 [0.807, 0.983] | 6/7 |

The function-object case still takes about 3.1 times the earlier
optimized SBCL control. Separate 40M object runs on CPU 5 with
EGCL_GC_TRACE and perf sampling over the timed interval recorded
152 pauses before and zero after. A pause count cannot establish
bytes allocated. The new profile has 453 of 1360 samples in packet
prepare, capture, reserve_packet and restore. Neither save_rest nor
pop_value appeared in the samples.

This covers required parameters followed by &rest with room for
one more register argument. Zero and multiple arguments still use
ordinary APPLY dispatch. Larger tails are materialized. Observed,
reassigned or captured rest lists keep their original representation.

A first version rebuilt the peeled cons for multi-argument APPLY,
slowing two-argument CONJOIN. The final version seeds the outgoing
packet directly with the first argument when the suffix is nonempty.
Repeat with `--arguments N --widths 3 --pairs 7 --iterations 2000000`
on CPU 5. These function-object controls pass 7 in every position.
Predicates test the first position or return T for zero arguments.

| Arguments | Before ns | After ns | Paired after/before, median [95% bootstrap CI] | Faster pairs |
|---|---:|---:|---:|---:|
| 0 | 62.83 | 56.11 | 0.897 [0.871, 0.900] | 6/7 |
| 2 | 95.42 | 81.08 | 0.852 [0.838, 0.857] | 7/7 |
| 8 | 238.16 | 227.53 | 0.962 [0.957, 0.968] | 7/7 |

### Indirect returns across joins (eg2-d1ub)

Compare 77718e460 and the direct return path on Linux x86-64 with
profiled builds and pinned Alexandria, using the same width-3 protocol.
After a successful indirect call, ordinary assigned T2 can emit CLC,
LEA, POP, RET directly. T1 jumps over a verified 25-byte restore for
after-call recovery. A forced exit verifies all 130 returned values.

| Three predicates | Before ns | After ns | Paired after/before, median [95% bootstrap CI] | Faster pairs |
|---|---:|---:|---:|---:|
| Function objects | 19.31 | 16.18 | 0.846 [0.822, 0.908] | 6/7 |
| User symbols | 148.95 | 138.98 | 0.921 [0.913, 0.946] | 6/7 |
| Built-in symbols | 125.81 | 129.27 | 1.004 [0.944, 1.089] | 3/7 |

The built-in result is inconclusive. A separate 40M function-object
profile had no packet helper in 1174 samples. The driver reached T2,
but EXPLAIN-OPTIMIZATION reported the closure as untracked.

To verify promotion of the actual forwarding function, use a single
predicate with a named intermediary. The timed call is (relay fn 7).

```lisp
(defun relay (fn &rest args) (apply fn args))
```

```sh
taskset -c 4 python3 bench/arithmetic/designators.py "$registry" "$before" "$after" sbcl \
  --relay --iterations 12000000 --sbcl-iterations 50000000 --pairs 7
```

Both EXERCISE and RELAY were in T2 before and after measurement.
All seven pairs improved, from 8.03 to 4.62 ns (paired ratio 0.578,
95% bootstrap interval [0.538, 0.599]). SBCL 2.6.10 at speed 3,
safety 1, debug 0 took 3.37 ns. Its 45-byte RELAY jumps to
TAIL-CALL-CALLABLE-VARIABLE. EGCL still calls and returns.

### Tracking lifted code (eg2-j8l3)

With two or more predicates the designators harness now waits for
both EXERCISE and its CONJOIN closure to reach T2. The closure_tier
column records the final tier. Use --allow-untracked only for older
builds, and check which rows report NIL. A one-predicate CONJOIN
returns its input, so there is no closure to check.

```sh
taskset -c 4 python3 bench/arithmetic/designators.py "$registry" "$before" "$after" \
  --allow-untracked --widths 3 --iterations 7000000 --pairs 7
taskset -c 5 python3 bench/arithmetic/designators.py "$registry" sbcl --widths 3 --pairs 7
```

All 21 rows on b1c872fb0 reported an untracked closure. All 21 new
rows reported tier 2. The driver reached T2 in both builds. SBCL
2.6.10 used speed 3, safety 1, debug 0 and 50M iterations separately.

| Designator | Before ns | After ns | SBCL ns | Paired after/before, median [95% bootstrap CI] |
|---|---:|---:|---:|---:|
| Function objects | 15.93 | 12.86 | 6.30 | 0.810 [0.776, 0.820] |
| User symbols | 136.18 | 137.28 | 7.87 | 0.998 [0.968, 1.063] |
| Built-in symbols | 124.49 | 120.37 | 7.69 | 0.976 [0.952, 0.977] |

Function objects improved in every pair. User symbol timing was
inconclusive. The extra promotion and stricter warm-up condition cost
time. Median warm-up process CPU across all rows rose from 333 to
384 ms. This includes the driver's warm-up calls and worker activity.

A separate 40M function-object profile attributed 419 samples to
`T2:ALEXANDRIA::CONJOIN/LOCAL-0`. Its 6010-byte body reserves 576
bytes and uses 33 MOVUPS stores to clear frame slots at entry.

### Compact closure frames (eg2-6r34)

Compare 0cfa101d0 and the same compiler with temporary slot reuse
enabled for captured &rest bodies. Use the preceding width-3 command
without --allow-untracked. Both driver and closure reached T2 on all
42 runs. The GC still scans a fully initialized frame. T1 and the
retained Core now share the compact numbering, including type facts.

| Designator | Before ns | After ns | Paired after/before, median [95% bootstrap CI] | Faster pairs |
|---|---:|---:|---:|---:|
| Function objects | 12.87 | 11.01 | 0.860 [0.845, 0.864] | 7/7 |
| User symbols | 136.51 | 129.52 | 0.943 [0.932, 0.949] | 7/7 |
| Built-in symbols | 120.67 | 112.83 | 0.926 [0.920, 1.131] | 5/7 |

The built-in result is inconclusive. Median warm-up CPU over the
21 rows per build was 373 ms before and 386 ms after. The preceding
optimized SBCL object control was 6.30 ns.

The T1 and T2 CONJOIN/LOCAL-0 disassemblies both went from
`sub $0x240,%rsp` and 33 MOVUPS clears to `sub $0xf0,%rsp` and
12 clears. A separate (lambda (&rest xs) (apply fn xs)) dropped
from 176 to 112 bytes and eight to four MOVUPS clears in both tiers.
These measurements include the changed code layout.

The unchanged named --relay control on CPU 4 (12M calls, seven
pairs) measured 4.65 and 4.62 ns, ratio 1.020 [0.987, 1.042].

### Indirect tail jumps (eg2-bd98)

On x86-64 Linux, compare 7f511055e with the tail-jump build using
profiled loop-worker bundles. Run on CPU 4 with fresh processes,
alternating order, seven pairs. Use designators.py with the same
Alexandria registry for both builds. The fixed relay is
`(defun relay (fn x) (funcall fn x))`. The ranged relay uses &rest and
APPLY. No type declarations. EGCL uses automatic promotion, with tier
checks for the driver and either the relay or the lifted closure.
Use SBCL 2.6.10, speed 3, safety 1, debug 0.

```sh
taskset -c 4 python3 bench/arithmetic/designators.py "$REGISTRY" "$BASE" "$NEW" sbcl --fixed-relay --iterations 30000000 --sbcl-iterations 50000000 --pairs 7
taskset -c 4 python3 bench/arithmetic/designators.py "$REGISTRY" "$BASE" "$NEW" --relay --iterations 12000000 --pairs 7
taskset -c 4 python3 bench/arithmetic/designators.py "$REGISTRY" "$BASE" "$NEW" --widths 3 --iterations 7000000 --pairs 7
```

| Workload | Before ns | After ns | Paired median ratio [95% bootstrap CI] | Faster pairs |
|---|---:|---:|---:|---:|
| Fixed relay | 3.43 | 3.14 | 0.915 [0.896, 0.950] | 7/7 |
| Ranged relay | 4.73 | 4.85 | 1.011 [1.002, 1.036] | 1/7 |
| CONJOIN objects | 10.95 | 10.75 | 0.978 [0.972, 0.992] | 6/7 |
| CONJOIN user symbols | 128.94 | 131.82 | 1.023 [1.011, 1.038] | 1/7 |
| CONJOIN built-in symbols | 112.13 | 112.65 | 1.013 [0.992, 1.022] | 3/7 |

SBCL measured 2.55 ns on the fixed relay. Median warmup CPU for that
test was 295 ms before, 302 ms after and 0.56 ms for SBCL. Ranged
relay warmup was 301 and 302 ms. Across the CONJOIN trials it was
365 and 369 ms.

The fixed T2 path replaces CALL, JC and the normal return with
LEA, POP and JMP through [RAX+5]. There is a poll check before argument
setup. Ranged calls also compare the incoming count at [RSP] against
six and retain a mapped fallback. A 250,000-step indirect recursion
test returns five values. The bounded stack matters independently of
the small timing differences. Track ranged and symbol costs in eg2-8b0c.

In a separate placement control shift the candidate's live Helper
installation by 16 bytes, leaving the baseline unchanged. Jitdump
confirmed offset 16 instead of zero in a unary FUNCALL probe. Across
seven more fixed-relay pairs the medians were 3.34 and 3.14 ns, paired
ratio 0.929 [0.921, 0.972], faster in all seven. The other rows use
default placement only.

### Session symbol cache (eg2-8b0c)

Repeat the width-3 CONJOIN procedure on CPU 4 with 6b6465bd2 as BASE,
adding sbcl after "$NEW". Use 7M trips per EGCL process and 50M for
SBCL 2.6.10 (speed 3, safety 1, debug 0), seven alternating pairs.
The Lisp code is undeclared. Verify the EGCL driver and closure both
reach T2. Times include all three calls.

| Predicates | Before ns | After ns | Paired ratio [95%] | SBCL ns | Warmup CPU ms before / after / SBCL |
|---|---:|---:|---:|---:|---:|
| User symbols | 140.16 | 14.76 | 0.106 [0.099, 0.113] | 8.36 | 397 / 341 / 1.24 |
| Function objects | 10.74 | 10.74 | 0.997 [0.982, 1.027] | 6.32 | 353 / 349 / 1.03 |
| Built-in symbols | 112.44 | 15.99 | 0.142 [0.137, 0.144] | 7.69 | 375 / 348 / 1.19 |

Both symbol workloads improved in seven of seven pairs. Shared-host
timing varied, particularly for the baseline. In a separate T1 control
use `--counts --widths 3 5` without SBCL. Across 10,000 trips the number
of %LOOKUP-DESIGNATOR entries dropped from 30,000 to 3 and 50,000 to 5
for both symbol modes. Object calls remained at zero.

A two-name cache evicts every time on a three-name rotation. The new
probe checks the recent ordinary name first. The other path compares
keys in a traced vector and loads the associated helper on a hit.
An empty helper slot directs execution back to the ordinary cell read.
From the installed T2 CONJOIN/LOCAL-0 body, with R11 holding the vector
and RAX the name, the first two comparisons are

```asm
396 cmp  0x9(%r11),%rax
39a jne  0x3a2
39c mov  0x41(%r11),%r11
3a0 jmp  0x3ef
3a2 cmp  0x11(%r11),%rax
3a6 jne  0x3ae
3a8 mov  0x49(%r11),%r11
3ac jmp  0x3ef
```

Six probes grow this closure from 5917 to 6859 bytes in T2 and
6112 to 7054 in T1. Wider rotations can still thrash (eg2-smqo).

Run dispatch.py BASE NEW --funcall MODE --iterations 160000000 --pairs 9
on CPU 4. These controls reuse processes. Median paired ratios were
0.990 [0.870, 0.998] for symbol, 1.065 [0.879, 1.087] for two-symbols
and 0.959 [0.749, 0.993] for function. The two-symbol median rose from
2.27 to 2.43 ns per call. Its interval is inconclusive.

Shift the live Helper installation by 16 bytes for the candidate
only, leaving BASE at zero. Jitdump confirmed both placements in
CONJOIN/LOCAL-0. Across five pairs of 3M trips the ratios were 0.119
[0.105, 0.230] for user symbols and 0.144 [0.119, 0.154] for built-ins.
Objects slowed to 1.078 [1.039, 1.137] in this comparison.
Shifting both builds by 16 bytes and repeating just the object row
with 28M trips and seven pairs measured 11.16 vs 11.38 ns, ratio
1.022 [1.006, 1.037]. The default placement was neutral. The shared
host and different code sizes limit attribution.

### Indexed session lookup (eg2-smqo)

On x86-64 Linux compare 0fdcb128f with the indexed probe, both built
with `compiler/bootstrap/build-cold.sh --bundle --profile --preload tests/asdf/loop-worker.lisp`.
Use Alexandria f283e25 and fresh processes with alternating build order.

```sh
taskset -c 4 python3 bench/arithmetic/designators.py "$REGISTRY" "$BASE" "$NEW" sbcl \
  --widths 8 12 --iterations 1500000 --sbcl-iterations 7000000 --pairs 3
taskset -c 4 python3 bench/arithmetic/designators.py "$REGISTRY" "$NEW" \
  --counts --widths 8 12 13 --iterations 10000
```

Median process CPU ns per complete conjunction, after automatic T2
promotion of both driver and closure. SBCL 2.6.10 used speed 3, safety 1,
debug 0. The range shows the smallest and largest paired NEW/BASE ratio.
Three pairs on a shared host give limited precision.

| Inputs | BASE | NEW | SBCL | Ratio range |
|---|---:|---:|---:|---:|
| 8 symbols | 2041.94 | 122.44 | 51.77 | 0.059–0.060 |
| 8 functions | 80.80 | 81.15 | 44.01 | 0.996–1.014 |
| 12 symbols | 3253.28 | 203.25 | 77.04 | 0.062–0.063 |
| 12 functions | 126.49 | 125.03 | 68.22 | 0.970–1.039 |

With promotion disabled, %LOOKUP-DESIGNATOR entries fell from 80,000
to 8 and 120,000 to 12. At 13 names the new cache still missed 130,000
times. All function-object controls had zero lookups. For widths above
seven the driver passes 17 so every predicate runs. The built-in set
only has five distinct names and is skipped above that width.

Jitdump shows six copies of the probe in CONJOIN/LOCAL-0. The T2 body
shrank from 6880 to 6664 bytes and T1 from 7117 to 6901. The ticket
costs ten more traced vector slots per session. Two direct comparisons
and the recent ordinary name cover the common three-name case. The
remaining comparisons use RCX as a bounded index after argument homing.
The loop has no calls or safepoints and ordinary hits reload the binding.

With `--widths 3 --iterations 5000000 --pairs 5` on CPU 3 and EGCL only,
median times were 36.21 to 35.32 ns for user symbols, 39.07 to 37.88 for
built-ins and 26.62 to 26.56 for objects. With `dispatch.py BASE NEW
--funcall MODE --iterations 100000000 --pairs 7` on CPU 6, the symbol,
two-symbols and function controls measured 10.19 to 10.20, 21.50 to
20.75 and 6.00 to 6.01 ns. Treat small changes as inconclusive.

Repeat with the Helper install offset in runtime/src/code/helpers.rs set
to 16 in both builds. Jitdump confirmed both T2 entry offsets. Over
three pairs of 1M trips on CPU 4 the eight-name median went from 1899.89
to 125.20 ns, paired ratios 0.065–0.066. Eight function objects went
from 82.96 to 81.26 ns. The three-object control on CPU 5 (five pairs,
7M trips) measured 27.22 to 26.53 ns. Track larger rotations in eg2-9k7b.

### Paired symbol lookup on Linux x86-64 (eg2-umkt, eg2-ewxx)

Baseline b6ed0dac3, Alexandria f283e25. Build both versions with
`compiler/bootstrap/build-cold.sh --bundle --profile --preload tests/asdf/loop-worker.lisp`.
Use separate paths for BASE and NEW. Each trial creates a new process.
The harness alternates build order and checks the result, driver tier
and closure tier. Times below are process CPU ns per complete conjunction.

A rejected experiment shared a single local leaf across the six resolver
sites in CONJOIN/LOCAL-0. Jitdump and objdump showed six CALLs to offset
0x110c. The body shrank from 6,664 to 5,259 bytes. All twelve paired
symbol trials at widths 2, 3, 8 and 12 slowed down. At width eight the
paired ratios were 1.042–1.074. Keep the hot lookup inline. SBCL 2.6.10
generated a 357-byte closure including calls to SB-VM::CALL-SYMBOL.

The revised loop leaves the last ordinary name and the first two vector
slots on their existing paths. It checks the remaining ten keys in pairs.
Only an odd hit increments ECX by one before the helper load. A full miss
executes five loop branches instead of ten. Each site grows by ten bytes,
bringing the installed closure to 6,724 bytes. T1 and T2 use the same probe.

```sh
taskset -c 4 python3 bench/arithmetic/designators.py "$REGISTRY" "$BASE" "$NEW" \
  --widths 8 12 3 --iterations 5000000 --pairs 3
taskset -c 4 python3 bench/arithmetic/designators.py "$REGISTRY" sbcl \
  --widths 8 12 3 --sbcl-iterations 7000000 --pairs 3
taskset -c 8 python3 bench/arithmetic/designators.py "$REGISTRY" "$BASE" "$NEW" \
  --counts --widths 8 12 --iterations 500000 --pairs 3
```

Medians over three pairs at each placement. For the second placement,
change the final Helper install offset in runtime/src/code/helpers.rs
from 0 to 16 for both builds. Jitdump confirmed both entry offsets for
the driver and closure. The ranges are paired NEW/BASE extrema. SBCL
used speed 3, safety 1 and debug 0 in the earlier leaf comparison.

| Inputs | T2 BASE | T2 NEW | Ratio at 0 | T2 BASE +16 | T2 NEW +16 | Ratio at 16 | SBCL |
|---|---:|---:|---:|---:|---:|---:|---:|
| 3 symbols | 14.99 | 14.83 | 0.974–1.039 | 15.39 | 15.37 | 0.472–1.046 | 7.94 |
| 8 symbols | 50.87 | 48.90 | 0.954–0.965 | 50.14 | 49.37 | 0.971–0.999 | 21.56 |
| 12 symbols | 83.04 | 82.12 | 0.974–0.993 | 82.66 | 81.39 | 0.961–0.985 | 32.49 |
| 8 functions | 33.35 | 32.87 | 0.981–0.990 | 33.25 | 33.11 | 0.996–2.024 | 18.58 |
| 12 functions | 52.42 | 52.83 | 0.976–1.751 | 52.74 | 55.44 | 0.992–1.157 | 29.17 |

The eight- and twelve-symbol samples favor pairing at both offsets.
With promotion disabled on CPU 8, T1 medians went from 110.63 to 104.47
and 170.80 to 164.68 ns respectively. The resolver recorded eight and
twelve slow lookups per process. Three symbols do not exercise the loop.
Function-object controls bypass it and show substantial placement and
host noise, including a slower twelve-object median at +16. Retain the
outliers. The sample is too small to infer an overall application speedup.

### Short assigned frame moves (eg2-sf1u)

Repeat the paired symbol lookup experiment above against 8b0f9b10e,
including both placements, with the same Linux x86-64 setup. The
installed Alexandria closure at PC +0xcc loads RDX from [RBP-24]
using `48 8b 55 e8` in place of `48 8b 95 e8 ff ff ff`. The frame
layout and root maps are unchanged. Poll saves, reloads and primary
return stores retain their verified widths. Jitdump confirms 6,724 to
6,514 bytes for CONJOIN/LOCAL-0 and 1,217 to 1,148 for EXERCISE at
both offsets. The final frame bounds check produced byte-identical
driver and closure text to the measured candidate at offset zero.

Median CPU ns per conjunction, three alternating pairs per placement.
The last column covers the full range of six paired candidate/base ratios.

| Inputs | Base | Short | Base +16 | Short +16 | Ratio range |
|---|---:|---:|---:|---:|---:|
| 3 symbols | 14.80 | 14.68 | 15.60 | 15.23 | 0.960–1.014 |
| 8 symbols | 48.29 | 47.66 | 48.83 | 47.67 | 0.969–0.988 |
| 12 symbols | 81.64 | 79.21 | 79.66 | 79.14 | 0.949–1.027 |
| 8 functions | 32.96 | 32.65 | 33.65 | 32.78 | 0.958–1.000 |
| 12 functions | 51.25 | 52.29 | 54.84 | 55.13 | 0.962–1.808 |

The size reduction is clear. Speed differences are small on this
shared host. Twelve function objects had slower medians and large
outliers. Optimized SBCL remains faster on these conjunctions.

On CPU 8, `bench/arithmetic/loop.py BASE NEW --pairs 9` at its default
1.25 billion iterations showed 657 to 633 bytes for ACCUMULATE-STEP.
Wall ratios and bootstrap 95% intervals were 1.0007 [0.9985, 1.0038]
and 0.9999 [0.9992, 1.3755] at +16. An earlier five-pair run was
1.0029 [1.0020, 1.7305]. Treat the loop as inconclusive. With SBCL
as BASE the three-pair ratio was 0.1490 [0.1489, 0.1494] on this
undeclared arithmetic loop. That advantage predates the encoding change.

### Repeated list reads on Linux x86-64 (eg2-mhin, eg2-28xh)

Against 92e1f76d5, compile the same profile images and use the placement
control described above. The driver builds a list of integers from −40
through 59 once per sample. Each walk adds the CAR and follows the CDR
of every node. The input and accumulator have no type declarations.
Check the sum and the tier of both the driver and the walker before
and after each timed call.

```sh
taskset -c 4 python3 bench/arithmetic/local.py "$BASE" "$NEW" --sum-list --cpu --iterations 4000000 --pairs 7
taskset -c 4 python3 bench/arithmetic/local.py sbcl "$NEW" --sum-list --cpu --iterations 4000000 --pairs 7
taskset -c 8 python3 bench/arithmetic/local.py "$BASE" "$NEW" --sum-list --cpu --iterations 2000000 --pairs 3 --t1
```

Jitdump and objdump show the loop body in automatically promoted
WALK-LIST. The original code tested RDI twice with MOV, AND, CMP and
JNE. The second test disappears because the normal path to CDR has
already passed CAR's check on the same SSA value. The first uses LEA
and TEST, preserving RDI for the error handler.

```asm
lea    -0x1(%rdi),%r11d
test   $0xf,%r11b
jne    type_error
mov    -0x1(%rdi),%rbx
# checked fixnum addition with a generic fallback
mov    0x7(%rdi),%rdi
```

The walker shrinks from 591 to 571 bytes. T1 stays at 720. SBCL 2.6.10
with speed 3, safety 1 and debug 0 reports 70 bytes, including one
LEA/TEST and a call to GENERIC-+. That size excludes the shared callee.

Median process CPU ns per 100-element walk and bootstrap intervals for
the median of paired time ratios follow. Offsets are within the page.

| CPU | Comparison | Base | New | New/base and 95% interval |
|---|---|---:|---:|---|
| 4 | T2 at 0 | 93.68 | 93.25 | 0.9968 [0.9937, 0.9983] |
| 4 | T2 at 16 | 94.00 | 93.71 | 0.9967 [0.9957, 0.9990] |
| 4 | SBCL vs new T2 | 93.95 | 93.15 | 0.9915 [0.9799, 0.9960] |
| 8 | SBCL vs new T2 | 162.64 | 109.43 | 0.6913 [0.6074, 0.6922] |
| 8 | T1 control | 181.62 | 176.85 | 0.9626 [0.9490, 0.9737] |

CPU 8 was particularly noisy. Even the unchanged T1 path moved by
several percent. Treat the CPU 4 timings as near parity. The clearest
effect is fewer instructions in the installed loop.

Alexandria f283e25 CONJOIN/LOCAL-0 loses three checks (10 to 7) and
shrinks from 6,514 to 6,442 bytes. Reuse alone slowed eight-symbol
calls in six of six trials. With the shorter remaining guards,
`designators.py` on CPU 4 with widths 3 and 8, 5M iterations and
three pairs per offset gave eight-symbol paired ratios 0.987–1.004
and eight-object ratios 0.985–1.010. Three built-in symbols at +16
went from 15.40 to 15.93 ns, paired ratios 0.954–1.058. There is no
clear overall throughput change in this workload.

### T2 NIL exits in list walks

Use the same setup as the preceding WALK-LIST comparison. BASE is
the #1256 bundle, NEW includes #1257's compiler messages and the
NIL layout change. Neither run invokes COMPILE-FILE. Repeat the
first pair with the Helper installation offset set to 16 in both
builds. Check actual offsets and bytes in jitdump.

```sh
for base in "$BASE" sbcl; do
    for extra in "" --typed; do
        taskset -c 4 python3 bench/arithmetic/local.py "$base" "$NEW" \
            --sum-list --cpu --iterations 4000000 --pairs 7 $extra
    done
done
```

Both systems get eight warmup rounds of 3,000 walks with 100 ms
between rounds. The driver verifies automatic T2 promotion of the
walker and its caller before timing. Each result below is median
process CPU ns per 100-element walk, with the paired median ratio
and bootstrap 95% interval. SBCL 2.6.10 uses speed 3, safety 1 and
debug 0. EGCL retains its normal checks. The typed variant declares
XS a LIST, TOTAL a FIXNUM and asserts FIXNUM on each CAR with THE.

| Baseline | Variant | Base | New | New/base and 95% interval |
|---|---|---:|---:|---|
| Previous T2 | Undeclared | 93.39 | 92.20 | 0.9895 [0.9884, 0.9907] |
| Previous T2 | Undeclared, offset 16 | 94.19 | 92.16 | 0.9821 [0.9747, 0.9901] |
| SBCL | Undeclared | 93.96 | 91.51 | 0.9743 [0.9708, 0.9778] |
| Previous T2 | Typed | 92.95 | 93.10 | 1.0046 [0.9907, 1.0102] |
| SBCL | Typed | 92.47 | 92.18 | 0.9968 [0.9846, 0.9972] |

Moving just the return block out of the way gave 0.9984
[0.9966, 1.0005]. Rotating the loop also lets the poll and NIL
comparison follow CDR directly. An initial jump still takes the
empty list through the check before CAR. The installed hot path ends in

```asm
mov    0x7(%rdi),%rdi
cmpb   $0x0,0x157(%r15)
jne    poll_slow
cmp    0x20(%r15),%rdi
jne    body                  # 75 b6
```

T2 shrinks from 571 to 570 bytes undeclared and 801 to 797 typed.
T1 stays at 720 and 1,143 bytes respectively. SBCL reports 70 and
55 bytes. The typed T2 loop still has four fixnum tests per trip
versus one in SBCL. The typed timings give no clear improvement over
previous T2. These small differences on a shared host describe this
kernel only.

### Carry successful fixnum tests across a branch

Repeat the preceding `--sum-list --typed` runs against 820ea6f17
and SBCL 2.6.10 on CPU 4 with the same warmup, safety, input and
seven pairs. The compiler now uses the non-NIL edge of a FIXNUM-TEST
to prove the original SSA operand is a fixnum. This proves both
operands of the addition. The element passed THE and the accumulator
is either the initial zero or a previously checked sum.

In the installed T2 loop, the two tests immediately before ADD are
gone. The remaining checks enforce the element and accumulator types.
Keep JO because a generic addition can return a bignum on overflow.

```asm
mov    -0x1(%rdi),%rsi
test   $0x1,%sil
jne    element_error
add    %rsi,%rbx
jo     overflow
test   $0x1,%bl
jne    sum_error
mov    0x7(%rdi),%rdi
```

T2 shrinks from 797 to 777 bytes. T1 stays at 1,143. The offset
control again changes both Helper installs, confirmed with jitdump.
Median process CPU ns per 100-element walk and paired ratios follow.

| Baseline | Offset | Base | New | New/base and 95% interval |
|---|---:|---:|---:|---|
| Previous T2 | 0 | 92.41 | 91.68 | 0.9927 [0.9760, 0.9940] |
| Previous T2 | 16 | 92.28 | 92.26 | 0.9994 [0.9851, 1.0016] |
| SBCL | EGCL at 0 | 92.43 | 91.65 | 0.9923 [0.9904, 0.9969] |

The smaller loop saves two conditional branches per element. The
shifted timings include parity, so a speedup across placements
remains unproven.

### Use the overflow edge for a full-width FIXNUM result assertion

Using the same CPU 4 setup as above, compare 9619d73e3 with the
new compiler and with SBCL 2.6.10 (speed 3, safety 1, debug 0).
Warm both implementations for eight rounds of 3,000 reductions
before timing. EGCL automatically promotes both the driver and
reduction. The SIMPLE-VECTOR and LIST contain the same 100 values
from -40 through 59. Both loops declare a FIXNUM accumulator and
assert FIXNUM on each element.

```sh
for base in "$BASE" sbcl; do
    taskset -c 4 python3 bench/arithmetic/local.py "$base" "$NEW" \
        --sum-vector --typed --cpu --iterations 10000000 --pairs 7
    taskset -c 4 python3 bench/arithmetic/local.py "$base" "$NEW" \
        --sum-list --typed --cpu --iterations 4000000 --pairs 7
done
```

Repeat the EGCL pairs with both Helper installation offsets set to
16 bytes and confirm the entry addresses with jitdump. Median CPU
ns per reduction and bootstrap intervals for paired ratios follow.

| Kernel | Baseline | Base | New | New/base and 95% interval |
|---|---|---:|---:|---|
| Vector | Previous T2 | 44.50 | 36.72 | 0.8252 [0.8018, 0.8312] |
| Vector | Previous T2 shifted | 44.82 | 37.82 | 0.8444 [0.8433, 0.8452] |
| Vector | SBCL | 32.21 | 36.73 | 1.1443 [1.1382, 1.1466] |
| List | Previous T2 | 92.43 | 92.27 | 0.9987 [0.9946, 1.0035] |
| List | Previous T2 shifted | 92.29 | 92.20 | 0.9983 [0.9966, 1.0026] |
| List | SBCL | 92.45 | 92.17 | 0.9971 [0.9949, 0.9987] |

The installed T2 vector loop now has this hot path.

```asm
mov    0x9(%r9,%rdi,4),%rsi
test   $0x1,%sil
jne    element_error
add    %rsi,%rbx
jo     overflow
add    $0x2,%rdi
cmpb   $0x0,0x157(%r15)
jne    poll_slow
cmp    %r8,%rdi
jl     body
```

The extra TEST and JNE after JO disappear. Overflow still calls
the integer helper and delivers the actual bignum to the original
failure path. T2 shrinks from 1,292 to 1,282 bytes for the vector and
777 to 767 for the list. T1 remains at 1,708 and 1,143 bytes.
SBCL reports 61 and 55 bytes. Its vector loop has one element tag
check and one overflow branch too, with no per-iteration poll in
the disassembly. The measurements isolate the effect of moving the
result check in EGCL. They do not isolate the cost of polling or
explain the full difference from SBCL. Only the vector improved
consistently over previous T2.

### Pairing checked vector iterations (eg2-bqaw)

On Linux x86-64, compare the previous automatic T2 (d236fd490) and
SBCL 2.6.10 (speed 3, safety 1, debug 0) separately with the paired
loop. Use the same source and declarations in each process. For example,
with a worker-enabled candidate and BASE set to sbcl or the old binary,

```sh
for n in 16 100 1024; do
  taskset -c 4 python3 bench/arithmetic/local.py "$BASE" "$CANDIDATE" \
    --sum-vector --typed --length "$n" --cpu --pairs 7 \
    --iterations "$((1000000000 / n))" >"vector-$n.csv"
done
```

Each cell gives the paired CPU time ratio (new / reference) and 95%
interval. The placement control shifts both EGCL helper entries by
16 bytes using the Helper link offset. SBCL retains its own placement.

| Length | Offset | Against previous T2 | Against SBCL | SBCL / new median ns per sum |
|---:|---:|---:|---:|---:|
| 16 | 0 | .811 [.809, .813] | .845 [.845, .848] | 6.09 / 5.15 |
| 16 | 16 | .851 [.849, .853] | .887 [.887, .887] | 6.09 / 5.40 |
| 100 | 0 | .800 [.743, .832] | .936 [.848, .953] | 32.09 / 30.12 |
| 100 | 16 | .797 [.795, .801] | .946 [.935, .949] | 32.06 / 30.34 |
| 1024 | 0 | .767 [.761, 1.238] | .995 [.993, .997] | 229.67 / 228.51 |
| 1024 | 16 | .767 [.763, .773] | .997 [.995, .999] | 229.56 / 228.86 |

The first two pairs against previous T2 at 1024 and offset zero were
noisy on this shared host. A repeat gave .767 [.766, .768]. Treat
the sub-percent SBCL difference at 1024 as parity. These figures
cover the typed simple-vector reduction only.

Jitdump shows 1,319 bytes of T2 code (up 37) and unchanged 1,708-byte
T1 code. Each pair executes two indexed loads, two tag checks and two
adds with JO in source order. One poll covers the pair. LEA computes
the tagged next index for the pair test. A final single element branches
directly to the second copy. Both copies share the original failure paths.

### Pairing speculative reductions without declarations (eg2-lhfc)

Use the previous placement protocol with ab6ccf84d as the old automatic
T2. Omit `--typed` for **both** implementations and set the iteration
count to `$((1100000000 / n))`. These are seven paired CPU samples on
Linux x86-64, CPU 4, after automatic promotion. SBCL 2.6.10 used speed 3,
safety 1 and debug 0. The data are fixnums in an ordinary simple vector.
Intervals are bootstrap 95% intervals on median pair ratios.

| Length | Offset | New / previous T2 | New / SBCL | SBCL / new median ns per sum |
|---:|---:|---:|---:|---:|
| 16 | 0 | .945 [.831, .950] | .449 [.448, .450] | 13.39 / 6.01 |
| 16 | 16 | .883 [.880, .885] | .416 [.416, .417] | 13.46 / 5.60 |
| 100 | 0 | .794 [.791, .810] | .409 [.401, .414] | 73.50 / 30.10 |
| 100 | 16 | .814 [.809, .816] | .420 [.416, .422] | 73.35 / 30.79 |
| 1024 | 0 | .757 [.755, .758] | .336 [.328, .337] | 673.45 / 226.53 |
| 1024 | 16 | .771 [.770, .773] | .348 [.344, .485] | 674.05 / 296.40 |

The shifted 1024 comparison was noisy. Repeating yielded .343
[.340, .345] and 673.27 / 230.87 ns. Ratios use matched samples,
so they can differ from dividing the two independent medians.

Jitdump shows 1,062 bytes of installed T2 code, up from 1,017.
A first-element type miss branches to the second copy's tag test
without reloading the vector element. Overflow first undoes the
destructive ADD or SUB. The original scalar guard therefore owns the
only deoptimization exit, with this iteration's index and operands.
The declared T2 reduction was byte-identical to ab6ccf84d.

With `--mixed-vector short --cpu --iterations 56000000 --pairs 7`,
the driver warms on integers, changes an input to a float and waits
for the worker to replace the speculative body. Warmup took 264 ms
for both builds and the transition took 34 / 31 ms (one observation).
The replacement kept one read per iteration. Its steady-state ratio
against previous T2 was .996 [.994, 1.001], consistent with no change.

### Named calls from resident code into the image (eg2-unmf)

The REPL compiles this undeclared loop. The installed UIOP function
adds 128 to its argument. The caller and callee must both reach T2.

```lisp
(defun many-image-call (n)
  (let ((x 0))
    (dotimes (i n x)
      (setq x (uiop/launch-program::%signal-to-exit-code x)))))
```

Use the profiled ASDF bundles with tests/asdf/loop-worker.lisp preloaded.
Run the same driver under SBCL 2.6.10 with ASDF loaded, speed 3, safety 1
and debug 0. Both use their own installed UIOP implementation. Each sample
checks the value against 128 times the trip count. The harness excludes
eight warmup calls of 3,000 iterations and waits for promotion.

```sh
taskset -c 4 python3 bench/arithmetic/local.py "$BASE" "$NEW" \
    --image-call --cpu --iterations 400000000 --pairs 7 >image-call.csv
```

Linux x86-64, median CPU ns per iteration, paired new/base CPU ratios
with bootstrap 95% intervals. Use sbcl as BASE for the SBCL rows.
The shifted control uses the same compiler as the candidate at helper
offset 16 with primary import resolution disabled at publication.
Jitdump confirmed the offsets and equal 340-byte bodies in that pair.

| Reference | Offset | Iterations | Base | New | Ratio [95% interval] |
|---|---:|---:|---:|---:|---:|
| e6725f9a5 | 0 | 400M | 14.87 | 1.08 | .073 [.071, .073] |
| Padded resolver | 16 | 320M | 14.86 | .86 | .058 [.057, .058] |
| SBCL | 0 | 400M | 2.41 | .87 | .390 [.326, .456] |
| SBCL repeat | 0 | 320M | 1.90 | 1.08 | .570 [.567, .573] |
| SBCL | 16 | 320M | 1.90 | .86 | .450 [.344, .457] |

The shared machine was noisy during the 400M SBCL comparison. Ratios
use paired samples. These timings include the whole loop and callee.
SBCL retained an indirect call and generic arithmetic in its disassembly.
The separate links.py probe has different arguments and shorter samples.

The old 337-byte caller loaded a resolver closure. The new 340-byte
caller reads the same traced cell as the saved caller. With padding
held constant, objdump shows the following change at offset 0x96.

```asm
# Control
nopl   (%rax)
mov    resolver(%rip),%rax
call   *0x5(%rax)

# Linked in this process
movabs 0x7f0949801600,%rax
call   *0x5(%rax)
```

The absolute load follows the cell on every call, so function replacement
and promotion remain visible. No executable bytes change on redefinition.

### First present vector element (eg2-d4iu)

`dispatch.py --first-present` searches a 16-element simple vector. A
NOTINLINE call checks slot zero, followed by 15 explicit SVREFs joined
by OR. Only the last value is non-NIL. The vector must survive the
call. Every batch checks the sum and the EGCL tiers of the driver,
search and first reader. SBCL 2.6.10-1.fc44 used speed 3, safety 1,
debug 0 and the same untyped Lisp. Its disassembly retained both calls.

Use matched Linux x86-64 profile bundles with the loop-worker fixture.
Repeat each command three times, starting new processes each time.

```sh
taskset -c 4 python3 bench/arithmetic/dispatch.py BEFORE AFTER --first-present --iterations 52000000 --pairs 7
taskset -c 4 python3 bench/arithmetic/dispatch.py sbcl AFTER --first-present --iterations 65000000 --sbcl-iterations 65000000 --pairs 7
```

[All 21 pairs per comparison](first-present.csv) report process CPU
time. Each row below gives median nanoseconds per search and the
median candidate/control ratio. The descriptive 95% intervals resample
pairs 10,000 times with seed 771. Seven samples share each process pair,
so the intervals do not measure between-machine or placement uncertainty.

| Control | Control ns | Candidate ns | Ratio | Interval |
| --- | ---: | ---: | ---: | ---: |
| EGCL 5403f7c4b | 6.400 | 4.928 | 0.770 | 0.769–0.771 |
| SBCL | 5.450 | 4.922 | 0.903 | 0.901–0.926 |

The three separate median ratios against SBCL were 0.907, 0.936
and 0.899. The 63-home search shrank from 1,345 to 1,137 bytes,
and the first reader from 214 to 173. The driver stayed at 499.
Both the large-frame change and the packet epilogue eligibility change
contribute to this comparison. SBCL's search occupied just 585 bytes.

This workload exercises a low-numbered live root. The standard CLOS
control's two generated methods retained the same sizes and clearing
stores. The GETHASH loop still needs dense initialization.

### Compact argument counts in ranged entries (eg2-sbuui)

On x86-64 a ranged entry with no required arguments used to test
whether unsigned RCX was below zero. Drop that comparison and its JB.
Use the short sign-extended CMP encoding for 0 through 127, including
the T2 exact-count fast path. The upper bound and raw count spill
remain mandatory. The verifier accepts both the older explicit lower
bound and a leading unsigned upper bound (minimum zero).

In automatic T2, BENCH-ADD fell from 3754 to 3729 bytes and BENCH-DELTA
from 4345 to 4323, each losing two instructions. The driver stayed
at 373 bytes. The main build is f3cb8d778, prior to the tests-only
#1320. Build both profiled loop-worker bundles. On Linux x86-64 CPU 4,
use dispatch.py prepare with 24 warm batches, checking (2 2 2).
Time one checked batch per fresh process, 24M trips for EGCL and 60M
for SBCL 2.6.10 (speed 3, safety 1, debug 0). In each of 13 rounds use
one Python Random(271) stream to sample the order of alternate and
siblings, then main, compact and sbcl within each workload.

[Samples](ranged-guards.csv) report process CPU time. Medians below
are ns/trip. Ratios are medians of paired compact/main times, with
95% percentile intervals from 10000 bootstrap resamples (seed 12345).

| Receiver pair | Main | Compact | SBCL | Ratio |
|---|---:|---:|---:|---:|
| Parent and child | 13.094 | 13.049 | 5.955 | 0.9964 [0.9950, 0.9978] |
| Siblings | 13.456 | 13.373 | 6.376 | 0.9943 [0.9922, 1.0002] |

The inherited-method difference is small. The sibling interval includes
parity. Layout changed with code size, and neither result explains the
remaining dispatch gap.

### Test and extract the receiver class once (eg2-fzyus, eg2-e42o)

The generated generic used to test whether the receiver was an instance
and then read its class with a second checked operation. In BENCH-ADD,
objdump showed two comparisons against the same private layout at 0x39d
and 0x3d7. T2 now compares once at 0x390 and loads the class at 0x3a7.
A different layout still returns NIL even if its first slot contains
the cached class. This operation is private to x86-64 dispatch entries.

| Automatic T2 | Main bytes | Fused bytes | Static instructions before / after |
|---|---:|---:|---:|
| BENCH-ADD | 3729 | 3638 | 790 / 773 |
| BENCH-DELTA | 4323 | 4247 | 934 / 917 |
| BENCH-METHOD | 373 | 373 | 88 / 88 |

The common case uses the assigned source and destination directly.
Here 0x52 is the linked instance layout for this image.

```asm
lea  -0x5(%r13),%r11d
test $0xf,%r11b
jne  miss
cmpl $0x52,-0x5(%r13)
je   hit
miss:
mov  0x20(%r15),%rdi
jmp  done
hit:
mov  0x3(%r13),%rdi
done:
```

For comparison, after one million alternating parent and child calls
in SBCL 2.6.10, disassembling the first element of
SB-PCL::SAFE-GF-DFUN-STATE showed CACHING for BENCH-ADD (530 bytes)
and TWO-CLASS for BENCH-DELTA (125 bytes). The reader checks the two
layouts and shares one indexed slot load. These sizes cover the SBCL
dispatch functions alone. EGCL includes the rest argument setup,
profiling and miss paths in each measured entry.

Repeat the ranged entry protocol above on 6791589ad and the fused
build, seed 278. The [samples](instance-class.csv) use 17 fresh
rounds with 24 warm batches and checked results. Time is median CPU
ns/trip and brackets are paired 95% bootstrap intervals.
For the one-class control omit the receiver switches, use 36M EGCL
trips and draw only the binary order for 13 fresh rounds (seed 279).
Median elapsed warmup including warm batches for main, fused and SBCL
was 377, 395 and 8 ms for one class, and 433, 406 and 9 ms across
the two alternating workloads. The warmup includes EGCL promotion.

| Receiver mix | Main | Fused | SBCL | Fused/main |
|---|---:|---:|---:|---:|
| One class | 12.666 | 12.255 | 5.299 | 0.9673 [0.9668, 0.9688] |
| Parent and child | 13.036 | 12.827 | 5.954 | 0.9835 [0.9793, 0.9852] |
| Siblings | 13.334 | 13.376 | 6.372 | 1.0028 [1.0013, 1.0038] |

The sibling case regressed slightly. An intermediate version using
RAX as a temporary also showed that effect (1.0033 [1.0005, 1.0046]
over 13 rounds). Keep the direct register version for its smaller
bodies and gains with a single primary method. The benchmark does
not isolate code placement or imply a general application speedup.

### Checking two primary method cache lines (eg2-kmog8)

After the instance guard the old dispatcher still ran generic arithmetic
and vector writes twice per hit. The x86-64 entry now tests the class and
method list against one snapshot per line. Both tagged increments must
succeed before either store. No pointer is overwritten or inserted on
this path. Overflow returns to Lisp with the original counts. A reader
still checks for an unbound slot and calls the method when necessary.

With automatic T2, objdump shows BENCH-ADD shrinking from 3638 to 2465
bytes (773 to 524 instructions) and BENCH-DELTA from 4247 to 3025
(917 to 666). BENCH-METHOD stays at 373 bytes. These are static counts
including recovery code. On the hit path the two ADD/JO pairs now lead
straight to two stores. The shared native operation still reloads its
inputs from frame slots.

Use the ranged entry protocol above with main 742ffb9ab and probe,
40M EGCL trips and seed 2791 for 17 randomized rounds. For one class
use 42M trips and seed 2792 for 13 rounds. SBCL runs 60M in all cases.
[Raw CPU samples](primary-line.csv) give these medians in ns/trip and
paired 95% bootstrap intervals. Median elapsed warmup for main, probe
and SBCL was 405, 382 and 9 ms across the alternating workloads and
383, 379 and 8 ms for one class.

| Receiver mix | Main | Probe | SBCL | Probe/main |
|---|---:|---:|---:|---:|
| One class | 12.248 | 10.579 | 5.310 | 0.8636 [0.8620, 0.8644] |
| Parent and child | 12.814 | 10.597 | 5.960 | 0.8272 [0.8254, 0.8287] |
| Siblings | 13.349 | 11.132 | 6.373 | 0.8334 [0.8322, 0.8349] |

[Sibling control](primary-line-control.csv) with JIT dumps enabled,
seven rounds (seed 2793), randomizing T1-only and automatic T2 order,
then binary order. Define zero through six unrelated one-argument
functions before each workload, one more each round. Verify (1 1 1)
for 18M T1 trips and (2 2 2) for 40M T2 trips. T1 fell from 32.939
to 17.282 ns/trip (0.5246 [0.5232, 0.5257]) and T2 from 13.337 to
11.114 (0.8318 [0.8287, 0.8335]). Both generic entry addresses stayed
at zero modulo 64 throughout. This checks definition order but cannot
separate internal branch alignment from instruction selection.

### Reserving fixed scratch registers (eg2-0p6zk)

The shared x86-64 cache probe in c5ce6ff1d assumed every register
could be overwritten. Between loading the class and testing the first
line, BENCH-ADD saved four registers and read three stack slots. T2
now reserves RDX, RSI and RDI only through execution. The installed
code moves the three inputs between registers without touching the
frame in that interval. The ten fewer static instructions bring
BENCH-ADD to 2396 bytes (514 instructions). BENCH-DELTA loses eight
to reach 2967 bytes (658 instructions). BENCH-METHOD stays unchanged.

Repeat the primary line experiment with c5ce6ff1d as main and the
assigned version as probe, seeds 2795 and 2796 respectively for
alternating and single workloads. [CPU samples](assigned-primary.csv)
use the same trip counts, automatic T2 checks and bootstrap procedure.
Median elapsed warmup for main, probe and SBCL was 384, 381 and 9 ms
across alternating cases and 349, 345 and 7 ms for one class.

| Receiver mix | Main ns/trip | Probe ns/trip | SBCL ns/trip | Probe/main |
|---|---:|---:|---:|---:|
| One class | 10.583 | 8.214 | 5.314 | 0.7765 [0.7749, 0.7775] |
| Parent and child | 10.593 | 8.582 | 5.955 | 0.8099 [0.8082, 0.8148] |
| Siblings | 11.129 | 8.925 | 6.363 | 0.8015 [0.8002, 0.8032] |

These runs vary launch order and process addresses. As with the
shared probe, changes in instruction alignment within each body
could explain part of the gain. T1 uses the same code as in #1325.

### Automatic promotion in the ordinary bundle (eg2-tree9)

Use plain make on Linux x86-64. Compare the same binary with
EGCL_AUTO_T2=0 and with the variable unset, plus optimized SBCL
2.6.10 (speed 3, safety 1, debug 0). On CPU 4, use dispatch.py
prepare with siblings=True, warm_batches=24 and default_promotion=True.
Verify (1 1 1) for off and (2 2 2) for auto. Use Python Random(219)
to sample the order of [off, auto, sbcl] in each of 13 rounds.
Launch fresh processes, check one batch per process and read VmRSS
after measurement. [Samples](default-promotion.csv) include elapsed
warmup starting after definition, plus process CPU time for the loop.

| Mode | Trips | Median ns/trip | Warmup ms | RSS KiB |
|---|---:|---:|---:|---:|
| Off | 18M | 17.274 | 26.8 | 105868 |
| Auto | 40M | 8.968 | 194.1 | 211920 |
| SBCL | 60M | 6.357 | 8.4 | 29408 |

The paired median auto/off ratio was 0.5190 [0.5186, 0.5195]
using the same 95% bootstrap procedure as above. These results
include the cost of keeping a worker image resident. The extra
warmup can outweigh steady-state savings on short jobs.

### Live SVREF feedback in the default bundle

Use plain make at a8efb99d7 and with this change on Linux x86-64
(Core Ultra 7 255H). Use the undeclared 100-element `--sum-vector`
forms from local.py for every process. Time one call to MANY-WALK-ARRAY
with the process CPU clock, including the REPL round trip. Check for
950 times the iteration count. Neither EGCL process sets EGCL_AUTO_T2.
Intervals below resample paired candidate/main ratios by round with
Python Random(12345), 10,000 bootstrap medians, sorted indices 250 and
9749. These are exploratory laptop measurements with variable clocks.

**First input in T1.** Start a fresh REPL per observation, define both
functions, check both are T1, then time 2M sums in one input. Publication
can only occur after it finishes. Shuffle [main, feedback, candidate]
using Random(221).sample with k=3 over 11 rounds per CPU. Feedback
enables sampling alone. Candidate also moves the arithmetic slow paths
out of the loop. All three use the same entry and backedge policy.

| CPU | Main ns/sum | Feedback | Candidate | Paired median and 95% interval |
|---|---:|---:|---:|---:|
| [4](vector-first-cpu4.csv) | 158.7 | 163.2 | 192.8 | 1.000 [0.860, 1.344] |
| [6](vector-first-cpu6.csv) | 213.4 | 338.4 | 217.6 | 1.010 [0.871, 1.025] |

The large sampling penalty on CPU 6 shrank. CPU 4 was noisy enough
that a material regression remains possible. Separate medians can
differ substantially from the median of ratios. T1 WALK-ARRAY grew
from 1,315 to 1,660 bytes including the bounded sampler.

**After promotion.** On CPU 4 use local.py prepare with cpu=True and
default_promotion=True. Random(220).sample shuffles [main, candidate,
sbcl] with k=3 for 13 fresh-process rounds. Time 10M sums per process
and verify both EGCL functions are T2 before and after timing. SBCL
2.6.10 runs with speed 3, safety 1 and debug 0. The warmup column
includes process launch, definition and eight deliberate 100 ms waits.

| [Samples](vector-default.csv) | Median CPU ns/sum | Warmup s |
|---|---:|---:|
| Main | 46.006 | 0.927 |
| Candidate | 31.532 | 0.926 |
| SBCL | 76.050 | 0.819 |

The paired candidate/main ratio was 0.688 [0.683, 0.704]. In the
installed x86-64 JIT dump, WALK-ARRAY shrank from 1,095 to 1,062
bytes. The main loop now handles two elements per backedge. It tests
each element and checks overflow while carrying the guarded fixnum sum.
SBCL calls generic + in this undeclared loop. These results do not
predict performance with declarations or other vector layouts.

## Automatic octet reductions

Use a plain Linux x86-64 bundle. The driver allocates a 100-byte vector
outside its repetition loop. Each call sums the bytes with AREF. The
expected result is 4,900 per call. These commands compare warmed bodies
and check the installed EGCL tier before and after each timed sample.

```sh
python3 bench/arithmetic/local.py OLD NEW --default-promotion --cpu --sum-octets --iterations 4000000
python3 bench/arithmetic/local.py sbcl NEW --default-promotion --cpu --sum-octets --typed --iterations 4000000
python3 bench/arithmetic/local.py sbcl NEW --default-promotion --cpu --sum-octets --typed --fixnum-sum --iterations 10000000
```

Replace OLD and NEW with executable paths. Increase the iteration count
if a sample falls below 200 ms. The typed form declares the array as
`(simple-array (unsigned-byte 8) (*))`. The last command also declares
the accumulator as a fixnum. SBCL 2.6.10 at speed 3, safety 1, debug 0
used generic addition in the first typed case and ADD in the second.
Keeping these two controls separate matters.

In 11 shuffled fresh-process rounds against d74beaae3 on CPU 4, median
process CPU time in ns per sum was as follows. The first batch started
in T1 with sampling enabled. The warmed batch ran after both functions
promoted. The commands above reproduce the warmed kernel with persistent
processes. Disabling promotion also disables live sampling, so the
`--t1` control measures a different cost from the first batch.

| Declarations | Old T1 | New T1 | Old T2 | New T2 | SBCL |
|---|---:|---:|---:|---:|---:|
| None | 161.58 | 180.19 | 115.81 | 61.80 | 162.22 |
| Array | 161.47 | 180.20 | 115.26 | 61.90 | 75.93 |

With both declarations, seven additional fresh-process rounds on CPU 5
gave 62.92 ns in T2 and 35.57 ns in SBCL. The EGCL array-only T2 body
shrank from 923 to 521 bytes. Its hot loop uses one layout comparison,
an unsigned bounds check, MOVZBL and ADD with overflow recovery.
T1 grew from 1,139 to 1,556 bytes with the two bounded sampling sites.

### Moving plain byte checks to entry

The next comparison used e91b7fda7 as the baseline, the same driver,
8 million sums per batch, 11 shuffled fresh-process rounds per case,
and CPU 4. The table shows median process CPU ns per sum and paired
candidate/baseline ratios with 95% bootstrap intervals.

| Declarations | Old T2 | New T2 | SBCL | T2 ratio |
|---|---:|---:|---:|---:|
| None | 60.19 | 40.40 | 167.16 | 0.671 [0.670, 0.688] |
| Array | 60.34 | 40.34 | 74.08 | 0.667 [0.654, 0.671] |
| Array and accumulator | 63.09 | 43.73 | 35.74 | 0.689 [0.673, 0.698] |

The first-batch T1 paired median ratios were between 1.000 and 1.002.
All three T1 intervals included 1. The array-only T2 body shrank from
521 to 498 bytes. The layout and minimum length checks precede the loop.
The loop still polls and checks overflow. With both declarations the
installed code also retested the accumulator tag after the guarded ADD.

### Recursive byte sums with an equality exit

Use `--sum-octets --equality-limit length` with `local.py`,
`--default-promotion --cpu --iterations 6000000`. Replace `length` with
`fixed` for a limit of 100. Add `--typed --fixnum-sum` to declare the
octet array and both recursive parameters as appropriate.

```lisp
(defun read-octet (v)
  (let ((limit (length v)))
    (labels ((walk (i s)
               (if (eq i limit) s (walk (1+ i) (+ s (aref v i))))))
      (walk 0 0))))
```

Compared with dee216df7 on Linux x86-64, CPU 4, 11 shuffled rounds
with fresh processes per case. Each batch summed 100 bytes of value
49 six million times and returned 29,400,000,000. The first EGCL batch
began in T1. JIT dumps confirmed the installed T2 bodies. SBCL
2.6.10 used speed 3, safety 1 and debug 0 with the same declarations.
Values are median process CPU ns per sum and median paired T2 ratios
with 95% bootstrap intervals at the default placement.

| Limit and declarations | Old T2 | New T2 | SBCL | T2 ratio |
|---|---:|---:|---:|---:|
| 100, none | 67.61 | 44.97 | 201.35 | 0.666 [0.663, 0.667] |
| LENGTH, none | 87.86 | 61.68 | 203.19 | 0.703 [0.700, 0.708] |
| LENGTH, array and fixnums | 75.17 | 51.52 | 50.18 | 0.684 [0.669, 0.706] |

The undeclared LENGTH body shrank from 1,507 to 1,453 bytes. The byte
load now needs a shift and MOVZBL with no per-read bounds or layout
branch. The index increment still checks its tag and overflow. SBCL
calls GENERIC-+ in the undeclared body and uses MOVZX and ADD in its
96-byte declared body. EGCL's declared body is still 1,462 bytes
including fallback paths. First-batch T1 ratios ranged from 0.996 to
1.001 at default placement.

Shifting both EGCL entries from offset 0 to 16 modulo 64 (verified
in the dumps) gave T2 ratios of 0.672 [0.657, 0.678], 0.672
[0.650, 0.678] and 0.675 [0.656, 0.677] in table order over another
11 rounds. These measurements cover a small recursive loop on one
machine. They do not establish whole-application speedups.

### Indirect calls to small closures

The `--closure read` and `--closure add` modes of `local.py` compare
100 calls per walk. Use `--default-promotion --cpu --iterations 2400000`.
The driver creates a fresh closure per batch and passes it to WALK.
The addition case is

```lisp
(defun factory (x) (lambda (i) (+ x i)))
(defun walk (fn)
  (let ((s 0))
    (dotimes (i 100 s) (incf s (funcall fn i)))))
(defun many-walk (n)
  (let ((fn (factory 7)) (s 0))
    (dotimes (i n s) (incf s (walk fn)))))
```

With a zero-argument reader the closure returns X directly. Each batch
returned 1,680,000,000 for reads or 13,560,000,000 for additions.
On Linux x86-64 CPU 4, 11 shuffled fresh processes per variant and
workload compared 11bb99033 with the guarded build. The first batch
started in T1. The warm batch required WALK and MANY-WALK to reach
T2 automatically. SBCL 2.6.10 used speed 3, safety 1, debug 0 with
the same undeclared code. Times are median process CPU ns per walk.
Ratios are paired medians with 95% bootstrap intervals.

| Work | Old T1 | New T1 | Old T2 | New T2 | SBCL | T2 ratio |
|---|---:|---:|---:|---:|---:|---:|
| Read | 288.00 | 309.58 | 205.03 | 122.23 | 141.90 | 0.596 [0.574, 0.601] |
| Add | 320.44 | 325.71 | 206.22 | 141.64 | 183.45 | 0.686 [0.682, 0.690] |

At +16 bytes in both EGCL builds, verified by JIT dumps, T2 ratios
were 0.598 [0.584, 0.601] and 0.687 [0.671, 0.691]. The corresponding
first-batch T1 ratios were 1.071 [1.070, 1.076] and 1.014 [1.012, 1.017].
Default-placement T1 ratios were 1.074 [1.073, 1.076] and 1.016
[0.982, 1.018]. The sampling cost is tracked in eg2-8vyxf.

WALK grew from 1,089 to 1,178 bytes for reads and from 1,096 to
1,212 for addition. The hit checks the callable shape and definition,
loads the environment, lexical cell and current value, then skips
the indirect CALL. Addition uses TEST on each operand and ADD with
JO to the original dispatch. The extra code is useful for these stable
targets. This comparison does not measure arbitrary callback bodies.

The paired runs preceded moving the dominance threshold into Lisp and
adding the NOTINLINE exclusion. The final plain build passed both
benchmark modes. JIT dumps of equivalent REPL walks with a runtime
trip count matched the measured build byte for byte in T1 and T2.

### Arithmetic primary in the live dispatcher (eg2-dik.7.2)

Run from the repository root with plain release bundles. BASE is
b069db1f4 and NEW includes the direct primary guard. The loop carries
the result of each generic call into the next one. Its single method
is `(defmethod bench-add ((op bench-adder) x) (+ x 3))`.

```sh
taskset -c 3 python3 bench/arithmetic/dispatch.py "$BASE" "$NEW" \
  --primary --default-promotion --warm-batches 3 --pairs 15 \
  --iterations 75000000 --sbcl-iterations 100000000
```

Repeat with sbcl as BASE, then with both EGCL binaries and --t1.
The driver checks tiers and sums and reports primary entries for 1,000
untimed calls. On an Intel Core Ultra 7 255H the new automatic build
recorded zero primary entries. The parent and both T1 runs recorded
1,000. The dispatcher still runs on every iteration.

| Comparison | Baseline ns/iteration | New ns/iteration | Paired CPU ratio (95% bootstrap interval) |
|---|---:|---:|---:|
| Parent automatic T2 | 5.093 | 3.913 | 0.7686 [0.7658, 0.7695] |
| SBCL 2.6.10 speed 3 safety 1 debug 0 | 3.794 | 3.906 | 1.0290 [1.0278, 1.0299] |
| Parent T1 vs new T1 with worker disabled | 9.068 | 8.868 | 0.9785 [0.9770, 0.9791] |

These medians use process CPU time, randomized pair order and one
placement per process. The intervals measure variation within those
processes. Small differences can reflect placement. The T1 control
disables sampling and does not measure warmup costs. No type declarations
or method combinations were used.

An equivalent REPL method adding 1 showed the following hit in the
installed T2 jitdump (objdump, after the callable tag check). The
immediate 2 is tagged 1. Every miss rejoins the original SAVE-INVOKE.

```asm
cmpl $0x80000015,0x19(%rax)
jne  miss
test $1,%dl
jne  miss
mov  %rdx,%rax
add  $2,%rax
jo   miss
clc
jmp  result
```

### Automatic inlining of named globals (eg2-dik.7.3)

```lisp
(defun bench-add (x i) (+ x i))
(defun bench-method (n x)
  (dotimes (i n x) (setf x (bench-add x i))))
```

The second argument changes on every iteration. Start X at zero,
check N(N-1)/2 for every sample and wait for both definitions to reach
the requested tier. Compare plain builds at 80cc28600 (BASE) and
with automatic named inlining (NEW). Run in Bash from the repo root.

```bash
run_global_pairs() {
    taskset -c 2 python3 bench/arithmetic/dispatch.py "$1" "$NEW" \
      --named --default-promotion --warm-batches 3 --pairs 11 \
      --iterations "$2" --baseline-iterations 350000000 \
      --sbcl-iterations "$3" "${@:4}"
}
run_global_pairs "$BASE" 700000000 350000000
run_global_pairs sbcl 700000000 350000000
run_global_pairs sbcl 700000000 1800000000 --sbcl-inline
run_global_pairs "$BASE" 240000000 350000000 --t1
```

Intel Core Ultra 7 255H, Linux x86-64, SBCL 2.6.10 speed 3 safety 1
debug 0. Times are median process CPU nanoseconds per iteration.
Ratios are medians of randomized pairs, with 95% bootstrap intervals.

| Baseline | Baseline ns | New ns | New / baseline |
|---|---:|---:|---:|
| Parent automatic | 0.981 | 0.419 | 0.4285 [0.4261, 0.4324] |
| SBCL same source | 1.890 | 0.419 | 0.2219 [0.2215, 0.2235] |
| SBCL with explicit INLINE and FIXNUM | 0.209 | 0.419 | 2.0042 [2.0029, 2.0050] |
| Parent T1 vs new T1, worker disabled | 1.929 | 2.151 | 1.0221 [0.9370, 1.1888] |

The third row gives only SBCL the extra declarations. It eliminates
the call and retains ADD and JO. On the undeclared code its disassembly
shows a call to BENCH-ADD and generic loop arithmetic. The 610-byte
EGCL T2 body in the installed jitdump retains the backedge poll, loop
limit comparison and the following instructions on the hot path.
Absolute addresses and branch destinations are named for readability.

```asm
movabs binding,%rax
movabs $expected,%r11
cmp    %r11,%rax
jne    resume_parent
mov    %rbx,%rdx
test   $1,%sil
jne    resume_child
add    %rdx,%rsi
jo     repair_and_resume_child
add    $2,%rbx
jmp    poll
```

These are stable-target runs at one placement per process. The T1
interval is wide and excludes any warmup instrumentation cost because
the worker was off. Application throughput and short runs can differ.

### Named calls returning two values

The worker can inline both results of this undeclared step.

```lisp
(defun bench-add (x i) (values (+ i 1) (+ x i)))
(defun bench-method (n x)
  (dotimes (i n x)
    (multiple-value-bind (a b) (bench-add x i)
      (setf x (+ a b)))))
```

Run the following with the earlier automatic worker (36f7089e) as
`$old` and the new default executable as `$new`.

```sh
compare_values() {
  control="$1" count="$2"
  shift 2
  taskset -c 2 python3 bench/arithmetic/dispatch.py "$control" "$new" \
    --named --two-values --default-promotion --warm-batches 3 \
    --iterations "$count" --baseline-iterations 200000000 --pairs 11 "$@"
}
compare_values "$old" 700000000
compare_values sbcl 700000000 --sbcl-iterations 200000000
compare_values sbcl 700000000 --sbcl-iterations 1300000000 --sbcl-inline
compare_values "$old" 240000000 --t1
```

Median CPU ns per iteration on a Core Ultra 7 255H with SBCL 2.6.10.
Ratios use paired observations with 95% intervals.

| Control | Control ns | New ns | New / control |
|---|---:|---:|---:|
| Earlier automatic worker | 1.421 | 0.497 | 0.3494 [0.3486, 0.3511] |
| SBCL same source | 2.940 | 0.496 | 0.1688 [0.1686, 0.1693] |
| SBCL with explicit INLINE and FIXNUM | 0.418 | 0.497 | 1.1879 [1.1850, 1.1921] |
| Earlier T1 vs new T1, worker disabled | 3.373 | 3.376 | 1.0006 [0.9999, 1.0025] |

The automatic comparison includes both selecting the call and binding
its results directly. With inlining enabled in both builds, switching
from a runtime packet to direct binding removed three helper calls and
reduced the inspected loop body from 941 to 774 bytes. Only the third
row supplies extra declarations to SBCL. This stable-target microbenchmark
does not measure startup, instrumentation during warmup or application speed.

### Two named calls through a wrapper

Use the comparison function above with `--wrapper` in place of
`--two-values`. The loop calls `(bench-add x i)`, which returns
`(+ 1 (bench-inner x i))`. BENCH-INNER computes `(+ x i)`. Each run
checks the triangular number. Use 53b29a24 as the earlier executable.

```sh
compare_values "$old" 950000000
compare_values sbcl 950000000 --sbcl-iterations 200000000
compare_values sbcl 950000000 --sbcl-iterations 1500000000 --sbcl-inline
compare_values "$old" 240000000 --t1
```

Same host, 11 pairs per comparison, CPU ns per iteration.

| Control | Control ns | New ns | New / control |
|---|---:|---:|---:|
| Earlier automatic worker | 1.635 | 0.562 | 0.3439 [0.3429, 0.3907] |
| SBCL same source | 2.733 | 0.562 | 0.2055 [0.2050, 0.2068] |
| SBCL with explicit INLINE and FIXNUM | 0.418 | 0.561 | 1.3424 [1.3388, 1.3486] |
| Earlier T1 vs new T1, worker disabled | 3.843 | 4.229 | 1.1013 [1.0956, 1.1095] |

The worker-disabled regression persisted with 180 million iterations
on both sides (1.1045), reversed executable order (0.9069) and three
fresh process pairs. An earlier-build self-comparison measured 0.9969.
All three T1 bodies were byte-identical in separate jitdump captures
with EGCL_AUTO_T2=0. These measurements used the initial wrapper
implementation (04eb41cb), before the ticket change below.

#### Compact compilation ticket (eg2-msg56)

Rebuilding the earlier Lisp sources with the exact new Rust bootstrap
reproduced the T1 slowdown (1.1056 [1.1004, 1.1238] vs 53b29a24).
Moving the wrapper slot into its existing reader entry reduced the
fixed size of Compilation from 80 to 72 bytes on this host. Each
populated reader entry now carries an optional slot. The worker is
off in T1-only runs, so ticket processing cannot explain the time
difference. The evidence points to a build layout effect. The exact
hardware cause remains unknown.

For each row use `--named --wrapper --default-promotion --warm-batches 3
--pairs 13` on CPU 2 with the same iteration count on both sides.
Use `--t1 --iterations 180000000` for the first two rows and
`--iterations 950000000` for the last.

| Control | Control ns | Compact ns | Compact / control |
|---|---:|---:|---:|
| T1 before wrapper support (53b29a24) | 3.847 | 3.841 | 0.9988 [0.9928, 1.0029] |
| T1 with separate slot (04eb41cb) | 4.262 | 3.862 | 0.9039 [0.8921, 0.9449] |
| Automatic with separate slot (04eb41cb) | 0.561 | 0.561 | 0.9984 [0.9957, 1.0020] |

### Reusing a sum inside an inlined call

```lisp
(defun bench-add (n i)
  (let ((a (+ n i))) (+ a (+ i n))))
(defun bench-method (n x)
  (dotimes (i n x) (setf x (+ x (bench-add n i)))))
```

Run with `$old` built from ba662b58 and `$new` from the value-numbering
branch. Each call starting at zero checks the result against n(3n − 1).

```sh
compare_sum() {
  control="$1"
  shift
  taskset -c 2 python3 bench/arithmetic/dispatch.py "$control" "$new" \
    --named --repeated --default-promotion --warm-batches 3 \
    --iterations 850000000 --pairs 11 "$@"
}
compare_sum "$old"
compare_sum sbcl --sbcl-iterations 150000000
compare_sum sbcl --sbcl-iterations 1200000000 --sbcl-inline
```

Median CPU ns per iteration on the Core Ultra 7 255H, SBCL 2.6.10,
paired ratios with 95% intervals.

| Control | Control ns | New ns | New / control |
|---|---:|---:|---:|
| Earlier automatic worker | 0.698 | 0.628 | 0.8997 [0.8988, 0.9002] |
| SBCL same source | 3.447 | 0.628 | 0.1821 [0.1820, 0.1824] |
| SBCL with explicit INLINE and FIXNUM | 0.349 | 0.632 | 1.8140 [1.8016, 1.8168] |

In the installed T2 loop, the reversed sum cost one ADD and JO before
this change. The second use now reads the existing result through a
register move. The loop body including recovery code shrank from 1,290
to 1,056 bytes. The last row supplies extra declarations only to SBCL.
This measures one hot expression and does not predict application speed.

### Reading a simple vector twice

Each timed iteration visits 1,024 elements. The inner loop evaluates
`(let ((a (svref v i))) (incf x (+ a (svref v i))))`. The enclosing
function calls the loop through a NOTINLINE boundary. Compare b34e4196
with the same build including SVREF value numbering.

```sh
compare_reads() {
  control="$1"
  shift
  taskset -c 2 python3 bench/arithmetic/dispatch.py "$control" "$new" \
    --vector --twice --default-promotion --warm-batches 1 \
    --iterations 350000 --sbcl-iterations 550000 --pairs 11 "$@"
}
compare_reads "$old"
compare_reads sbcl
compare_reads sbcl --declared
```

Median CPU ns **per element** on the Core Ultra 7 255H with SBCL 2.6.10.
The declared comparison supplies both implementations with simple-vector
and fixnum types. Paired ratios include 95% intervals.

| Control | Control ns | New ns | New / control |
|---|---:|---:|---:|
| Earlier automatic worker | 0.779 | 0.708 | 0.9093 [0.9066, 0.9101] |
| SBCL same source | 1.069 | 0.707 | 0.6613 [0.6603, 0.6626] |
| SBCL declared vs EGCL declared | 0.427 | 0.710 | 1.6624 [1.6608, 1.6625] |

A separate jitdump of the loop with a variable trip count showed one
indexed load in place of two. The worker test warms a conditional
write on the no-write path and then passes the same vector as both
arguments to verify that the second read sees the store.

### Changing one of two accumulator types

On an Intel Core Ultra 7 255H, compare b8c70f93e with selective retry.
Train two sums of 100 elements on fixnums. Replace the last element
in just the first input with a single float and wait for a fresh T2
body. The driver checks the two sums total 301.5 and verifies both
tiers outside each timed sample.

```sh
taskset -c 4 python3 bench/arithmetic/local.py OLD NEW --mixed-vector sites \
  --default-promotion --cpu --pairs 21 --iterations 3500000
```

Median CPU ns per call dropped from 117.53 to 111.19. The paired ratio
was 0.9458 [0.9445, 0.9473] at 95%. An earlier 11-pair run at three
million calls was noisy, 0.9468 [0.9452, 1.2491]. With SBCL 2.6.10 as
OLD, speed 3, safety 1, debug 0 and 11 pairs at 3.5 million calls, the
same undeclared source took 143.60 vs 111.16 ns, ratio 0.7756
[0.7309, 0.7825]. This excludes adaptation time and measures one
input distribution. No declared SBCL comparison was made here.

The installed x86-64 loop still checks the second vector and index.
For its running sum the selective version drops the accumulator tag
test, retaining the element tag test, ADD and JO. After both inputs
change, the final generic retry checks both tags. SBCL's disassembly
includes two GENERIC-+ call sites in the loop.

### Automatic binary64 vector reductions

A REPL DEFUN retained an unused BLOCK landing beyond the return, so
even a typed dot product missed the existing T2 reduction. In addition
to admitting that suffix, T2 now recognizes a single read feeding the
accumulator. The sum loop uses a memory operand on ADDSD. The dot loop
uses MOVSD, MULSD and ADDSD. Both advance the tagged index and compare
it with the chunk limit. SBCL also emits separate scalar operations.
The input length 513 crosses two poll boundaries.

On a Core Ultra 7 255H, with OLD built from f4f229d7 and NEW the
candidate, repeat for sum with 24000 old iterations. Use 1300000
baseline iterations for SBCL 2.6.10 in both cases. Both implementations
use declared double arrays, a double accumulator, speed 3, safety 1.

```sh
taskset -c 4 python3 bench/arithmetic/local.py OLD NEW --double-reduction dot \
  --cpu --pairs 11 --default-promotion --iterations 1500000 --baseline-iterations 12000
```

Median process CPU ns per call and 95% paired intervals, after checking
automatic promotion of the driver and callee. Each call returns the sum
or dot product of 1.5d0 elements. The dot driver passes the same array twice.

| Loop | Old | New | New/old | SBCL | New/SBCL |
|---|---:|---:|---:|---:|---:|
| Dot | 26965.83 | 215.48 | 0.0080 [0.0077, 0.0082] | 205.22 | 1.0492 [1.0278, 1.0524] |
| Sum | 12685.63 | 210.44 | 0.0166 [0.0165, 0.0167] | 180.23 | 1.1692 [1.1680, 1.1705] |

The allocation counter around ten calls on an existing vector fell from
328480 bytes for dot and 164320 for sum to 160 each. This measures
the recognized loop shapes. It does not cover general floating-point
control flow or arbitrary array access.

### Scalar double accumulator across polls

Compare cbaafab1b and the candidate on the same Core Ultra 7 255H.
Use already boxed inputs 1.5d0 and 2d0, check the result 1027.5d0 for
513 steps, and warm the ordinary REPL until the caller and loop reach
T2. For SBCL 2.6.10 use 1500000 baseline iterations. Omit `--typed`
to remove just the fixnum count declaration. Both variants declare the
two double inputs and use speed 3, safety 1.

```sh
taskset -c 4 python3 bench/arithmetic/local.py OLD NEW --double-reduction scalar \
  --typed --cpu --pairs 11 --default-promotion --iterations 1500000 --baseline-iterations 50000
```

Median CPU ns per call with paired 95% intervals from separate runs.

| Count | Old | New | New/old | SBCL | New/SBCL |
|---|---:|---:|---:|---:|---:|
| Fixnum | 11291.88 | 208.65 | 0.0185 [0.0182, 0.0185] | 179.88 | 1.1563 [1.1468, 1.1581] |
| Undeclared | 10966.99 | 208.43 | 0.0190 [0.0190, 0.0191] | 1808.37 | 0.1149 [0.1079, 0.1155] |

Ten calls allocated 160 bytes, down from 82080. The automatic T2
body for the declared count grew from 588 to 1216 bytes including
the fallback. The original code contained no ADDSD. The new inner
loop has no calls or frame traffic.

```asm
172: addsd %xmm1,%xmm0
176: add   $0x2,%rdx
17a: cmp   %rcx,%rdx
17d: jb    0x172
```

SBCL uses ADDSD, ADD, CMP and JL for the declared count. EGCL also
saves the accumulator between chunks for polling. Dropping the count
declaration changed the body size but left the loop at 0x172. The two
EGCL timings are close, while SBCL is sensitive to that declaration.

A separate placement control inserted 16 one-byte NOPs before the
scalar loop label in a temporary build. Disassembly confirmed the
loop moved from 0x172 to 0x182. The 11-pair shifted/unshifted CPU
ratio was 1.0123 [1.0100, 1.0144]. The padding executes once per
chunk, so this includes its cost. The shipped loop has no padding.

### Carrying a double result through IF

Compare 41f02f2da with the profile-guided candidate, then repeat with
`--double-choice else`. The input is `(+ (if flag (+ x y) (- x y)) y)`
with two declared double arguments. Reuse boxed 1.5d0 and 2d0 inputs.
For SBCL 2.6.10 at speed 3, safety 1, use 90000000 baseline iterations.

```sh
taskset -c 4 python3 bench/arithmetic/local.py OLD NEW --double-choice then \
  --typed --cpu --pairs 11 --default-promotion --iterations 32000000 --baseline-iterations 7500000
```

Median CPU ns per call on the Core Ultra 7 255H, with paired 95%
intervals. Both arms return one boxed double. The caller checks the
result and both EGCL tiers outside the timed batches.

| Arm | Old | New | New/old | SBCL | New/SBCL |
|---|---:|---:|---:|---:|---:|
| Addition | 48.03 | 10.27 | 0.2121 [0.1777, 0.2546] | 4.05 | 2.5038 [2.3928, 2.5933] |
| Subtraction | 48.14 | 10.16 | 0.2108 [0.2095, 0.2131] | 3.93 | 2.5688 [2.5281, 2.6463] |

EGCL now loads the two doubles once into XMM0 and XMM7. The selected
ADDSD or SUBSD writes XMM0, which feeds the final ADDSD. SBCL also
executes only one arm and has a shared ADDSD. EGCL still enters a
floating-point region, checks layouts and materializes the final
result. Allocation over ten calls dropped from 320 to 160 bytes.
Installed code grew from 539 to 977 bytes including fallback.

With `--double-choice integers`, omit `--typed` and use 250000000
iterations for both. An initial unconditional double path made this
control 4.72 times slower. Training on integers now gives identical
539-byte T2 bodies. The driver measured a CPU ratio of 1.0206
[1.0138, 1.0270]. T1 gained a bounded sample site, increasing this
function from 697 to 1042 bytes.

A temporary build inserted 16 NOPs before the floating-point region
and shifted the first ADDSD from 0xdf to 0xef. Comparing shifted to
normal on the addition arm, 32000000 iterations each, gave a paired
CPU ratio of 0.9966 [0.9963, 1.0075]. This includes the padding cost.

### Boxing the final double (eg2-ewx3q.3)

On the same EITHER-ADD workload, perf samples in the original constructor,
Eden::ensure and Objects::double together accounted for about 19% of cycles.
The old instance helper reserved 328 bytes of stack even for a double.
The new dispatcher compares the layout and tail-jumps to a dedicated
constructor. Its usual path checks the nursery cursor inline and writes
the header and payload. It still allocates 16 bytes per returned double.
The generated Lisp body and floating-point exception handling are unchanged.

Compare a release build of 62859f1cf with this runtime on Linux x86-64
(Core Ultra 7 255H). Repeat with `else`. For the integer control select
`integers`, omit `--typed` and use 250000000 iterations.

```sh
taskset -c 4 python3 bench/arithmetic/local.py BEFORE AFTER --double-choice then \
  --typed --default-promotion --iterations 40000000 --cpu --pairs 21
```

| Arm | Before (CPU ns/call) | After | Paired ratio (95% interval) |
|---|---:|---:|---:|
| Addition | 10.10 | 8.98 | 0.8875 [0.8821, 0.8939] |
| Subtraction | 9.97 | 8.88 | 0.8869 [0.8829, 0.8903] |
| Integers | 1.41 | 1.41 | 1.0005 [0.9978, 1.0034] |

An earlier 11-pair run had a noisy integer interval [0.9493, 1.2567],
so all three comparisons were repeated above. Inserting the same 16 NOPs
before the FP region in both builds gave 0.9059 [0.8907, 0.9101] for
addition in 11 pairs. These timings cover the entire short call.

### Returning a double to a named caller (eg2-ewx3q.4)

```lisp
(defun helper-sum (x y) (+ x y))
(defun use-helper (x y) (+ (helper-sum x y) y))
```

With automatic promotion the caller can now check the pinned definition,
load X and Y once, and execute both additions in one floating-point
region. The intermediate travels from XMM0 to XMM1 without a box. The
only allocation in ten successful calls was 160 bytes for the ten
return values. On a binding miss execution skips FP setup. A layout
miss or trap restores MXCSR. Both resume the original caller with
untouched arguments. The old T2 caller contained no ADDSD.

Compare the default Linux x86-64 bundle at 71ff97f28 with this change.
The old worker could compile before or after collecting 256 target
samples. The driver reports the old caller tier on stderr and checks
the new caller and both drivers stay in T2 during measurement.

```sh
taskset -c 4 python3 bench/arithmetic/local.py BEFORE AFTER --double-helper double \
  --typed --default-promotion --cpu --pairs 11 --baseline-iterations 15000000 \
  --iterations 40000000
```

CPU ns per call on a Core Ultra 7 255H. Each row is a separate run.
Both sides use DOUBLE-FLOAT declarations, speed 3 and safety 1 except
for the undeclared integer control.

| Baseline | Baseline ns | New ns | Paired CPU ratio (95% interval) |
|---|---:|---:|---:|
| Previous T2 | 45.92 | 8.67 | 0.1887 [0.1561, 0.1976] |
| Previous caller back in T1 | 50.07 | 8.64 | 0.1716 [0.1690, 0.1734] |
| SBCL | 7.56 | 8.61 | 1.1376 [1.0711, 1.1776] |
| SBCL with extra INLINE | 4.02 | 8.54 | 2.1214 [2.0762, 2.1893] |
| Previous T2, integers | 0.84 | 0.84 | 1.0001 [0.9999, 1.0003] |

For SBCL use `sbcl` as BEFORE and 50000000 baseline iterations. With
`--sbcl-inline` use 110000000. SBCL normally calls HELPER-SUM and
GENERIC-+. INLINE gives two adjacent ADDSD instructions. For integers
use `--double-helper integers`, omit `--typed` and run 360000000
iterations on both sides. In a separate placement check, 16 NOPs
before FP setup shifted the first ADDSD from 0xed to 0xfd in the new
caller. Comparing padded to normal at 40000000 iterations each gave
1.0222 [1.0183, 1.0299] including padding cost.

### Masked integer arithmetic (eg2-ewx3q.5)

```lisp
(defun mix-word (x y z)
  (declare (type (unsigned-byte 32) x y z) (optimize (speed 3) (safety 1)))
  (logand #xffffffff (+ (* x y) z)))
```

Each iteration feeds its result to the next. The benchmark checks the
final value independently by exponentiating the affine transformation.
Both systems get the same declarations and the same initial values.
Run the default release bundles on one CPU (Core Ultra 7 255H here).

```sh
taskset -c 4 python3 bench/arithmetic/local.py sbcl AFTER --masked-word \
  --cpu --default-promotion --pairs 15 --iterations 250000000
```

For the INLINE row add `--sbcl-inline --baseline-iterations 400000000`.
For the old EGCL row replace sbcl with the ae11698de build and use
`--pairs 11 --baseline-iterations 4000000`. CPU medians are ns per step.
Ratios are paired, candidate divided by baseline.

| Baseline | Baseline ns | New ns | CPU ratio (95% interval) |
|---|---:|---:|---:|
| Previous automatic T2 | 187.26 | 1.31 | 0.0070 [0.0069, 0.0071] |
| SBCL | 1.68 | 1.31 | 0.7796 [0.7786, 0.9043] |
| SBCL with explicit INLINE | 1.05 | 1.32 | 1.2551 [1.2529, 1.2569] |

The previous T2 called the standard multiplication function and used
generic arithmetic on overflow. For the fixed inputs #xffffffff,
#xfffffffd and #xfffffffb it allocated 64000 bytes per 1000 calls.
The new result was zero. T1 grew from 1092 to 1210 bytes and T2 from
848 to 1041 bytes including the checked fallback.

On x86-64 the new framed path combines the argument tags and range
checks with OR. A miss preserves all three arguments. R11 already
contains the tagged upper bound, also the required mask. The hot
arithmetic after those checks is

```asm
mov  %rdi,%rax
sar  $1,%rax
imul %rsi,%rax
add  %rdx,%rax
and  %r11,%rax
```

The shift removes one of the two tag factors before multiplication.
No intermediate escapes before the mask. SBCL uses SAR, IMUL, LEA
and AND. These are whole-loop measurements including caller overhead.

In a placement control 16 extra NOPs shifted IMUL from 0x3f to 0x4f.
The padded build cost 1.52 ns against 1.31 ns unpadded, ratio 1.1578
[1.1552, 1.1638], including the padding. Against SBCL it measured
0.9046 [0.9009, 0.9062]. This control preceded the named-type extension.
The unpadded MIX-WORD T2 bytes were identical after that extension.

### Keeping the product in a loop (eg2-ewx3q.7)

```lisp
(defun mix-loop (n x y z)
  (declare (type (unsigned-byte 32) x y z) (type fixnum n)
           (optimize (speed 3) (safety 1)))
  (dotimes (i n x) (setq x (logand #xffffffff (+ (* x y) z)))))
```

This puts the recurrence directly in the loop. The resident x86-64
selector follows checked arithmetic along single-predecessor edges
from a proven fixnum product. Every intermediate dies at its next
use. The final mask is a proven nonnegative fixnum. A poll, a join,
an unknown operand or another live use breaks the proof.

On the default Linux bundle the first thousand iterations starting
at #xffffffff with Y = #xfffffffd and Z = #xfffffffb went from 47808
allocated bytes to zero after promotion. Installed T2 shrank from
1331 to 822 bytes. The loop carries X in RSI across SAR, IMUL, ADD
and AND, then advances the index and polls. SBCL emits the same four
arithmetic instructions with a memory mask. EGCL loads the mask
into RDX on each trip.

```sh
taskset -c 4 python3 bench/arithmetic/local.py sbcl AFTER --masked-loop \
  --default-promotion --cpu --pairs 15 --iterations 320000000
```

Core Ultra 7 255H, CPU ns per iteration. For the previous code use
the 82048ae91 executable as baseline and pass `--pairs 11` and
`--baseline-iterations 4000000`. The driver checks the final word
by affine composition and verifies T2 before and after samples.

| Baseline | Baseline ns | New ns | Paired CPU ratio (95% interval) |
|---|---:|---:|---:|
| Previous EGCL | 172.49 | 1.26 | 0.0073 [0.0055, 0.0075] |
| SBCL | 1.25 | 1.26 | 1.0006 [0.9999, 1.0017] |
| Prototype with accumulator copy | 1.26 | 1.26 | 0.9997 [0.9016, 1.0005] |

Tying AND to its dying operand removed a move and seven padding bytes
without a resolved speed difference. Inserting 16 NOPs before SAR
shifted IMUL from 0xe8 to 0xf8. The padded to regular CPU ratio was
0.9998 [0.9992, 1.0006] including padding execution.

### Guarded inlining of masked helpers (eg2-ewx3q.7)

Re-run the named MIX-WORD workload above on Linux x86-64 with ordinary
automatic promotion. Use 30f5e55c4 for BEFORE. Substitute sbcl for BEFORE
for the typed comparison and add --sbcl-inline for the explicit INLINE run.

```sh
taskset -c 4 python3 bench/arithmetic/local.py BEFORE AFTER --masked-word \
  --default-promotion --cpu --pairs 11 --iterations 280000000
```

Core Ultra 7 255H, CPU ns per iteration. Each row is a separate paired run.

| Baseline | Baseline ns | New ns | Paired CPU ratio (95% interval) |
|---|---:|---:|---:|
| Previous EGCL | 1.34 | 1.26 | 0.9437 [0.9391, 0.9503] |
| Typed SBCL | 1.72 | 1.26 | 0.7292 [0.7064, 0.7330] |
| Typed SBCL with explicit INLINE | 1.07 | 1.26 | 1.1748 [1.1659, 1.1914] |
| Previous EGCL vs padded candidate | 1.31 | 1.26 | 0.9570 [0.9554, 0.9578] |

The caller compares the current binding with the pinned callable on each
iteration. The initial word and both constants fit the declared domain.
The final mask proves the same for the next iteration. The hot path
therefore needs no argument tests and executes SAR, IMUL, ADD, MOVABS
and AND after the guard. Redefinition exits before the original call.
The placement control inserts 16 executed NOPs before the binding guard,
moving IMUL from 0x92 to 0xa2. These numbers cover one recurrence.

### Products meeting at an integer join (eg2-ewx3q.9)

PICK-WORD computes `(logand #xffffffff (+ (if flag (* x y) (* x z)) z))`.
The driver alternates arms and feeds each result into the next iteration.
An independent Python check composes pairs of affine steps by squaring,
including the last unpaired step. Both EGCL functions must reach T2.

```sh
taskset -c 4 python3 bench/arithmetic/local.py BEFORE AFTER --masked-join \
  --default-promotion --cpu --pairs 11 --baseline-iterations 3000001 \
  --iterations 280000001
```

BEFORE is b0e19572c. The first measurement isolates this patch.
The remaining rows include the binary64 register change from PR #1394
on the EGCL builds. The installed PICK-WORD bytes were identical. For SBCL use sbcl in place of BEFORE
and omit --baseline-iterations. Add --sbcl-inline for explicit INLINE.
Linux x86-64, Core Ultra 7 255H, CPU ns per iteration.

| Baseline | Baseline ns | New ns | Paired CPU ratio (95% interval) |
|---|---:|---:|---:|
| Previous EGCL | 172.71 | 2.33 | 0.0135 [0.0134, 0.0138] |
| Previous EGCL with FP change | 171.83 | 2.33 | 0.0138 [0.0134, 0.0151] |
| Previous EGCL vs padded candidate | 172.80 | 2.74 | 0.0159 [0.0157, 0.0160] |
| Typed SBCL | 2.11 | 2.34 | 1.1026 [1.1007, 1.3337] |
| Typed SBCL with explicit INLINE | 1.49 | 2.33 | 1.5708 [1.4859, 1.5765] |

Each arm now executes SAR and IMUL and reaches one shared ADD and AND.
The promoted helper shrank from 1,130 to 549 bytes. For the large word
inputs in the worker test, both arms went from 64 bytes allocated per
call to zero. Adding 16 executed NOPs before each product raised the
time to 2.74 ns. This control includes both padding cost and placement.
The comparison measures a complete recurrence with a named call.

### Constant multipliers in masked chains (eg2-ewx3q.8)

Repeat the preceding MIX-WORD commands with 62c61d701 as BEFORE.
The inlined caller knows the multiplier is 4294967293. The final
mask retains 32 bits, so using -3 gives the same result. Multiplying
the tagged accumulator by that untagged immediate preserves its tag.
MOV, SAR and register IMUL become one instruction.

```asm
imul $-3, %rbx, %rax
add %r8, %rax
movabs $0x1fffffffe, %r11
and %r11, %rax
```

Linux x86-64, Core Ultra 7 255H, 11 pairs of 280 million iterations.
The placement control executes 16 NOPs before the binding guard and
moves IMUL from 0x8c to 0x9c.

| Baseline | Placement | Baseline ns | New ns | Paired CPU ratio (95% interval) |
|---|---|---:|---:|---:|
| Previous EGCL | Normal | 1.26 | 1.05 | 0.8336 [0.8333, 0.8338] |
| Previous EGCL | Shifted | 1.26 | 1.05 | 0.8335 [0.8329, 0.8337] |
| Typed SBCL | Normal | 1.69 | 1.05 | 0.6207 [0.5783, 0.6227] |
| Typed SBCL with explicit INLINE | Normal | 1.05 | 1.05 | 0.9947 [0.9942, 0.9956] |
| Typed SBCL with explicit INLINE | Shifted | 1.05 | 1.05 | 0.9953 [0.9922, 0.9956] |

Treat the sub-percent difference against explicit INLINE as practical
parity for this recurrence. A 33-bit mask distinguishes the multiplier
from -3. In that case the regression test requires a register multiply
and checks the low bits against Python integers.

### Reuse dead binary64 inputs (eg2-ewx3q.6)

Use the immediate multiplier build (#1393) as BEFORE. The promoted
two-add caller shrank from 739 to 735 bytes. Both ADDSD instructions
now update XMM0, with no intervening MOVAPD. The worker also checks
a branch join and tests both paths with FP traps enabled.

```sh
taskset -c 4 python3 bench/arithmetic/local.py BEFORE AFTER --double-helper double \
  --typed --default-promotion --cpu --pairs 15 --iterations 40000000
```

Linux x86-64, Core Ultra 7 255H, CPU ns per call.

| Build | Pairs | Before | After | Paired CPU ratio (95% interval) |
|---|---:|---:|---:|---:|
| First prototype | 15 | 8.66 | 8.67 | 0.9991 [0.9897, 1.0071] |
| Separate register assignment function | 15 | 8.81 | 8.55 | 0.9713 [0.9675, 0.9814] |
| Repeat | 21 | 8.84 | 8.62 | 0.9753 [0.9729, 0.9788] |

The first prototype generated the same two adjacent additions. The
two final runs favored the change, but the size of the timing effect
varied between builds. The reliable result is one fewer instruction.

### Guarded inlining across integer branch joins (eg2-ewx3q.10)

The same PICK-WORD recurrence above previously had seven stack stores
and seven stack loads around a call on every iteration. The promoted
caller now compares the current binding with the pinned target and
checks the Lisp predicate against NIL. The two arms use the known
multipliers, then share the add and mask.

```asm
cmp %r11, %rax
jne miss
cmp 0x20(%r15), %r8
je other
imul $-3, %rdi, %rax
jmp join
other:
imul $-5, %rdi, %rax
join:
add %rbx, %rax
movabs $0x1fffffffe, %r11
and %r11, %rax
```

The installed caller grows from 501 to 587 bytes, including cold recovery.
A changed binding or missing argument proof with a failed runtime check
resumes the original call before either product executes. The worker test
checks invalid input on the unselected arm, NOTINLINE and two calls to a
replacement that records every argument.

```sh
taskset -c 4 python3 bench/arithmetic/local.py BEFORE AFTER --masked-join \
  --default-promotion --cpu --pairs 11 --baseline-iterations 160000001 \
  --iterations 280000001
```

BEFORE is a92fb9ecc. For typed SBCL use sbcl and omit --baseline-iterations.
Add --sbcl-inline for explicit INLINE. Linux x86-64, Core Ultra 7 255H,
CPU ns per iteration. The placement experiment executes 16 NOPs before
the guard, moving the two products from 0xa9/0xb2 to 0xb9/0xc2.

| Baseline | Placement | Baseline ns | New ns | Paired CPU ratio (95% interval) |
|---|---|---:|---:|---:|
| Previous EGCL | Normal | 2.33 | 1.05 | 0.4490 [0.4478, 0.4498] |
| Previous EGCL | Shifted | 2.33 | 1.05 | 0.4489 [0.4468, 0.4500] |
| Typed SBCL | Normal | 2.11 | 1.05 | 0.4956 [0.4910, 0.4964] |
| Typed SBCL with explicit INLINE | Normal | 1.49 | 1.05 | 0.7038 [0.7032, 0.7064] |
| Typed SBCL with explicit INLINE | Shifted | 1.49 | 1.05 | 0.7040 [0.7009, 0.7060] |

The flag alternates predictably and both multipliers are constants.
These timings do not estimate the cost of unpredictable branches.

### Scalar double products and quotients

Compare default builds of 37f768771 and the candidate on Linux x86-64
(Core Ultra 7 255H, powersave, pinned to CPU 4 with taskset). Evaluate
one definition per fresh REPL, substituting / for * in the second run.

```lisp
(defun reverse-add (n x y)
  (dotimes (i n x) (setq x (* y x))))
```

For multiplication use x = 1d0 and y = 1.0000000000000002d0. For division
use x = 2d0 and y = 6d0, so the result alternates between 3 and 2.
Run 1,024 steps in T1, then ten calls of 30,780 steps separated by
10 ms. Continue training until (egcl-ext:function-tier 'reverse-add)
returns 2. Warm up with one million steps. Time repeated million-step
calls with GET-INTERNAL-RUN-TIME, checking each result against
1.0000000002220446d0 or 2d0 respectively. Use 12 calls for the baseline
and 350 products or 110 quotients of one million steps each for the
candidate. Confirm tier 2 again after timing.

Median CPU ns per step over 21 randomized blocks. Intervals are the
2.5th and 97.5th percentiles of 10,000 bootstrap resamples of the
median paired ratio (seed 4321). The placement control inserts 16 NOPs
before the step label in emit-double-reduction, shifting the arithmetic
instruction from offset 19 to 35 modulo 64.

| Operation | Before | After | Shifted | After / before (95% interval) |
|---|---:|---:|---:|---:|
| y * x | 76.46 | 0.853 | 0.854 | 0.01118 [0.01002, 0.01121] |
| y / x | 43.41 | 2.119 | 2.120 | 0.05484 [0.04494, 0.05544] |

The installed code grows from 320 to 1,054 bytes including recovery.
For 513 steps with x = 2d0 and y = 1d0, allocation drops from 8,208
to 16 bytes for either operation. These loops isolate repeated calls
with stable bindings and double operands.

### Repeated double operands

Use the scalar protocol above with baseline 78fe1d986 and this body,
substituting + for * for doubling.

```lisp
(defun self-step (n x)
  (dotimes (i n x) (setq x (* x x))))
```

Start squaring at -1d0 and doubling at 0d0 so a million steps stay
finite. Check 1d0 and 0d0 respectively. Use 12 baseline calls, 350
candidate calls for squaring and 110 for doubling. The 513-step
allocation probe starts both at 1d0. Each drops from 8,208 bytes to
16. The arithmetic instruction reads XMM0 twice, with no loop spills.
Including recovery, code grows from 307 to 980 bytes for squaring
and from 424 to 1,059 bytes for doubling.

| Operation | Before | After | Shifted | After / before (95% interval) |
|---|---:|---:|---:|---:|
| x * x | 29.00 | 0.642 | 0.643 | 0.02215 [0.02212, 0.02219] |
| x + x | 21.82 | 0.442 | 0.444 | 0.02035 [0.02025, 0.02057] |

CPU ns per step, 21 paired blocks on CPU 4. The 16-byte shift moves
MULSD from offset 19 to 35 and ADDSD from 57 to 9 modulo 64. These
stable inputs measure throughput. The worker tests use changing
values across polls and check overflow recovery separately.

A separate control with untyped SBCL 2.6.10 (speed 3, safety 1,
debug 0) on CPU 4 used generic arithmetic calls. Five warmup and
50 measured million-step calls per process gave median CPU times
of 4.22 and 4.23 ns per step respectively over 21 processes.

## Double sums at 2aabcfa9

![Two batches of checked double sums](reduction-2aabcfa9.svg)

The byte reduction also matched the end of a floating-point sum. Both
EGCL tiers emitted PSADBW and took the scalar fallback on every double.
Both now emit ADDSD, as SBCL does. Ten sums of 513 doubles allocated
164,320 bytes in the broken T2 path. The repaired T1 and T2 each allocate
160 bytes. The loop-worker test measures the reductions alone.

Feed [the checked loop](reduction.lisp) on standard input to each plain
EGCL build and SBCL. Require REDUCTION-PASSED. The [six groups](reduction-2aabcfa9.csv)
alternated b7517396, 2aabcfa9 and SBCL with the reverse on CPUs 0 and 1.
Each process ran two batches separated by 300 ms. Each batch checks
4,096 results, so these allocation counts also include validation.
First-batch medians fell from 55.10 to 1.05 ms and second-batch medians
from 68.41 to 3.34 ms. SBCL reported 2 and 3 ms with millisecond
resolution. These measurements cover the reduction and its result check.
