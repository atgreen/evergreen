# Floating zero powers

Run the checked probe from the repository root.

```sh
target/release/egcl <bench/numbers/zero-power.lisp
sbcl --noinform --no-userinit --no-sysinit --script bench/numbers/zero-power.lisp
```

Require POWERS-PASSED. Each sample checks 100,000 results with EQL,
including the resulting float format. Bases and powers come from
vectors. The probe uses positive bases so the old build can finish.
The differential tests also cover zero and negative bases, for which
the old implementation signalled errors.

CL-JSON's PARSE-NUMBER multiplies a decimal significand by a power
of ten. Without an explicit exponent it supplies floating zero. A
diagnostic encoding of the 20,000 score fields in one round produced
20,000 decimal strings without an exponent. That gives 100,000 such
calls over the five rounds. The probe varies base and precision, so
its cost per call need not equal the decoder's.

On shared Linux x86-64, four pairs of fresh processes alternated
order starting with 1cb5c339. The probe used CPUs 10 and 11 and the
third timed sample. The standard JSON workload used CPUs 0 and 1,
the bench/apps sample function and default tiering. Times are seconds.

| Pair | Probe before | Probe after | JSON before | JSON after |
| --- | ---: | ---: | ---: | ---: |
| 1 | 1.0677 | 0.0274 | 12.379 | 11.411 |
| 2 | 1.1232 | 0.0246 | 13.419 | 12.405 |
| 3 | 0.8379 | 0.0384 | 13.210 | 13.523 |
| 4 | 0.8159 | 0.0243 | 14.312 | 13.966 |

The probe median fell from 953 to 26 ms. Allocation fell from
126.8 MB to 1.2 MB. One SBCL 2.6.10 sample took 3 ms. The JSON
median fell from 13.314 to 12.964 seconds. One pair regressed.

A separate profile at ae5935ac had 195 of 4,138 samples in
%REAL-EXPT, including 104 in %LOG-DOUBLE. That suggested about
0.6 seconds of opportunity. With both the subsequent binding change
and the zero-power fix, 8 of 4,421 resolved stacks contained
%REAL-EXPT and none contained %LOG-DOUBLE. The 0.35-second median
application difference falls about 0.25 seconds short of the profile
estimate. Concurrent load and the different profile revisions limit
precision. The timings alone cannot explain the difference.
