# Native named calls on Linux x86-64

All eight mixed-edge comparisons in the [357 samples](x64.csv) stayed
inside the provisional 1.05 CPU-time budget. The largest upper endpoint
was 1.0132. This checks the cost of using the same native calling
convention across independent producers. The [T1 and T2 comparison](#t1-and-t2-calls) measures different bodies.
Automatic tiering and real applications still need their own measurements.

T is [template output](emit.lisp). P is a [GNU assembly implementation](probe.S)
that independently emits instructions, relocation records, maps and resume
keys. The build compares complete EGC1 objects, then installs the selected
bodies in separate RX pages at the same relative offsets in every trial.
A mixed pair is compared with the homogeneous chain starting with the
same caller. Forwarding goes through an extra body, so each forward
iteration has two calls. Other iterations have one.

| Workload | All T, CPU ns/iteration | All P | TP / TT or TPT / TTT | PT / PP or PTP / PPP |
|---|---:|---:|---|---|
| One result | 0.9469 | 0.9408 | 1.0037 [0.9936, 1.0132] | 0.9998 [0.9953, 1.0078] |
| Eight results | 1.7248 | 1.7324 | 1.0016 [0.9952, 1.0088] | 1.0007 [0.9943, 1.0057] |
| Live homes | 1.0543 | 1.0650 | 0.9993 [0.9949, 1.0042] | 0.9889 [0.9845, 1.0029] |
| Forward | 1.4444 | 1.4366 | 0.9953 [0.9870, 1.0014] | 1.0015 [0.9931, 1.0081] |

The [typed SBCL control](control.lisp) took 0.8699 CPU ns per iteration
with speed 3, safety 1, debug 0, fixnums, a trusted single-result FTYPE
and NOTINLINE. The paired TT/SBCL ratio was 1.0918 [1.0706, 1.1014].
Each starts at 17, calls the increment function until the limit and
returns its final value. SBCL retired 21 instructions per iteration,
EGCL 40. EGCL checks both operand tags and overflow, writes arguments
into tagged homes and reloads the sum from its home to return it.
These are total loop costs including the limit check.

## What the probes check

* The [installed caller](T-loop.asm) at 0x53 loads the binding slot and
  calls through the callable's entry at offset 5. On success it checks
  carry, stores RAX and jumps back. No conversion, scratch clearing,
  result count dispatch, host call, dynamic binding or argument allocation
  occurs along that path. Every warmed sample reported zero Lisp heap
  bytes. Allocation counters cover the nursery and number arena.
* The [eight-value producer](T-step8.asm) checks capacity and writes
  five untraced words after the three register results. Warmup grows
  scratch once. The same caller takes only the primary. A separate call
  checks all eight values. The pressure caller retains the bound and four
  extra tagged inputs in stack homes across every call, then returns those
  inputs with the final primary. The baseline spills at entry, so the
  extra homes require no repeated saves inside the loop.
* Every timed result is checked. In a separate validation build each
  destination in turn gets an entry counter using the otherwise unused
  execution deopt word. All relocated PCs shift with the added instruction.
  Each edge must be taken 257 times. The runner also checks arity failure.
  The probes have no adaptive policy, GC polls or background compilation.

## Reproduce

Run from the root on Linux x86-64 with GNU binutils, GCC, Cargo, SBCL,
Python and user-mode perf access. Use a fresh output path. The runner
writes disassembly for all bodies under build. Only use trusted local
compiler output with the native adapter.

```sh
mkdir -p build
python3 bench/calls/run.py build/calls.csv
python3 bench/calls/summarize.py build/calls.csv
python3 bench/calls/test_matrix.py
```

For a path check without counters use `--blocks 1 --no-perf`. The
summary rejects incomplete studies and exits nonzero on a budget miss.

The recorded run used the runtime at 6e627fc, Cargo release, rustc 1.94.1,
SBCL 2.6.10, GNU assembler 2.47, Intel Core Ultra 7 255H, CPU 0,
performance governor, Linux 7.3.4-200.fc44.x86_64. Each of 21 blocks
randomizes 17 fresh processes. Each warms one 4,194,304-iteration batch
then runs whole batches for at least 200 ms of monotonic time. Ratios
are medians of paired process CPU time per iteration with 95% intervals
from 10,000 bootstrap resamples. Both random seeds are 771. User-mode
perf counts include the timing handshake. These are local results.
Dedicated-machine release evidence remains outstanding.

## Where the instructions go

Run `sh bench/calls/inspect.sh` at the repository root to reproduce
[the full x86-64 listing](compare-x64.asm). The probe installs and runs
each EGCL pair for 2²² calls starting at 17, checks the final value and
requires zero deoptimizations. It disassembles SBCL 2.6.10 from the
external entry, including the arity and type checks usually hidden by
DISASSEMBLE. Addresses and linkage offsets can vary.

These counts follow one successful loop iteration, including the limit
test and the callee's frame setup and return. They exclude loop entry,
the final exit and all cold branches. Count the instructions executed,
not the lines of bytes in the listing.

| Pair | Caller | Callee | Total |
|---|---:|---:|---:|
| T1 | 15 (0x23–0x6a) | 25 (0–0x77) | 40 |
| Previous T2 (B) | 15 (0x47–0x99) | 19 (0–0x4e) | 34 |
| T2 (O) | 14 (0x3f–0x86) | 18 (0–0x47) | 32 |
| SBCL speed 3, safety 1, debug 0 | 10 (L1 through JL) | 11 (entry through RET, skip trap) | 21 |

The EGCL inputs are hand-built Core for the same loop, with no inline
observations. The existing template control uses FIXNUM-ADD with a
failure exit. The [register probe](inspect.lisp) uses ADD with recovery
into its own generic baseline. SBCL compiles [Lisp](control.lisp) with
fixnum declarations, NOTINLINE and a trusted single-fixnum result.
The caller can rely on that result type. EGCL rechecks the returned
value at the next comparison. The paired timings below include all four rows.

* Dispatch takes two dependent loads in all four paths. EGCL loads
  the callable from a RIP-relative slot and calls [RAX+5]. The entry
  at byte 8 is addressed relative to the pointer tagged 3. SBCL loads
  the linkage table from [R12+41] and calls through a slot in that table.
* SBCL saves the limit in the caller, makes the frame there, and passes
  and receives X in RDI. ECX holds the tagged argument count 2. Its
  callee pops the return address into the caller-built frame. ADD RDI,2
  and JO implement the increment and overflow check.
* EGCL passes X in RDI with raw count 1 and builds the frame in the
  callee. It returns the primary in RAX and count in RCX. The caller
  tests carry for a pending transfer even when ignoring extra values.
  SBCL's single-result control has no such branch.
* T2 now emits ADD RDI,2 in the callee. The caller spills the live
  limit, copies X from RDX to RDI and calls. It still stores RAX and
  reloads both loop values after the call. The earlier T2 code spilled
  both before the call and reloaded X in the caller and callee.

## T1 and T2 calls

The [441 samples](registers-x64.csv) compare fixed choices for every
function body. T1 and T2 use the same public entry. T2 now uses
incoming argument registers directly and resolves outgoing register
cycles with parallel moves. A live value needed across the call still
has a writable home. Calls that reserve a packet before dispatch
use homes because the reservation helper can clobber registers.

Median process CPU ns per iteration, with callers listed first.
Forward iterations include two calls. The T1/T2 and T2/T1 columns then
mean T1/T2/T1 and T2/T1/T2. The final column reports the paired
all-T2 ratio and 95% bootstrap interval against the previous T2.

| Case | T1/T1 | T1/T2 | T2/T1 | T2/T2 | Previous T2 | T2 / previous |
|---|---:|---:|---:|---:|---:|---|
| One value | 1.0158 | 0.8289 | 1.1717 | 0.8965 | 0.9219 | 0.9602 [0.9460, 0.9724] |
| Eight values | 1.9109 | 1.3633 | 1.9267 | 1.4564 | 1.5693 | 0.9249 [0.9226, 0.9371] |
| Live homes | 1.1502 | 0.8911 | 1.4620 | 1.1633 | 1.4110 | 0.8230 [0.8117, 0.8349] |
| Forward | 1.5496 | 1.5326 | 1.3652 | 1.3772 | 1.4329 | 0.9468 [0.9431, 0.9646] |

The typed SBCL control took 0.9380 CPU ns. T2/T2 divided by SBCL was
0.9548 [0.9401, 0.9637] on this synthetic one-value case. The T2/T1
ratio against T2/T2 was 1.2939 [1.2731, 1.3062]. Both the work inside
the callee and its code placement can differ. The 1.05 ABI budget in
[validation](../../docs/developer/validation.md) applies only to identical bodies.
This experiment does not establish an isolated transition cost or
predict application performance.

Reproduce with

```sh
mkdir -p build
python3 bench/calls/run.py --registers --cpu 0 --no-perf build/registers.csv
python3 bench/calls/summarize.py --registers build/registers.csv
```

The raw labels T, O and B select T1, T2 and T2 with register arguments
disabled. B reproduces the earlier one-value machine code from 521ccf8.
The trial used that revision plus this change, Cargo release, rustc
1.94.1, SBCL 2.6.10, Linux 7.3.4-200.fc44.x86_64, Intel Core Ultra 7
255H, CPU 0, performance governor. The same clocks, warmup and seed as
above apply to 21 randomized blocks of 21 processes. Hardware counters
were disabled. Every EGCL case checked the result, zero warm allocation,
zero deoptimizations and 257 entries per edge in an instrumented run.
The text and metadata columns count selected bodies only. T2 installation
time includes reading and installing each required T1 recovery body.

## What made T2 calling T1 slow?

On the Core Ultra 7 255H, the one-result caller is sensitive to loop
placement. With four additional live values the preview allocator also
spills unchanged inputs around every call. Both effects survive when
the T1 callee is installed as a specialized body.

These are median user cycles per complete iteration, including the
comparison and increment. T means T1 and O means T2, caller first.

| Experiment | TT | TO | OT | OO |
|---|---:|---:|---:|---:|
| Original page allocation | 4.58 | 3.78 | 5.25 | 4.07 |
| Same relative pages, both offsets 0 | 4.58 | 3.76 | 5.29 | 4.07 |
| Same relative pages, both offsets 16 | 4.61 | 3.78 | 4.67 | 3.83 |
| Four additional live values, offsets 0 | 5.12 | 4.04 | 6.51 | 5.34 |

**Matched bodies.** The placement harness reserves a recovery page
before each active body even for T1. I installs the T1 object through
the specialized installation path, with the same relative entry PC and
relocated bytes. OI/OT was 0.9984 [0.9832, 1.0153] in the front-end
sweep and 0.9914 [0.9797, 1.0300] under pressure. There is no sign of
a 15–29% tier transition charge in these controls. The ordinary call
does not branch on the installed tier.

**One result.** Switching from the T2 leaf to T1 adds seven retired
instructions and one branch with either caller. The T1 leaf materializes
the constant, checks both operands and round-trips through stack homes.
T2 tests the input and adds an immediate. In the placement run, TT−TO
cost 0.815 [0.795, 0.830] cycles. The extra interaction (OT−OO)−(TT−TO)
was 0.401 [0.295, 0.518] cycles. This separates the common leaf cost
from the caller-dependent part without assuming isolated function times.

The [T2 backedge](compare-x64.asm) targets +0x3f. Shifting only the
caller one byte takes OT from 5.20 to 4.81 cycles, a paired ratio of
0.923 [0.895, 0.938]. IDQ_BUBBLES.CORE drops from 4.53 to 0.94 per
iteration. Moving 64 bytes restores 5.26 cycles and 4.33 bubbles.
OT still retires 39 instructions. Branch and L1 instruction misses
are below 0.001 per iteration in the placement run. This implicates
instruction delivery and alignment. Moving the whole body also moves
the return PC, so it cannot identify a single offending instruction.
R replaces the result reload with a register move plus padding at
fixed PCs. RT/OT was 1.036 [1.023, 1.065]. That edit does not fix it.

**Live values.** T2 stores RSI, RDI, R8 and R9 at +0x81 through +0x96
and reloads them at +0xca through +0xdf on every iteration. The loop
does not use those inputs until it exits. OT retires 47 instructions
versus 40 for TT. Moving only the caller does little here. H gives
the same T2 allocator two registers so the four inputs stay in homes.
At offset zero this removes eight instructions and takes OT from 6.51
to 4.73 cycles, HT/OT 0.736 [0.714, 0.749]. HO/OO is 0.717
[0.714, 0.737]. HT/OT ranges from 0.729 to 0.819 across seven
offsets. Changing banks also changes code layout. The result supports
keeping unused call-live ranges in memory through the loop. It does
not justify shrinking the production register bank.

**Scope and reproduction.** Linux x86-64, CPU 0, Cargo release,
same warmup, instrumented checks and clocks as above. Each CSV has
nine randomized blocks with seed 771. Intervals are paired median
95% bootstrap estimates using 10,000 resamples. CPU frequency varied
substantially here. Use hardware cycles for attribution only. These
runs do not replace the dedicated CPU-time budget or measure adaptive
tiering. No default placement or allocator policy changed.

Run from the root with perf access on a compatible Intel core. The
front-end events are model specific. Use fresh output paths. The
CSV kernel column holds caller and leaf offsets in bytes or stock.
The specialized metadata controls hold relative addresses fixed across
processes, allowing ASLR. Installation time includes padding bodies.

```sh
mkdir -p build
python3 bench/calls/placement.py build/layout.csv 9
python3 bench/calls/placement.py build/delivery.csv 9 --frontend
python3 bench/calls/placement.py build/live.csv 9 --frontend --pressure
python3 bench/calls/placement.py build/homes.csv 9 --bank
python3 bench/calls/attribution.py bench/calls/placement-x64.csv
python3 bench/calls/attribution.py bench/calls/frontend-x64.csv
python3 bench/calls/attribution.py bench/calls/pressure-x64.csv --pressure
python3 bench/calls/attribution.py bench/calls/bank-x64.csv --bank
```

## Profiling cost

[63 samples](profiles-x64.csv) on Linux x86-64, Core Ultra 7 255H,
CPU 0, release, 21 randomized blocks as above. Both bodies are T1.
The one-result caller tests the limit, invokes a checked increment
and jumps back. Each sample validates the result, zero warm allocation
and zero deoptimizations. The instrumented cases check actual heat
including warmup against the known trips. Ratios are paired medians
against TT with 95% bootstrap intervals.

| Instrumentation | Cycles/iteration | Instructions | Cycle ratio |
|---|---:|---:|---:|
| TT off | 4.581 | 40.00 | 1.000 |
| WW entries and backedges | 6.557 | 52.00 | 1.426 [1.414, 1.441] |
| SS heat plus call and branch samples | 10.938 | 73.05 | 2.392 [2.386, 2.401] |

This stresses a tiny leaf called on every iteration. Instrumentation
also changes layout. The results include both effects and do not
estimate overall application cost. Two shorter experimental sequences
gave mixed results. Checking carry after ADD gave 6.42 and 12.92
cycles for WW and SS. Direct RIP-relative load and store for heat
gave 8.12 and 11.37. The retained implementation checks saturation
before adding. Automatic activation remains gated on eg2-5u3.

```sh
mkdir -p build
python3 bench/calls/run.py --profiles --cpu 0 build/heat.csv
python3 bench/calls/summarize.py --profiles build/heat.csv
```

## Loop header alignment

The [placement sweep](alignment-x64.csv) uses nine randomized blocks on
Linux x86-64, Core Ultra 7 255H, CPU 0. Each caller runs with T1 (T)
and register T2 (O) leaves. O and G callers are the register preview
and general SSA stack path. A and L request 16-byte alignment for those
callers respectively. The leaf stays at offset zero. Entries at offsets
0, 1, 8, 16, 32, 48 and 64 exercise different instruction boundaries.
The placement harness holds the window and recovery page arrangement
constant. It checks the result, counts calls separately and requires
zero warm allocation and deoptimizations. The summarizer checks code
size growth against the expected padding at every offset.

At page-aligned entry O's header is at +63 in 209 bytes. One byte of
padding reduced cycles with a T leaf from 5.260 to 4.806. G starts its
loop at +35 in 158 bytes. Aligning it to +48 costs 13 bytes and **raises**
cycles with a T leaf from 4.593 to 4.747, a paired ratio of 1.0329
[1.0260, 1.0577]. With an O leaf the ratio was 1.0364 [1.0336, 1.0372].

The [boundary experiment](boundary-x64.csv) tests a narrower policy in
11 randomized blocks. D and E add one NOP before the corresponding O
and G headers only at byte 63 modulo 64. Entry offsets 0 and 28 put
both original headers there. The branch target and label resume PC
move together. Ratios are medians of paired cycles per iteration with
95% bootstrap intervals. Each side reports its own median cycles.

| Caller | Leaf | Plain | Padded | Ratio [95% CI] | Front-end bubbles per iteration |
|---|---|---:|---:|---:|---:|
| O | T | 5.301 | 4.893 | 0.9287 [0.9098, 0.9451] | 4.197 → 0.957 |
| O | O | 4.084 | 3.841 | 0.9443 [0.9278, 0.9469] | 2.899 → 0.341 |
| G | T | 5.118 | 4.624 | 0.9018 [0.8974, 0.9105] | 4.751 → 0.766 |
| G | O | 4.029 | 3.766 | 0.9354 [0.9339, 0.9357] | 2.973 → 0.006 |

Padding shifts the rest of the body as well. These results support a
one-byte budget for this x86-64 layout. They cannot isolate the first
instruction from the remainder of the loop or predict application speed.

```sh
python3 bench/calls/placement.py build/alignment.csv 9 --alignment
python3 bench/calls/attribution.py build/alignment.csv --alignment
python3 bench/calls/placement.py build/boundary.csv 11 --boundary
python3 bench/calls/attribution.py build/boundary.csv --boundary
```

## Global allocation under pressure

Each matrix has nine randomized blocks on CPU 0 of the same Core Ultra
host, at caller offsets 0, 16 and 32 with a page-aligned leaf. The leaf
is T1 (T) or preview T2 (O). The table shows page-aligned medians per
iteration and paired cycle ratios with 95% bootstrap intervals. Counts
include the leaf. These are Core microbenchmarks with no speculative
exits or timed allocation.

| Loop and caller comparison | Leaf | Control cycles | New cycles | Ratio [95% CI] | Loads | Stores |
|---|---|---:|---:|---:|---:|---:|
| Unchanged values, N/O | T | 6.573 | 4.603 | 0.6998 [0.6918, 0.7078] | 13 → 10 | 12 → 7 |
| Unchanged values, N/O | O | 5.293 | 3.772 | 0.7127 [0.6980, 0.7174] | 10 → 7 | 10 → 5 |
| Arithmetic, F/V | T | 13.497 | 11.024 | 0.8157 [0.8009, 0.8216] | 36 → 25 | 21 → 17 |
| Arithmetic, F/V | O | 12.330 | 10.250 | 0.8360 [0.8301, 0.8415] | 33 → 22 | 19 → 15 |

[Unchanged inputs](allocated-x64.csv) compares preview O, two-register
preview H and globally assigned N. N keeps the limit and four extra
values in their homes through the call. The x86-64 loop at +64
reloads the limit and only writes the primary result. O writes all
five extra homes before every call. The branch and comparison code
also differ, so these ratios measure the whole caller change.

[Arithmetic](mixed-x64.csv) compares stack selection V with two-register
J and full-bank F allocation of the same selected SSA. After each call
the loop masks each lane and the counter to 16 bits, adds each pair of
cyclic neighbors and adds the counter to each sum. An independent Rust
recurrence checks all five returned values after 257 and 2²² calls.
Mixed callers install without a recovery target because J needs extra
spill slots and the direct resume path requires equal frame shapes.
J took 21.858 cycles with T at offset zero. Its first-fit spill coloring
rotated values between slots on successive edges.

Run from the root with user perf access and fresh output paths.

```sh
python3 bench/calls/placement.py build/allocated.csv 9 --allocated
python3 bench/calls/attribution.py build/allocated.csv --allocated
python3 bench/calls/placement.py build/mixed.csv 9 --mixed
python3 bench/calls/attribution.py build/mixed.csv --mixed
```

### Spill slot reuse across block boundaries

The [repeat run](stable-spills-x64.csv) uses the same mixed commands
after giving carried names first choice of their incoming spill slots.
Use revision cb53411 to reproduce the original coloring. With a T1
leaf at offset zero, J dropped from 46 loads and 36 stores to 34 and
24 per iteration. Median cycles fell from 21.858 to 15.289 across
separate runs. V measured 13.535 and F measured 11.053 in the repeat.
J still loses to stack selection. With all registers, the paired F/V
cycle ratio was 0.8170 [0.8055, 0.8209]. The two-register restriction
is an artificial stress test.

## Placement of the globally allocated NAMED caller and leaf

The [placement study](named-layout-x64.csv) runs the data-dependent
[NAMED kernel](../kernels.lisp) on a Core Ultra 7 255H, Linux x86-64,
CPU 0. One T2 caller executes a named addition per vector element.
TOP tests the bound at the head. BOTTOM uses SSA rotation. Stock and
ties select the ordinary allocator and experimental register preferences.
The leaf is either T1 or globally allocated T2. Both install a fresh
body and promote through the same callable. The runner checks both
entry addresses and holds page order fixed. It also checks identical
caller objects across leaf choices and identical leaves across caller
policies. After timing, every process tests a ratio mutation and rebinds
the function to subtraction.

Each of 21 randomized blocks contains all 32 combinations. Offsets in
bytes from the respective page starts are (caller, leaf). Each sample
runs at least 200 ms in a fresh process. Compilation precedes the study.
The repeated compilation field records a single preparation per policy
and cannot measure compilation variance. Other tests ran concurrently
on separate CPUs. Ratios use the median of paired ratios across matching
cells within each block, then the median and 95% bootstrap interval
across blocks. The intervals describe this machine and these offsets.

Median cycles per element, including the leaf, were as follows. Every
cell retired 66 instructions per element to two decimal places. The
tie preference reduced caller text from 676 to 673 bytes.

| Caller | Leaf | Allocation | (0, 0) | (0, 16) | (16, 0) | (16, 16) |
|---|---|---|---:|---:|---:|---:|
| TOP | T1 | Stock | 7.796 | 8.212 | 8.235 | 8.618 |
| TOP | T1 | Ties | 8.239 | 8.238 | 8.230 | 8.647 |
| TOP | T2 | Stock | 8.204 | 8.192 | 8.283 | 8.666 |
| TOP | T2 | Ties | 7.719 | 8.242 | 8.238 | 8.642 |
| BOTTOM | T1 | Stock | 8.228 | 8.618 | 7.755 | 8.234 |
| BOTTOM | T1 | Ties | 8.239 | 8.628 | 7.802 | 8.237 |
| BOTTOM | T2 | Stock | 8.245 | 8.624 | 8.236 | 8.274 |
| BOTTOM | T2 | Ties | 8.256 | 8.641 | 8.242 | 8.244 |

Moving the leaf by 16 bytes increased cycles by a factor of 1.0492
[1.0444, 1.0541] for T1 and 1.0453 [1.0404, 1.0505] for T2. Moving
the caller gave 0.9965 [0.9859, 1.0057] and 1.0107 [1.0005, 1.0207].
The stock BOTTOM/TOP wall ratios were 1.0040 [0.9960, 1.0093] with
T1 and 1.0049 [0.9981, 1.0152] with T2. All four ties/stock wall
intervals also include parity. Leave rotation and ties opt-in.

Matching all other factors, T1/T2 leaf cycles were 0.9996 [0.9975,
1.0011] and wall time was 0.9972 [0.9949, 1.0024]. Placement can
favor either tier in a single cell. This measures the whole named
loop with different leaf bodies. The identical-body ABI gate remains
separate. Two offsets cannot establish a universal alignment policy.

Run on Linux x86-64 with CPU 0 and user performance counters available.

```sh
python3 bench/named_layout.py build/named-layout.csv
python3 bench/named_layout.py --report build/named-layout.csv
python3 bench/test_report.py
```

## T1 frame initialization on Linux x86-64

Run from the new checkout. Create a separate baseline checkout at
73847b5. The new example binary runs both sets of objects. Use the
same CPU and omit hardware counters for these CPU-time measurements.

```sh
cargo build --release --offline --locked --example calls
taskset -c 5 python3 bench/calls/frames.py "$before" . >frames.csv
taskset -c 5 python3 bench/calls/frames.py "$before" . --sizes 7 8 9 31 383 384 >limits.csv
```

The ordinary TT named-call loop increments a fixnum once per call.
Only the STEP1 frame size varies. The first argument and the increment
must survive entry, and the loop must return the expected sum. Each
trial warms the body and times at least 200 ms. An instrumented run
separately verifies 257 entries. Divide CPU nanoseconds by operations
within each process before taking medians. These synthetic local slots
isolate clearing costs. See the [Babel trials](../fasl/babel.md) for
application measurements.

[Seven randomized blocks](frames-x64.csv) on one host gave the
following medians in CPU ns per iteration. The third column uses
[an experimental threshold](frames-rep-x64.csv) of 32 slots for
REP STOSQ and scalar stores below that point.

| Local slots | Original | REP at 32 | Paired stores from 8, REP at 384 |
|---:|---:|---:|---:|
| 32 | 3.98 | 8.15 | 2.42 |
| 64 | 7.18 | 11.86 | 3.99 |
| 128 | 13.72 | 14.73 | 7.36 |
| 256 | 26.73 | 17.95 | 13.81 |
| 512 | 52.50 | 23.98 | 24.21 |
| 1023 | 104.21 | 36.54 | 37.10 |

The REP experiment used its own paired control. Its ratio at 32 slots
was 2.054, which rules out using REP across this range. In the final
[boundary trials](frames-limits-x64.csv), median paired ratios at
7, 8, 9, 31, 383 and 384 slots were 0.996, 0.778, 0.761, 0.620, 0.517
and 0.559. At 384 slots the smaller encoding trades some throughput
against the preceding size. These thresholds are tuning choices for
this CPU. The ABI requires initialized tagged slots before a poll.
