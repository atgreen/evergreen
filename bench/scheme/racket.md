# Where Racket CS gets ahead

## Latest warmed results at 602bc27e8

All 600 processes in the [rerun](racket20.jsonl) verified their answers.
Racket CS 9.2 was faster on 19 of 20. Evergreen's time divided by
Racket's was **17.97** in automatic mode and **14.78** in forced T2,
using geometric means of the 20 median ratios. The [full results](racket20.md)
give every median, spread, inverse ratio and 95% bootstrap interval.
The two compiler improvements below help, especially on queens and
primes. This run used precompiled Racket dependencies throughout.
Session conditions also changed, so use the focused experiments to
evaluate individual changes.

| Median ms per v1 input | Evergreen auto | Forced T2 | Racket CS |
| --- | ---: | ---: | ---: |
| Floating-point sum | 0.0796 | 0.0783 | 0.3185 |
| Integer sum | 0.4614 | 0.1208 | 0.0620 |
| Seven queens | 1.698 | 1.606 | 0.0232 |
| Prime sieve | 34.773 | 34.461 | 0.2564 |
| Parsing | 247.96 | 151.18 | 2.605 |
| Continuation-passing Takeuchi | 20.308 | 19.952 | 0.1141 |

The biggest remaining ratio is cpstak. It passes the next step as a
procedure. This costs 47,646 transfers and 17,350 resumes per input in
both the original and revised diagnostic builds. Speeding up just the
arithmetic or promoting these same operations earlier leaves most of
the work in place.

```sh
python3 -B bench/scheme/run.py --engines auto t2 racket --samples 10 --seed 823 --out warm.jsonl
python3 -B bench/scheme/report.py --by-case warm.jsonl
```

## Earlier baseline

The [full seven-engine comparison](vectors-full.md) at f8d13022b put
Racket CS 9.2 ahead on 19 of 20 warmed programs. The geometric mean of
the egscm auto/Racket time ratios was 22.77. Even with T2 forced, it
was 18.40. On sumfp Evergreen was 3.90 times faster. These different
outcomes need different explanations.

