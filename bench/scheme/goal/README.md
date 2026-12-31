# Racket goal measurements

Results for [RACKETGOAL.md](../../../RACKETGOAL.md), tracked under
epic eg2-qt2r. Each file pair is the raw samples and the report made
from them with `python3 -B bench/scheme/report.py --by-case FILE`.

| File | Commit | What it shows |
| --- | --- | --- |
| [baseline](baseline.md) | 426fc170c | The starting point: all 20 programs, automatic mode, forced T2 and Racket CS 9.2 |
| [direct-first](direct-first.md) | 1b08dabdf | sum, fib, sumfp and tak on the first native-call build |
| [native-calls](native-calls.md) | 99d530155 | All 20 programs on the native-call build (`make target/release/egscm-direct`) |
| native-calls-eager.jsonl | 99d530155 | Automatic mode again with `EGCL_WORKER_START=eager` |
| [speculation](speculation.md) | a10a32eb0 | All 20 programs on the release image once bodies start in T1 and reach T2 from their profiles, 3 samples |

Racket was 17.4 times faster than automatic mode and 14.3 times faster
than forced T2, as geometric means of the 20 median ratios. Evergreen
won the floating-point sum and lost the other 19. All 600 processes
verified their answers.

At 99d530155 the native-call build was 3.57 times slower than Racket
in automatic mode and 2.57 times slower in forced T2, again as
geometric means over the 20 programs. With the T2 worker started at
launch, automatic mode was 2.74 times slower. Evergreen won sumfp, by
a factor of five. diviter was level in forced T2 (0.145 ms against
0.142 ms), and fib, divrec, sum and string were within 1.6 times. The
largest gaps were parsing, scheme, read1, deriv and cpstak. That build
cannot re-enter a continuation and is not the shipped egscm.

At a10a32eb0, on the release image with three samples per program, the
native-call build was 1.97 times slower than Racket in automatic mode
and 1.92 times slower in forced T2. Automatic mode no longer compiles
with T2 in advance: every body starts in T1 and is promoted from what
T1 recorded, with the T2 worker started at launch. Evergreen won sumfp
by a factor of five. string, diviter and fib were within 1.1 times, and
fft, sum, fibfp, divrec, mbrot and tak within 1.5 times. ctak was 10
times slower where it had been 30. The largest gaps were parsing,
scheme, read1, cpstak and deriv, between 4 and 6 times. The load
average was about 6 from other work during the run.

These are working measurements from a shared Fedora 44 laptop (Intel
Core Ultra 7 255H, 16 logical CPUs, powersave governor, no affinity).
A compiler build ran for about a minute during the baseline. They
guide the work. They do not support a victory claim.

```sh
make egscm
RACKET=/path/to/racket python3 -B bench/scheme/run.py --engines auto t2 racket --samples 10 --seed 1001 --out baseline.jsonl
```
