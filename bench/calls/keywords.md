# Calls with no keyword arguments

A caller can omit every keyword even if the callee accepts many.
For example, CL-JSON can pass just the input string to READ-FROM-STRING.
The old entry code still saved an empty argument packet, asked for
its last value and released it. Skipping that work should help the
default case. Supplied keys still need the full scan.

On x86-64 Linux, run each release executable with
`< bench/calls/keywords.lisp`, then repeat with EGCL_AUTO_T2=0.
Use SBCL with --noinform --no-sysinit --no-userinit --disable-debugger.
Each cell shows milliseconds per million calls, the median of the
last five of six iterations per process. Two EGCL processes per
build ran on CPUs 6 and 7 in baseline, candidate, candidate, baseline
order. Automatic promotion permits both tiers. The timing loop does
not identify the tier of each call.

| Build | Promotion | Default | One pair | Optional and default |
| --- | --- | ---: | ---: | ---: |
| 33180ea8 | Auto | 31.38 / 31.22 | 46.34 / 45.28 | 32.18 / 31.78 |
| Empty packet skipped | Auto | 12.20 / 12.84 | 48.20 / 46.62 | 12.26 / 12.18 |
| 33180ea8 | T1 only | 34.02 / 30.96 | 45.25 / 45.12 | 32.54 / 31.04 |
| Empty packet skipped | T1 only | 12.45 / 11.49 | 46.20 / 45.99 | 12.14 / 12.14 |
| SBCL | Native | 13 | 15 | 11 |

Disassembly of the optional callee shows T1 branching past the
scan before the loop header. T2 follows the allocated edges with
an empty result and skips the release. Supplied calls slowed in
both modes. Moving the T1 test outside the loop still leaves an
extra branch at entry.

## Applications

Four fresh processes per build on the same shared host alternated
the column order each round. CL-JSON used CPUs 0 and 1, YASON
used 2 and 3. Times are elapsed seconds with default promotion.
Gap closed divides the median saving by the initial gap to SBCL.


| Workload | Pair | 33180ea8 | Candidate | SBCL |
| --- | ---: | ---: | ---: | ---: |
| CL-JSON | 1 | 13.4270 | 12.8476 | 1.7189 |
| CL-JSON | 2 | 12.8923 | 12.7969 | 1.6959 |
| CL-JSON | 3 | 13.1042 | 12.8409 | 1.6710 |
| CL-JSON | 4 | 12.9962 | 12.7641 | 1.7006 |
| YASON integers | 1 | 2.4948 | 2.3155 | 0.0450 |
| YASON integers | 2 | 2.4274 | 2.4328 | 0.0440 |
| YASON integers | 3 | 2.3884 | 2.4671 | 0.0440 |
| YASON integers | 4 | 2.3775 | 2.4038 | 0.0450 |
| YASON decimals | 1 | 1.0144 | 1.0050 | 0.0490 |
| YASON decimals | 2 | 1.0158 | 1.0167 | 0.0530 |
| YASON decimals | 3 | 1.0360 | 1.0384 | 0.0500 |
| YASON decimals | 4 | 1.0178 | 1.0322 | 0.0520 |

| Workload | Faster pairs | Before | After | SBCL | After / SBCL | Gap closed |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| CL-JSON | 4/4 | 13.0502 | 12.8189 | 1.6983 | 7.55× | +2.04% |
| YASON integers | 1/4 | 2.4079 | 2.4183 | 0.0445 | 54.34× | -0.44% |
| YASON decimals | 1/4 | 1.0168 | 1.0245 | 0.0510 | 20.09× | -0.79% |

CL-JSON improved in every pair, saving 0.23 seconds at the median.
Both YASON elapsed medians regressed slightly. Median process CPU
time decreased from 2.468 to 2.429 seconds for integers and 1.057
to 1.049 seconds for decimals. These runs establish no independent
application win for this change.
