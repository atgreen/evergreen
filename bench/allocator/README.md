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
