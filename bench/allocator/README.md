# T2 register assignment cost

This study compares the allocator at `55cacab` with single-float register
assignment. Both compiler versions run on the same x86-64 host. The Arm
rows measure the compiler targeting AArch64. No target code is executed
during timing.

Each workload has six arithmetic operations, a poll and a multiple-value
return. The [single-float fixture](../../tests/single.lisp) exercises
overlapping intermediates, a repeated input and a live result across a
poll. The integer control uses guarded ADD and SUB. Both use a restricted
bank of two tagged registers. The new allocator also has its default
floating-point bank. The earlier compiler uses canonical stack slots for
single-float operations, which do not count as spill slots in the CSV.

Each sample uses a fresh SBCL process, builds a live machine once per
case, warms up 100 assignments and collects before timing. Each timed
batch runs at least 100 ms of process CPU time, including any intervening
collection. It covers assignment, edge moves, recovery recipes and the
verifier. Selection, liveness and code emission are outside the timer.
The CSV includes total bytes consed and the sum of spill counts over all
assignments in each batch.

## Reproduction

Run from the repository root on Linux with a free logical CPU. The runner
creates a new CSV and alternates revision order across 12 pairs.

```sh
dir=$(mktemp -d)
git archive 55cacab compiler | tar -xf - -C "$dir"
sbcl --script abi/generate.lisp "$dir"
taskset -c 0 python3 bench/allocator/run.py "$dir/results.csv" \
    --base "$dir" --abi "$dir/abi.lisp"
python3 bench/allocator/run.py bench/allocator/single-x64.csv
```

## First single-float allocator

[Raw samples](single-x64.csv) from CPU 0 of an Intel Core Ultra 7 255H
running SBCL 2.6.10 on Linux. Times are medians in microseconds per
assignment. Ratios are medians of paired current/base CPU times with
95% percentile bootstrap intervals over 12 pairs and 10,000 resamples.

| Core | Target | Base µs | Current µs | Ratio | 95% interval |
|---|---|---:|---:|---:|---:|
| Single | x86-64 | 72.639 | 73.395 | 1.0096 | 0.9959–1.0161 |
| Single | AArch64 | 71.868 | 77.154 | 1.0711 | 1.0598–1.0842 |
| Integer | x86-64 | 66.904 | 67.103 | 1.0027 | 0.9924–1.0112 |
| Integer | AArch64 | 67.300 | 67.192 | 1.0012 | 0.9985–1.0054 |

Only the Arm single-float case showed a clear increase. These small
graphs measure compiler costs under pressure. They establish no timing
result for the emitted code. Disassembly of the x86-64 pressure fixture
with zero, one and two registers in each bank showed 12, 8 and 6 input
tag comparisons respectively. The high-register case uses XMM14 and
XMM15. The two inputs after the poll must be checked again.

## Indexed register ownership

The first version searched the register bank for each input. The next
version records the owner of each physical register and the current
register of each SSA name. The verifier uses a mask for bank membership.
The [paired comparison](indexed-x64.csv) uses the same setup with
`c68ef98` as the base. To repeat it, substitute that revision in the
archive command above.

| Core | Target | Base µs | Indexed µs | Ratio | 95% interval |
|---|---|---:|---:|---:|---:|
| Single | x86-64 | 72.690 | 70.928 | 0.9710 | 0.9639–0.9794 |
| Single | AArch64 | 76.581 | 70.784 | 0.9294 | 0.9123–0.9382 |
| Integer | x86-64 | 66.752 | 67.036 | 1.0047 | 0.9923–1.0102 |
| Integer | AArch64 | 66.921 | 67.093 | 1.0039 | 0.9954–1.0090 |

A [fresh comparison against 55cacab](recheck-x64.csv) checks the total
change directly. The single-float intervals now include parity. The
integer control was slightly slower in this comparison. Neither previous
experiment isolated a clear change in the integer control. Retain these
measurements and investigate before claiming unchanged integer costs.

| Core | Target | Base µs | Indexed µs | Ratio | 95% interval |
|---|---|---:|---:|---:|---:|
| Single | x86-64 | 71.154 | 70.638 | 0.9923 | 0.9796–1.0010 |
| Single | AArch64 | 71.120 | 70.802 | 0.9970 | 0.9830–1.0098 |
| Integer | x86-64 | 66.040 | 66.998 | 1.0153 | 1.0042–1.0223 |
| Integer | AArch64 | 67.011 | 67.534 | 1.0053 | 1.0001–1.0177 |

All nine x86-64 single-float fixture objects and the AArch64 assembly
for the five assigned variants matched the first allocator byte for byte.

## Register occupancy and spill reuse

The [integer recheck](chain-before-x64.csv) compared `09b5f89` with
`55cacab` on a short integer control and a longer dependency chain. The
short-control intervals included parity on both targets. The long chain
was about 1% faster. These results do not establish a consistent penalty
for integer-only compilation from the single-float changes.

Previously every register and spill-slot probe could scan the earlier
assignments to that location. The new allocator checks register occupancy
by live position and tracks the latest end of each spill slot. The
[paired comparison](occupancy-x64.csv) uses `09b5f89` as the base. The
chain has 128 checked integer updates rotating through four accumulators,
two available registers and a final four-value return. Warmup and timing
use groups of four assignments for this larger graph. The short control
still uses groups of 100. All ratios use process CPU time on the same
SBCL host as above.

| Core | Target | Base µs | New µs | Ratio | 95% interval |
|---|---|---:|---:|---:|---:|
| Chain | x86-64 | 2171.857 | 1178.510 | 0.5422 | 0.5411–0.5480 |
| Chain | AArch64 | 2165.917 | 1174.215 | 0.5412 | 0.5389–0.5481 |
| Integer | x86-64 | 66.908 | 60.698 | 0.9113 | 0.9068–0.9166 |
| Integer | AArch64 | 66.959 | 60.732 | 0.9108 | 0.9050–0.9266 |

A [separate comparison with 55cacab](occupancy-control-x64.csv) includes
both the single-float and occupancy changes. Integer ratios were 0.9239
[0.9051, 0.9282] for x86-64 and 0.9083 [0.8993, 0.9127] for Arm.
Single-float ratios were 0.9023 [0.8888, 0.9075] and 0.9106
[0.8990, 0.9210] respectively.

The generated code matched `09b5f89` byte for byte across 40 configurations
per backend. The comparison covered the single-float pressure fixture,
the eight-accumulator native stress test, the rotation fixture and the
four-accumulator chain, using zero, one, two, four and all available
tagged registers with tie preferences off and on. It compared x86-64
objects and Arm assembly text. The native stress test checks all eight
results and two references to the same moved object, including a late
deoptimization with the spill slots still in use.

To measure the long chain against the previous allocator, run the
following from the repository root. Use `--current` to supply an archived
candidate tree when comparing two earlier revisions.

```sh
dir=$(mktemp -d)
git archive 09b5f89 compiler | tar -xf - -C "$dir"
sbcl --script abi/generate.lisp "$dir"
taskset -c 0 python3 bench/allocator/run.py "$dir/chain.csv" \
    --chain --base "$dir" --abi "$dir/abi.lisp"
```

To compare emitted code using the same temporary directory, run

```sh
sbcl --script bench/allocator/emit.lisp "$dir/abi.lisp" "$dir" "$dir/base"
sbcl --script bench/allocator/emit.lisp "$dir/abi.lisp" . "$dir/new"
cmp "$dir/base.bin" "$dir/new.bin"
cmp "$dir/base.s" "$dir/new.s"
```
