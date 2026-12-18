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

## Shortest decimals and plain fixed-point output

Run from the repository root with a freshly built bundle.

```sh
python3 tests/asdf/decimal-output.py
EGCL_AUTO_T2=0 python3 tests/asdf/decimal-output.py
target/release/egcl <bench/numbers/fixed.lisp
sbcl --noinform --no-userinit --no-sysinit --eval '(declaim (optimize (speed 3) (safety 1)))' --script bench/numbers/fixed.lisp
```

The interval check constructs floats from bits. It tests 2,828 singles
and 8,291 doubles including every binary exponent, nearby values, the
subnormal transition and randomly selected significands. It checks the
decimal against exact rational midpoints, tests neighbours for shorter
or nearer alternatives and verifies the placement of the point in
plain ~F. It does not depend on EGCL reading its own output.

The [score probe](fixed.lisp) checks 100,000 conversions, the same
number and distribution as the standard five CL-JSON rounds. It uses
integer arithmetic to generate reference strings. It includes FORMAT,
draining the stream and checking each string. The application drains
a larger stream, so use the difference as a prediction, not a direct
measurement of time in the printer.

The [YASON decimal workload](yason-decimals.lisp) uses the same ASDF
setup as the [integer and string workload](../dispatch/README.md).
It encodes 20,000 signed monetary amounts three times and validates
the whole result each time against text generated from integer cents.
Both CL-JSON and YASON call FORMAT with ~F for these numbers.

### Measuring each change

At e6087896 the printer uses exact integer distances to the two
rounding boundaries. It no longer builds three decimal strings and
repeatedly parses their prefixes. At 0c367678 plain ~F places the
resulting digits directly into one zero-filled string. Explicit
width and precision retain the general rounding and padding code.

Four runs per build used fresh processes in alternating order on a
shared Linux x86-64 Intel Core Ultra 7 255H. Times below are seconds.
The score probe ran on CPUs 6 and 7. Automatic tiering was enabled.

| Run | 0d57b43b | e6087896 | 0c367678 | SBCL 2.6.10 |
| --- | ---: | ---: | ---: | ---: |
| 1 | 3.2120 | 2.2129 | 1.8519 | 0.086 |
| 2 | 3.4064 | 2.2360 | 1.8873 | 0.082 |
| 3 | 3.8952 | 2.3235 | 1.9269 | 0.084 |
| 4 | 3.1604 | 2.1649 | 1.9463 | 0.084 |
| Median | 3.3092 | 2.2245 | 1.9071 | 0.084 |

The score probe allocated 312,238,448, 218,872,048 and 203,220,848
bytes respectively in the three EGCL builds. The two steps predict
savings of 1.085 and 0.317 seconds. To check those estimates, the
standard CL-JSON comparison used CPUs 0 and 1 and YASON decimals
used CPUs 2 and 3. Each step reran its own baseline.

| Change | Run | JSON before | JSON after | JSON SBCL | YASON before | YASON after | YASON SBCL |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Digits | 1 | 15.3871 | 13.9699 | 1.7050 | 1.7047 | 1.1623 | 0.0540 |
| Digits | 2 | 14.8050 | 14.1816 | 1.7152 | 1.6833 | 1.1505 | 0.0520 |
| Digits | 3 | 14.7461 | 13.8935 | 1.6885 | 1.7109 | 1.1773 | 0.0520 |
| Digits | 4 | 14.9417 | 13.9437 | 1.7068 | 1.6559 | 1.1305 | 0.0520 |
| Placement | 1 | 14.3418 | 17.0407 | 1.7721 | 1.1692 | 1.0580 | 0.0540 |
| Placement | 2 | 14.1334 | 14.3573 | 1.7622 | 1.1336 | 1.0259 | 0.0510 |
| Placement | 3 | 14.1363 | 13.6912 | 1.7181 | 1.1618 | 1.0968 | 0.0530 |
| Placement | 4 | 13.8286 | 13.6406 | 1.6940 | 1.3195 | 1.0269 | 0.0530 |

