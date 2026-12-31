# Racket goal measurements

Results for [RACKETGOAL.md](../../../RACKETGOAL.md), tracked under
epic eg2-qt2r. Each file pair is the raw samples and the report made
from them with `python3 -B bench/scheme/report.py --by-case FILE`.

| File | Commit | What it shows |
| --- | --- | --- |
| [baseline](baseline.md) | 426fc170c | The starting point: all 20 programs, automatic mode, forced T2 and Racket CS 9.2 |

Racket was 17.4 times faster than automatic mode and 14.3 times faster
than forced T2, as geometric means of the 20 median ratios. Evergreen
won the floating-point sum and lost the other 19. All 600 processes
verified their answers.

These are working measurements from a shared Fedora 44 laptop (Intel
Core Ultra 7 255H, 16 logical CPUs, powersave governor, no affinity).
A compiler build ran for about a minute during the baseline. They
guide the work. They do not support a victory claim.

```sh
make egscm
RACKET=/path/to/racket python3 -B bench/scheme/run.py --engines auto t2 racket --samples 10 --seed 1001 --out baseline.jsonl
```
