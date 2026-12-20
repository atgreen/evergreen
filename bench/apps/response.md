# Reoptimizing a filter when the inputs change

The [one-pole filter](response.lisp) starts with integers, then processes
constant input segments at two decay rates. The filter advances 622,592
samples per measured request. Each step calls an ordinary, redefinable
Lisp function to scale the current level, then adds the drive. The two
final levels must match independent double-precision calculations exactly.

**EGCL took 4.0–4.5 ms and SBCL took 11.8–12.0 ms** on this workload.
The first EGCL version assumed integers. The next one used the new
double samples to keep the filter state in registers.

## Steady state

| Core | Active code | M instructions | Calls | Time (ms) |
|---:|---|---:|---:|---:|
| 4 | EGCL T2 | 13.580 | 66,778 | 4.52 |
| 4 | SBCL | 112.971 | 3,190,418 | 11.99 |
| 5 | EGCL T2 | 13.585 | 66,755 | 4.03 |
| 5 | SBCL | 112.972 | 3,190,426 | 11.80 |

A separate control on core 4 kept both EGCL versions in T2. The
experimental version that suppressed the failed integer inline and
kept the ordinary call took 38.95 ms and 338.3 million instructions.
Using the fresh operands to specialize the same call took 4.60 ms and
13.6 million instructions. Both controls took eight transition exits.
The generic control was a local build used to isolate the effect of
specialization. It is included in the raw data.

## Where the calls went

SBCL’s undeclared loop calls GAIN, which calls GENERIC-*. ADVANCE calls
GENERIC-+ twice for the filter and the index, then GENERIC-< for the
test. That is five calls per step. EGCL checks the binding on every
iteration. These are the hot sequences from the installed bodies,
with addresses and some operand moves omitted.

```text
EGCL T2                        SBCL
cmp    rax,r11                 call GAIN
jne    fallback                  call GENERIC-*
movapd xmm3,xmm0               call GENERIC-+
mulsd  xmm3,xmm1               call GENERIC-+
addsd  xmm3,xmm2               call GENERIC-<
movapd xmm0,xmm3
add    rdx,2
cmp    rdx,rcx
jb     step
```

EGCL checks the input layouts before using doubles. Separate multiply
and add instructions preserve both roundings. The replacement body
grew from 754 to 1,270 bytes because it includes the original loop for
fallback. The loop polls at least once per 256 samples.

## Transition and reproduction

The [parent](https://github.com/atgreen/evergreen/commit/3e091f1d1803f059f22c008eff97dcafd2d468d5)
installed three 754-byte T2 versions. Each exhausted its eight-exit
budget. The parent ended in T1 on both cores, so its 37.66–37.67 ms
results are excluded from the T2 comparison. The candidate took eight
exits, installed one replacement and stayed in T2. Steady diagnostic
requests recorded zero exits. The harness checks the active tier after
the input change because a JIT map also lists retired versions.

[All 135 observations](response.csv) include six counter and nine
unprofiled time measurements per build and launch. The order rotates
between samples. The second launch reverses the starting order.
The host was shared. The times above are medians. The parent and
candidate are plain Linux x86-64 release bundles with automatic T2.

```sh
python3 -B bench/apps/polygon.py "$TMPDIR/response-a" "$parent" "$candidate" --cpu 4 --workload response
python3 -B bench/apps/polygon.py "$TMPDIR/response-b" "$parent" "$candidate" --cpu 5 --workload response --reverse
```

This test exercises changing numeric types. The warmed CL-JSON and
Babel runs recorded no deoptimizations, so these results do not
explain the gap in those programs.
