# List predicates and temporary slots

## Experiments

Compare e88a7d87e (/tmp/eg-clear) with a prototype that packed every
body above 16 slots (/tmp/eg-frame-final). The narrower /tmp/eg-branch experiment used
the Scheme conditional change alone. The earlier /tmp/eg-frame-pack
and /tmp/eg-frame-live experiments packed every generated body with
local and global liveness respectively, without the conditional change.
Their baseline named egscm is the same as eg-clear.

The seven queens safety check went from 130 to 37 slots and 1,040 to
304 frame bytes. Disassembly showed 63 vector stores clearing the frame
before and zero afterward. T2 code size fell from 5,113 to 4,619 bytes.
Local packing alone accounted for most of that change (38 slots and
4,657 bytes).

These are median milliseconds, ten processes per cell, interleaved in
random order. The intervals are 95% bootstrap intervals for before
divided by after. Above 1 favors the change. The 100,000-item reversal
checks every element and allocated 1,602,400 bytes in every sample.
Queens uses the standard warmed v1 batches. The shared Fedora 44 laptop
(Core Ultra 7 255H, powersave) ran concurrent tests and builds.

| Case | Mode | Before | After | Ratio interval |
| --- | --- | ---: | ---: | ---: |
| Reversal | T1 | 1.756 | 1.685 | 0.982–1.248 |
| Reversal | T2 | 1.244 | 1.302 | 0.865–1.117 |
| Reversal | Auto | 1.900 | 1.581 | 1.081–1.266 |
| Queens | T1 | 1.259 | 1.230 | 1.010–1.032 |
| Queens | T2 | 1.131 | 1.096 | 0.993–1.064 |
| Queens | Auto | 1.235 | 1.240 | 0.978–1.034 |

Forced T2 reversal was slower in the conditional-only trial as well
(1.227 to 1.292 ms, interval 0.918–0.976). Repeating it with 40
processes per build gave 1.284 to 1.296 ms (0.968–1.021). Automatic
queens improved by about 3% in the local packing trial, but the combined
run showed no clear gain there. Repeating the combined prototype in forced T2 with 40 processes
per build confirmed the slowdown (1.239 to 1.299 ms, 0.946–0.974,
seed 941). The name eg-frame-final in those files denotes this
rejected prototype.

The layout experiment interleaved 15 T2 samples per binary with seed
942. Neither changing which arm falls through (jump, 1.321 ms) nor
using a null tag test (tag, 1.329 ms) improved on the 1.241 ms baseline.
Packing alone also took 1.304 ms. The move experiment (seed 943)
then avoided redundant argument copies. Packing above 16 slots took
1.311 ms and packing above 64 took 1.253 ms against 1.256 ms before.
Those exploratory trials motivated a fresh two-build comparison.
All raw trials are included here.

## Selected implementation

The accompanying changes (/tmp/eg-compact) apply EGCL's local packing
pass above 64 slots, the limit of a sparse root mask. Computed
arguments already have private slots. Only forwarded bindings and
nested calls need extra snapshots. Queens now uses 36 slots, a 288-byte
frame and 4,619 bytes of T2 text. Its frame-clearing stores are gone.
The build also includes SRFI 125, unused in either measured workload.

The table shows medians with median absolute deviations in parentheses
and 95% bootstrap intervals for the ratio. Ten processes per build were
used except for the 40-process T2 repeat. The widths probe uses an older
baseline, 16bdbf1e4, to include the local call change. Its results do
not isolate frame packing. Every width total was 5,000,150,000 and
allocation fell from 28,802,784 to 2,480 bytes.

| Case | Mode | Before ms | After ms | Ratio interval |
| --- | --- | ---: | ---: | ---: |
| Reversal | T1 | 1.775 (0.097) | 1.676 (0.123) | 0.977–1.246 |
| Reversal | T2 | 1.236 (0.008) | 1.253 (0.088) | 0.874–1.007 |
| Reversal | Auto | 1.884 (0.118) | 1.770 (0.120) | 0.958–1.191 |
| Reversal repeat | T2 | 1.258 (0.020) | 1.277 (0.028) | 0.971–1.014 |
| Queens | T1 | 1.263 (0.017) | 1.219 (0.016) | 1.005–1.058 |
| Queens | T2 | 1.155 (0.020) | 1.143 (0.024) | 0.966–1.041 |
| Queens | Auto | 1.245 (0.016) | 1.224 (0.012) | 1.003–1.048 |
| Widths | T1 | 49.015 (0.200) | 1.954 (0.018) | 24.029–25.392 |
| Widths | T2 | 47.184 (0.598) | 1.071 (0.008) | 41.906–46.763 |
| Widths | Auto | 50.070 (1.267) | 2.360 (0.050) | 20.368–22.099 |

The 40-process repeat still has a slower T2 reversal median. Its interval
covers both directions. Treat that change as unresolved until a quiet
runner can distinguish it. Automatic queens improved slightly in this
run. The largest reliable difference is in the local call probe.

Run from the repository root with the three builds saved separately.
Use e88a7d87e as /tmp/eg-clear and this version as /tmp/eg-compact.
Use report.interval with seeds 714 for reversal, 945 for widths and
824 for queens.

inspect-queens.py patched the closed-loop compiler and was removed
with it. Check out one of those revisions to run the first command.

```sh
python3 -B bench/scheme/inspect-queens.py --out /tmp/inspect
python3 -B bench/scheme/reverse.py /tmp/eg-clear /tmp/eg-compact --out reverse.jsonl
python3 -B bench/scheme/reverse.py /tmp/eg-clear /tmp/eg-compact --samples 40 --tiers t2 --seed 944 --out repeat.jsonl
python3 -B bench/scheme/reverse.py --probe helpers /tmp/eg-16bdbf1e4 /tmp/eg-compact --seed 945 --out widths.jsonl
for tier in auto t1 t2; do
  python3 -B bench/scheme/interleave.py /tmp/eg-clear /tmp/eg-compact --case nqueens --tier "$tier" --samples 10 --out "queens-$tier.jsonl"
done
```
