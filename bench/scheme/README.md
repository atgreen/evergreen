# Scheme benchmark protocol v1

Run in a clean Linux checkout with Python 3, Git, GNU time, the native
build prerequisites and the reference implementations on PATH. Run
`make test-lisps` first to build the pinned Chibi. The first benchmark
run fetches [r7rs-benchmarks](https://github.com/ecraven/r7rs-benchmarks/tree/85f6acdc4cc4e2b857f307ba56bd0ba931dcccd1)
under build/. Keep the checkout clean.

```sh
make egscm
python3 bench/scheme/run.py --samples 1 --out survey.jsonl
python3 bench/scheme/run.py --engines t1 t2 auto --cases sum sumfp --out focus.jsonl
python3 bench/scheme/run.py --out session.jsonl
python3 bench/scheme/report.py session.jsonl
target/release/egscm bench/scheme/tier.scm
```

The default executables are target/release/egscm, chezscheme, guile,
racket and build/chibi-scheme/chibi-scheme. Override with EGSCM, CHEZ,
GUILE, RACKET or CHIBI_SCHEME (the last is a directory). Run from the
repository root. A failed case is recorded and the driver exits nonzero
after trying every combination. Use a fresh output name for each run.

## What is measured

[v1.json](v1.json) fixes the 20 programs, source revision and input
sizes. A string replaces the complete input. An integer replaces just
the upstream repetition count, retaining the upstream data and answer.
`--scale 2` doubles the repetition count. All engines use the same input
and work per batch. Preserve the upstream algorithm, hide procedure and
correctness predicate. Replace its driver with [measure.scm](measure.scm).
Chez uses its native Scheme environment. Racket CS uses its R5RS language
for mutable pairs, plus timing and compatibility bindings. Guile runs in
R7RS mode. Optimizer settings are the defaults. Record these dialects
when interpreting results.

Each trial shuffles engine/program pairs using the seed, then launches
a new process per pair. Double the calibration batch until it takes at
least 50 ms. Validate each calibration and the measured batch using the
upstream predicate on the final result. The reported time divides one
further timed run by its batch size. This includes GC during execution.
`process_ms` includes startup, compilation, calibration and validation,
so it cannot be compared as fixed-work startup latency. GNU time records
peak RSS in KiB. See the separate deployment checks for startup.

The report shows medians and median absolute deviations. Its intervals
resample processes independently within each case and engine, keeping
the case list fixed. It refuses an aggregate for incomplete cases or
fewer than ten samples. Values above one favor Evergreen automatic mode.
Repeat in a second session on a different day. Run on an otherwise idle
machine with fixed power settings for claims. Keep diagnostics separate.

## Baseline before tuning

[Raw survey](baseline.jsonl) and [focused samples](baseline-sum.jsonl)
used revision 7a43d96a8, Linux x86-64 on an Intel Core Ultra 7 255H
with the powersave governor, 16 logical CPUs available, no affinity or
extra memory cap. Other builds were running. The survey has one sample
per combination and is exploratory. Reference versions were Chez 10.0.0,
Guile 3.0.9, Racket CS 9.2 and Chibi 0.12.0 at 56295fae015e25f790f6a71b8ae64643ec663df0.

* The four references passed 20/20. Evergreen passed 17/20 in each
  mode. The ctak, parsing and scheme scripts refer to later definitions.
  Keep these failures in the baseline.
* The ten-process integer sum medians were 63.533 ms in T1, 62.758 ms
  in forced T2 and 63.115 ms in auto. Doubling work gave 127.454 ms in
  auto (median of three). The floating-point medians were 66.927,
  66.788 and 67.498 ms respectively. These are five sums to 10,000.
* The separate [tier probe](tier.scm) printed 1, 500000500000 and 2.
  This proves promotion for that procedure. The anonymous loops in
  other programs need their own evidence. Run
  `perf record -e cycles:u -- target/release/egscm bench/scheme/tier.scm`
  then `perf report --stdio`. Samples included packet assembly, capture
  and extension. Inspect `application`, `save-next` and `dispatch` in
  languages/scheme/compiler.lisp. Even a nested binary operation can
  allocate a callback and return through the dispatch loop.
* A clean build ran examples/scheme/escape.scm through the native REPL,
  as a script, twice as a saved application, and under Node 26.15.
  Chrome 159 and Firefox 162 also evaluated its forms at the browser
  prompt. Each returned (42 100). See the [build instructions](../../docs/user/scheme.md).

## Immutable arithmetic bindings

[Ten fresh processes per combination](direct.jsonl) at ca5c27eea
on the same machine gave these median times for five sums to 10,000.
Reproduce with the focused command above. Automatic mode ran 2.44
times as fast for integers and 2.29 times as fast for floating point.

| Program | T1 ms | Forced T2 ms | Automatic ms |
| --- | ---: | ---: | ---: |
| sum | 25.876 | 25.769 | 25.873 |
| sumfp | 29.730 | 29.535 | 29.511 |

The compiler recognizes the specific immutable numeric procedure
imported from (scheme base). Its arguments can still save a continuation.
The primitive itself cannot, so the caller uses its answer directly.
All modes benefit. These exploratory results do not establish a T2 win.
