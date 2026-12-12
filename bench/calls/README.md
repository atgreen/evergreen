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
[validation](../../docs/validation.md) applies only to identical bodies.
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
