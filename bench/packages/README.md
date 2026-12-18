# Package lookup during JSON decoding

Run from the repository root after building each version.

```sh
target/release/egcl <bench/packages/intern.lisp
sbcl --noinform --no-sysinit --no-userinit --script bench/packages/intern.lisp
```

Require INTERN-PASSED. After 40,000 warmup calls each of the three
samples checks 400,000 successful lookups in the keyword package.
This matches the number of object keys in the CL-JSON workload
(5 rounds × 20,000 records × 4 keys). The probe uses existing strings.
The application also parses and converts each key.

## Removing repeated package checks

The reference is 337d1935. The candidate validates the package once
per INTERN hit and uses the compiler world's keyword package identity.
The same lookup still checks which keywords are visible in that world.

On Linux x86-64, four fresh process pairs alternated execution order,
starting with the reference. The probe column reports the third sample
to allow promotion. JSON used the standard five-round workload. The
separate Alexandria workload compiled and loaded the system in a fresh
cache and checked FLATTEN. Both applications used bench/apps/run.py's
sample function, with automatic tiering. All times are seconds.

| Pair | Probe before | Probe after | JSON before | JSON after | Alexandria before | Alexandria after |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 0.4244 | 0.1884 | 14.171 | 12.877 | 1.231 | 1.150 |
| 2 | 0.3520 | 0.1490 | 13.083 | 12.883 | 1.201 | 0.997 |
| 3 | 0.3474 | 0.1437 | 12.957 | 12.607 | 1.001 | 0.912 |
| 4 | 0.3515 | 0.1444 | 13.627 | 12.622 | 0.864 | 1.008 |

The probe and JSON used CPUs 0 and 1 in separate runs. The probe
median fell from 352 to 147 ms and allocation fell from 19,200,000
bytes to zero. SBCL 2.6.10 took 16 ms in one final sample. A noisier
probe run on CPUs 8 and 9 also improved (588 to 264 ms). Alexandria
on CPUs 4 and 5 improved in three pairs but regressed in the fourth.
Its median fell from 1.101 to 1.003 seconds. Shared load limits precision.

Before the change, 241 of 4,349 perf samples included TARGET-INTERN,
all under the decoder's key handler. The estimated saving from removing
redundant package checks was up to 0.49 seconds. Afterward, 112 of
4,138 samples included TARGET-INTERN. Scaling each share by its
corresponding unprofiled median suggests about 0.40 seconds saved.
These are inclusive stacks. Adding hash lookup time again would count
some samples twice. JSON fell from 13.355 to 12.750 seconds (4.5%).
About 0.21 seconds of that difference remains unexplained. The probe,
profile and application measurements are separate estimates.

## Checking temporary bindings

Run `target/release/egcl <bench/packages/progv.lisp` and require
BIND-PASSED. Each sample binds an existing symbol one million times
and checks the sum and the restored value. Until a symbol is imported
into the keyword package, an existing writable cell rules out a keyword.
After an import, validation must check the live package even for symbols
that already had a value before the import.

Here the reference is ae5935ac. Pair order alternated as above. The
probe used CPUs 10 and 11 and the fourth timed sample. Each timed
sample allocated 48 MB with either build. JSON used CPUs 0 and 1.

| Pair | Probe before | Probe after | JSON before | JSON after |
| --- | ---: | ---: | ---: | ---: |
| 1 | 0.3732 | 0.1667 | 12.848 | 13.147 |
| 2 | 0.4340 | 0.1680 | 13.608 | 12.378 |
| 3 | 0.2746 | 0.1701 | 13.479 | 12.536 |
| 4 | 0.2753 | 0.1664 | 12.923 | 12.623 |

The probe median fell from 324 to 167 ms. The JSON median fell from
13.201 to 12.579 seconds, including one slower pair. Only 102 of
4,138 reference samples had %SELF-VALUED-P on the stack, equivalent
to about 0.33 seconds. The measured difference exceeds that estimate.
Shared load and sampling variability limit attribution.