Racket CS uses Chez Scheme's compiler. Racket's [performance guide](https://docs.racket-lang.org/guide/performance.html)
explains the advantages of direct calls within modules, inlining and
checked machine arithmetic. We ran the same pinned Scheme algorithms
with the [v1 adapters](run.py). Both implementations received source.
The timer starts inside the process after calibration. Compilation
or collection that runs during the timed batch still counts. The
[launch protocol](README.md#source-files-and-first-versus-repeat-launch)
measures a separate question.

## Seven queens

The largest time ratio in the first comparison was nqueens. The input
is 7, regardless of the upstream file's comment about eight queens.
Every run checks the returned **count** against 40. The algorithm tries
placing a queen and checks earlier rows for diagonal conflicts.

* In Racket's compiled version of the [pinned program](https://github.com/ecraven/r7rs-benchmarks/blob/85f6acdc4cc4e2b857f307ba56bd0ba931dcccd1/src/nqueens.scm), the local procedure `ok?` has a fast path from
  offset 0 to 0xc0. It checks for the empty list, checks the pair and
  integer tags, reads the row and compares it with the sum and difference.
  The add at 0x57 and subtract at 0x90 both branch on overflow. The
  jump at 0xc0 goes straight back to 0 with updated registers. No
  procedure dispatch or heap allocation appears on that path.
* Evergreen compiles Scheme to native procedures. When it cannot prove
  a local loop safe, the [compiler](../../languages/scheme/compiler.lisp)
  can emit a native closure for the remaining work and a transfer
  containing a procedure and its argument list. The dispatch loop
  applies the procedure and resumes saved work. This supports proper
  tail calls and reusable continuations. It is expensive when repeated
  for an operation as simple as reading a list element.
* At 7f00c82ed our [loop recognizer](../../languages/scheme/loops.lisp)
  rejected `ok?` because its empty-list case returned a literal `#t`.
  At f56db97e8 it accepts both boolean literals. The loop trace now
  contains the predicate as well as the list initializer. At 602bc27e8
  ordinary pair access outside recognized loops also uses checked
  instructions. A shadowed binding still follows the general path.

| Build | Transfers | Resumes | Auto bytes per solve | Auto median ms | Racket median ms |
| --- | ---: | ---: | ---: | ---: | ---: |
| [7f00c82ed](boolean-before.jsonl) | 36,856 | 34,848 | 7,617,252 | 15.202 | 0.02324 |
| [f56db97e8](boolean-after.jsonl) | 13,291 | 14,117 | 2,766,033 | 4.952 | 0.02356 |
| [602bc27e8](direct-pairs-after.jsonl) | 3,809 | 4,635 | 968,008 | 1.732 | 0.02329 |

The [counter build](dispatch.py) uses separate untimed T1 processes.
It counts visits to the transfer and continuation arms of dispatch
during one v1 input, including driver and counter calls. The counters
are absent from timing builds. [All counts](racket-dispatch.jsonl)
repeated exactly in a second run. Allocation figures are the median
of bytes per unit in four calibrated batches, separate from the
ten-process timing medians. See [before](racket-evergreen.jsonl),
[booleans](boolean-trace.jsonl) and [direct pairs](direct-pairs-trace.jsonl).

### Inspecting the code

On Fedora 44 x86-64, `python3 -B bench/scheme/inspect-queens.py --out asm`
at the tested compiler revision produces two objdump listings. Use a new
destination name. It builds a temporary compiler that prints the
emitted object before linking and uses a separate Racket inspection
copy compiled with `raco make`. Neither instrumented copy supplies a
benchmark time. External branches in the Evergreen dump still have
placeholder displacements.

At 602bc27e8 Evergreen T2 emits 5,113 bytes of text for the safety
predicate. Its frame reserves 1,040 bytes for 130 tagged slots. The
prologue initializes 126 slots with 63 vector stores and clears another
slot with one scalar store. Racket's decompiler returns a 778-byte
machine-code block for the predicate. Both include slow paths. The
code sizes alone cannot tell us how many instructions actually execute.
The initial stores matter on entry, not once per loop iteration.

## What promotion changes

At 7f00c82ed a separate four-pass trace of the same integer sum saw
auto start in T1 at 0.456 ms per input and finish in T2 at 0.121 ms.
The optimizer's restore took 284 ms. Forced T2 took 0.120 ms on the
first pass. Racket measured 0.062 ms. Earlier promotion helps here,
but leaves a difference even after promotion. In contrast, the first
prime sieve pass took 78.46 ms in auto and 76.26 ms in T2, allocating
38.54 MB either way. That calls for a change to the generated program.

| One v1 input at 7f00c82ed | Auto allocated bytes | Racket allocated bytes |
| --- | ---: | ---: |
| sumfp | 15,044 | 1,601,337 |
| array1 | 411,994 | 400,769 |
| nqueens | 7,617,252 | 79,176 |
| primes | 38,543,008 | 1,024,038 |
| parsing | 106,035,472 | 2,983,584 |
| cpstak | 10,181,504 | 553,661 |

[Evergreen counters](racket-evergreen.jsonl) and [Racket counters](racket-allocation.jsonl)
use different allocators. Racket reports [cumulative allocation](https://docs.racket-lang.org/reference/garbagecollection.html)
and GC milliseconds. Evergreen records allocated bytes, GC count and
pause microseconds. The windows include the result check. These are
diagnostics, not interchangeable measures of retained heap or RSS.
Most of the gap cannot be explained by pauses. For example, the
first 61.9 ms automatic queens batch reported no collection at all.
The sumfp result points in the opposite direction. Its specialized
Evergreen loop keeps doubles in registers.

## Effects outside the queens program

[Before](direct-pairs-before.jsonl) and [after](direct-pairs-after.jsonl)
the direct list operations, in milliseconds per input. The Scheme
benchmark itself implements a Scheme evaluator. Evergreen compiles that
program just like the others.

| Case | Auto before | Auto after | T2 before | T2 after | Racket after |
| --- | ---: | ---: | ---: | ---: | ---: |
| deriv | 17.998 | 13.069 | 18.440 | 13.055 | 0.079 |
| primes | 78.735 | 34.761 | 78.260 | 34.378 | 0.262 |
| parsing | 254.319 | 244.874 | 159.827 | 151.682 | 2.630 |
| scheme | 11.681 | 9.099 | 6.900 | 7.256 | 0.070 |

In the sieve, transfers fell from 218,414 to 63,520. The parser still
uses 515,340, down from 546,767. The compiler needs to recognize more
known, safe calls, while retaining full continuations wherever user
code can capture them. Large stack frames and register spills also
warrant investigation. Both improvements need separate measurements.

### A confirmed first-batch regression in forced T2

[Twenty interleaved processes per build](direct-pairs-recheck.jsonl)
confirmed the slower forced-T2 `scheme` case. The median rose from
6.891 to 7.135 ms, a 3.5% increase. The before/after ratio was 0.966
with a 95% bootstrap interval of 0.960–0.976. Auto improved in the
focused run above. Keep the regression in the published score.

A [second diagnostic](direct-pairs-passes.jsonl) with ten processes per
build repeated calibration and measurement four times inside each
process. The old medians were 6.874, 6.857, 6.866 and 6.879 ms. The new
medians were 7.152, 5.234, 5.219 and 5.381 ms. Thus the slowdown did
not persist. Neither build recorded a collection pause in the first
timed batch. The trace alone does not identify the cause of the initial
regression. See eg2-fcm8.

Save the executables built at f56db97e8 and 602bc27e8 under the names
below, then run from the repository root.

```sh
python3 -B bench/scheme/interleave.py /tmp/eg-f56db97e8 /tmp/eg-602bc27e8 --case scheme --tier t2 --out recheck.jsonl
python3 -B bench/scheme/interleave.py /tmp/eg-f56db97e8 /tmp/eg-602bc27e8 --case scheme --tier t2 --samples 10 --passes 4 --out passes.jsonl
```

## Reproduce

Use the [baseline toolchains](README.md#baseline-before-tuning) on
Linux x86-64. These exploratory sessions used Fedora 44, an Intel Core
Ultra 7 255H, 16 logical CPUs, powersave, no affinity or extra memory
limit. Other builds, checks and benchmarks were running. No two-day
victory claim follows from these measurements.

Use these diagnostic scripts from the current checkout. Build the
specified revisions separately with `make egscm`, then point EGSCM
to the appropriate binary. The original traces were taken with HEAD
at the indicated revision. The header records the checkout revision,
so record any executable override separately. Keep the same compiler
and runtime when comparing the three nearby frontends. The dispatch
probe builds temporary images from the named Git revisions for the
changed files and uses the current host and remaining libraries.
Use a checkout containing all three commits.

```sh
# Original 7f00c82ed compiler
python3 -B bench/scheme/run.py --cases nqueens --samples 10 --out boolean-before.jsonl
python3 -B bench/scheme/trace.py --cases nqueens primes sumfp sum fib cpstak deriv diviter array1 fft parsing scheme --tiers auto t1 t2 --out evergreen.jsonl
python3 -B bench/scheme/racket-trace.py --cases sum fib cpstak deriv diviter array1 fft parsing scheme nqueens primes sumfp --out racket.jsonl

# f56db97e8
python3 -B bench/scheme/run.py --cases nqueens --samples 10 --out boolean-after.jsonl
python3 -B bench/scheme/trace.py --cases nqueens --tiers auto t1 t2 --out boolean-trace.jsonl
python3 -B bench/scheme/run.py --cases deriv primes parsing scheme --samples 10 --seed 821 --out pairs-before.jsonl

# 602bc27e8
python3 -B bench/scheme/run.py --cases deriv primes parsing scheme nqueens --samples 10 --seed 822 --out pairs-after.jsonl
python3 -B bench/scheme/trace.py --cases nqueens deriv primes parsing scheme --tiers auto t1 t2 --out pairs-trace.jsonl
python3 -B bench/scheme/dispatch.py --cases nqueens sum sumfp fib deriv primes cpstak scheme parsing --revisions 7f00c82ed f56db97e8 602bc27e8 --out counts.jsonl
```

## Script launches

The [first experiment](README.md#first-and-repeat-measurements) mixed two
states of the shared Racket installation. We retained those samples and
excluded that engine from its summary. For the [replacement](racket-launches.jsonl)
at 9dbec530d, all R5RS and mutable-pair compatibility libraries were
already built. We checked the library timestamps after the run. The
application input was a fresh source file on every trial. No program
was precompiled. Each trial started two independent processes in order,
running one checked v1 input each. The [timing report](racket-launches.md)
covers ten trials per program in both engines.

To prepare the same dependencies, compile a separate minimal module in
a writable Racket installation before benchmarking. Use Racket CS 9.2
and keep the installation unchanged until the last sample.

```sh
work=$(mktemp -d)
printf '#lang r5rs\n(#%%require (only racket/base when unless error current-inexact-monotonic-milliseconds))\n' > "$work/imports.rkt"
racket -l raco -- make "$work/imports.rkt"
python3 -B bench/scheme/scripts.py --engines auto racket --samples 10 --seed 825 --out launches.jsonl
python3 -B bench/scheme/report.py --launch first --by-case launches.jsonl
python3 -B bench/scheme/report.py --launch repeat --by-case launches.jsonl
```

All 800 processes verified their outputs. No .zo timestamp in the
reference installation changed. Racket had lower median latency on
20 of 20 programs in each phase. Evergreen's geometric mean time ratio
was 1.223 on first launch and 1.225 on repeat.

| First launch | Evergreen ms | Racket ms | Evergreen peak KiB | Racket peak KiB |
| --- | ---: | ---: | ---: | ---: |
| sum | 350.30 | 300.43 | 157,032 | 85,432 |
| array1 | 354.09 | 299.61 | 157,830 | 85,422 |
| nqueens | 354.42 | 300.44 | 158,410 | 85,262 |
| parsing | 846.95 | 428.09 | 287,196 | 97,298 |

Startup dominates short scripts. The separate warmed measurements
expose a much larger gap when a program performs the same work repeatedly.

## Negation inside a comparison

In cpstak, each recursive call asks whether `(not (< y x))` is true.
At ac9f95a96, even a built-in `not` could make the compiler save the
rest of the calculation, hand off to a procedure and come back.
At cd4035b22 the compiler compares the operand with Scheme `#f`
directly. The operand can still capture and resume a continuation.
Rebinding `not` retains the procedure call.

The [separate T1 counter run](negation/dispatch.jsonl) recorded
47,646 transfers and 17,350 resumes before, then 30,362 and 66.
That removes 17,284 of each per input. Parsing saved 4,039 transfers
and no resumes. Queens and primes had unchanged counts.

| cpstak | Before ms | After ms | Before / after | 95% bootstrap interval |
| --- | ---: | ---: | ---: | ---: |
| [Auto](negation/auto.jsonl) | 20.170 | 13.811 | 1.460 | 1.417–1.487 |
| [T2](negation/t2.jsonl) | 19.666 | 13.803 | 1.425 | 1.276–1.461 |
| [T1](negation/t1.jsonl) | 19.896 | 13.870 | 1.434 | 1.407–1.474 |

In a [separate warmed comparison](negation/focus.jsonl), Racket CS
still won all four programs. These medians in milliseconds include
the median absolute deviation in parentheses. They cover execution
after warmup, excluding script launch and source compilation.

| Program | Auto | T2 | Racket |
| --- | ---: | ---: | ---: |
| cpstak | 13.725 (0.17) | 13.968 (0.066) | 0.11334 (0.00089) |
| nqueens | 1.2064 (0.0083) | 1.109 (0.018) | 0.022426 (0.00031) |
| primes | 34.52 (0.41) | 34.503 (0.61) | 0.25304 (0.0032) |
| parsing | 238.38 (1.1) | 147.38 (0.23) | 2.5398 (0.04) |

Ten randomized samples per cell on the shared Fedora 44 x86-64
laptop (Core Ultra 7 255H, powersave, concurrent tests and builds).
Build and save egscm at ac9f95a96 as eg-before-not and at cd4035b22
as eg-after-not. Run with the latter revision checked out.

```sh
for tier in auto t2 t1; do
  python3 -B bench/scheme/interleave.py /tmp/eg-before-not /tmp/eg-after-not --case cpstak --tier "$tier" --samples 10 --seed 951 --out "$tier.jsonl"
done
python3 -B bench/scheme/dispatch.py --cases cpstak nqueens primes parsing --revisions ac9f95a96 cd4035b22 --out dispatch.jsonl
python3 -B bench/scheme/run.py --cases cpstak nqueens primes parsing --engines auto t2 racket --samples 10 --seed 952 --out focus.jsonl
```