The digit change won all four pairs in each application. CL-JSON
fell from 14.873 to 13.957 seconds (6.2%), saving 0.917 seconds.
YASON fell from 1.694 to 1.156 seconds (31.7%). Placement also won
all four YASON pairs, cutting the median from 1.165 to 1.042 seconds
(10.6%). Its CL-JSON result was mixed, with two wins and a slow
first run. The median fell from 14.135 to 14.024 seconds (0.8%).
These smaller effects are difficult to isolate on a shared machine.
YASON allocated 220,571,968, 164,809,264 and 154,541,728 bytes
respectively across the three builds.

### All changes since eeef5066

The following separate comparison used CPUs 4 and 5 for CL-JSON,
8 and 9 for YASON integers and strings, and 10 and 11 for YASON
decimals. Concurrent validation also used some of these CPUs.
Compare within each workload and experiment. Scheduling variation
is especially visible in the decimal runs.

| Workload | Run | eeef5066 | 0c367678 | SBCL |
| --- | ---: | ---: | ---: | ---: |
| CL-JSON round trip | 1 | 22.4225 | 14.4403 | 1.6771 |
| CL-JSON round trip | 2 | 20.8854 | 14.0139 | 1.7387 |
| CL-JSON round trip | 3 | 20.9001 | 13.8209 | 1.7002 |
| CL-JSON round trip | 4 | 20.5072 | 13.9004 | 1.6910 |
| YASON integers and strings | 1 | 5.2560 | 4.1950 | 0.0720 |
| YASON integers and strings | 2 | 5.1521 | 4.1475 | 0.0700 |
| YASON integers and strings | 3 | 5.0431 | 4.2027 | 0.0710 |
| YASON integers and strings | 4 | 5.1843 | 4.1733 | 0.0700 |
| YASON decimals | 1 | 4.8746 | 2.2136 | 0.1660 |
| YASON decimals | 2 | 4.8312 | 2.9760 | 0.1080 |
| YASON decimals | 3 | 4.7901 | 2.4586 | 0.1580 |
| YASON decimals | 4 | 4.5461 | 2.3471 | 0.1270 |

The CL-JSON median fell from 20.893 to 13.957 seconds, down 33.2%.
SBCL took 1.696 seconds. This closes 36.1% of the original gap,
leaving an 8.23× ratio. A further 3.51 seconds would reach half the
baseline time. The YASON integer workload fell 19.0% (19.3% of the
gap closed, 59.3× SBCL). YASON decimals fell 50.1% (51.6% of the
gap closed, 16.9× SBCL).

A separate user CPU profile on CPUs 6 and 7 at 499 Hz captured
7,072 stacks including 394 T2 worker samples. Perf reported no lost
events. Median depth was 20 frames and maximum depth 52. Of those
stacks, 979 had one frame, 5,024 had an unmapped frame and 61 had
an unmapped leaf. RUN appeared in 5,024 stacks. Of the 429 stacks
containing %FORMAT, 427 passed through WRITE-JSON-NUMBER. These
inclusive counts overlap and incomplete stacks limit attribution.

## Exact proration on Linux x86-64

The checked workload splits 200,000 prices between net proceeds and
a 3.5% fee after 1,000 untimed items. Both totals must be exact.

```sh
taskset -c 2,3 target/release/egcl <bench/numbers/prorate.lisp
taskset -c 2,3 sbcl --noinform --no-userinit --no-sysinit --script bench/numbers/prorate.lisp
```

Median elapsed milliseconds from [four groups](prorate-b28fee46.csv)
on a Core Ultra 7 255H, Fedora. Each group used fresh processes in
the order below, reversed in even groups. Each block represents 10 ms.

```text
EGCL 7d872e86  ████████████████████████████  281.49
EGCL b28fee46  ██████                         61.60
SBCL 2.6.11    █████                          53.50
```

Reducing small ratios before allocating and letting GC reclaim the
results cut elapsed time by 78%. EGCL now reports 38,334,784 bytes
allocated and spent 2.8–3.1 ms in GC. The old zero byte count missed
pinned results. SBCL reports elapsed time to millisecond precision.
This workload isolates exact arithmetic. CL-JSON also parses strings,
interns keys and encodes objects, so its overall gain is much smaller.
