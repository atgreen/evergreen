# Row Validation on x86-64

EGCL beat SBCL 2.6.11 in **all eight fresh process pairs** on 22 December
2026. A [scoreboard request](workloads/restarts/run.lisp) took **2.501 ms**
on EGCL and **2.878 ms** on SBCL. The median saving within pairs was
**11.9%** (95% bootstrap interval 10.6% to 15.2%). The largest gain came
from skipping restart setup for fields that pass validation.

![Median request time by process pair and CPU](row-validation.svg)

[Elapsed and CPU times](row-validation-times.csv) · [Separate hardware counters](row-validation-counters.csv) · [Validator source](restart-rows.lisp)

## What happens in one request

The validator checks 11,000 integers. Each cycle contains the integers
−5 through 104. Of the 11,000 fields, 10,000 pass and return unchanged.
The other 1,000 signal `TYPE-ERROR`. A handler invokes `USE-DEFAULT` for
500 negative fields and `SUBSTITUTE-FIELD` for 500 fields above 99.
The replacements are 0 and 99 respectively. The request checks that the
sum is **544,500**.

## How much each change saved

A separate experiment rotated five implementations on the same CPU.
Each column gives milliseconds **per validation of 11,000 fields**.
The longer batches spread the cost of submitting and compiling a REPL
form over more calls. Compare rows within a column. The different
request order and warmup make absolute times across experiments less useful.

| Cumulative build | 1 run | 10 runs | 100 runs | Bytes allocated per run |
|---|---:|---:|---:|---:|
| [Main at 74b6539b](https://github.com/atgreen/evergreen/commit/74b6539ba051b18a5b2c8c443828708cf783b583) | 1.997 | 1.101 | 0.953 | 2,392,048 |
| Skip unobservable restart setup | 1.414 | 0.555 | 0.413 | 472,048 |
| Construct type errors and bind one restart argument directly | 1.210 | 0.384 | 0.251 | 280,048 |
| Compile constant-divisor MOD | **1.154** | **0.267** | **0.175** | **280,048** |
| SBCL | 1.494 | 0.422 | 0.237 | ~114,000 |

1. **Restart setup.** For a direct lexical return the compiler can sometimes
   prove the branch using a fixnum interval. In `BOUNDED-FIELD`, T2 tests
   the tag and compares the tagged value with 198 using an unsigned branch.
   Every miss runs the original expression with the restarts installed.
   Avoiding 192 bytes on each of 10,000 successes saved 1,920,000 bytes.
2. **Recovery.** The usual `TYPE-ERROR` call with `:datum` followed by
   `:expected-type` can use the same entry as failed declarations. This
   avoids building and parsing an initarg list. A restart clause with one
   required argument can bind it directly after unwind. Each invalid
   field saved another 192 bytes.
3. **Remainder.** T2 emits `cqo` and `idiv` on tagged fixnums for
   `(mod i 110)`. Conditional moves correct the sign for floor division.
   Non-fixnum inputs still reach generic arithmetic. Positive powers
   of two retain the mask optimization.

In the 100-run batches, the changes saved 82% of EGCL's original time,
closing 109% of the initial gap to SBCL. The median paired saving over
SBCL was 26.4% (95% interval 26.0% to 26.8%). EGCL still allocates more.
In the two-engine scoreboard it retired 10.09 million instructions per
request against SBCL's 9.08 million, but made fewer calls (129,000 versus
164,000). A separate full scoreboard pass recorded no deoptimizations.

## Other inputs

- [Parsing quantities](parse-quantities.lisp) uses `(mod i 10)` to index
  strings and handles a parse error every tenth input. With 100,000
  inputs, EGCL went from 8.187 to 7.543 ms across six fresh pairs.
  The median paired saving was 8.0% (95% interval 6.8% to 9.2%).
- [CL-JSON](workloads/json/run.lisp) took 1.238 and 1.469 seconds on
  main versus 1.163 and 1.422 seconds on the candidate. These two
  pairs ran alongside regression tests. They provide a regression
  check and too little evidence to claim a speedup.

## Measurement details

The machine was a shared Intel Core Ultra 7 255H running x86-64 Linux.
The EGCL builds used the default bundle. Each group alternated between
CPU 2 and CPU 3 with every participant in a group pinned to the same
core. The workload, input, validation and timed request were unchanged.
Medians summarize group medians. Paired percentages use the median of
the within-group ratios. Percentile intervals resample whole pairs 10,000
times with seed 42. They describe this host and session.

- **Scoreboard.** Eight EGCL/SBCL pairs, alternating engine order, 12
  timed requests and 12 separate counter requests per engine per pair.
  Both engines received 256 warmups. At 12 and 64 warmups the runner
  observed `VALIDATE-ROWS` still in T1. All eight pairs passed the T2
  checks for both functions with a stable code map.
- **Stages.** Ten groups with rotating and reversed order. After 72
  initial warmups, a changed T2 map caused the entire pass to be
  discarded and nine further warmups to be run. All groups stabilized
  on the third pass. Each accepted pass used 30 single requests, ten
  batches of 10, five batches of 100 and five separate counter requests.
  Four additional calls measured allocation inside the REPL. SBCL's
  byte counts vary with allocation region boundaries.
- **Other inputs.** Both EGCL builds received 24 warmups followed by
  six timed calls and two counter calls per group. Code maps stayed
  stable. CL-JSON used the [pinned dependencies](ocicl.csv).

To reproduce a single scoreboard pair after building with `make` and
[installing the dependencies](scoreboard.md), use a fresh output directory.

```sh
python3 bench/apps/scoreboard.py build/row-check restarts --cpu 2 --runs 12
```
