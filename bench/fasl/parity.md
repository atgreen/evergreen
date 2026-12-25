# Native FASL load through first use

Linux x86-64, Intel Core Ultra 7 255H, CPU 3, SBCL 2.6.11-2.fc44,
Evergreen 7a5926af. CL-PPCRE source at a2ea581c23fdc184168423adbd4b4c1f48d42743.
Both configurations ran with default tiering on a shared host. Cold-file
comparisons require an isolated machine and remain unverified, as do other
targets. The warm results below fail the [release criterion](../../docs/validation.md#fasl-load-through-first-use).

Follow the linked protocol with `TMPDIR` on disk and an explicit `--ppcre`.
A separate [SBCL control](rwf-control.csv) preceded the paired runs.
Each table covers 21 random-order pairs per workload with warm file pages
and fresh processes. Startup measures parent launch to receipt of a flushed
ready line after driver initialization. It includes pipe latency. Traversal
counts home symbols with function bindings via DO-SYMBOLS after the checked
result. Both are outside the LOAD and total timers. Clock probes checked
100,000 successive readings for monotonicity. Minimum positive steps were
1 microsecond for EGCL and 27 nanoseconds for SBCL in the initial run. The release run observed 1 microsecond and 35 nanoseconds.
Tiny first-call deltas are sensitive to clock granularity.

SHA-256 of the bundled executables

- `make release` — `9ab078bdf8d1556f18697f8030cef758a035ed5398376250c8bb548ff53fb8a9`
- `make build` — `5ce0f79a2822a0b25c4073042c47794f499d96388e951c98236e02d137dd11f4`

## Optimized release

[Raw samples](rwf-release.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1302 | 0.6432 / 0.7141 | 0.0056 | 0.6488 / 0.7202 | 18.3298 | 0.0128 |
| tiny | EGCL | 2128 | 1.4490 / 1.5600 | 0.0090 | 1.4580 / 1.5700 | 236.1071 | 1.2590 |
| medium | SBCL | 38783 | 1.2152 / 1.2629 | 0.0061 | 1.2211 / 1.2689 | 18.3842 | 0.0175 |
| medium | EGCL | 103622 | 12.5960 / 12.9620 | 0.0130 | 12.6100 / 12.9740 | 234.9437 | 1.6390 |
| large | SBCL | 1243901 | 18.9361 / 19.3533 | 0.0101 | 18.9461 / 19.3661 | 18.4120 | 0.3034 |
| large | EGCL | 3302815 | 354.6870 / 361.1490 | 0.0190 | 354.7060 / 361.1700 | 233.6364 | 6.3240 |
| cl-ppcre | SBCL | 851052 | 160.5170 / 161.9581 | 10.1578 | 170.6914 / 172.5035 | 19.6880 | 0.0747 |
| cl-ppcre | EGCL | 3107540 | 150.5640 / 154.3250 | 0.1070 | 150.6680 / 154.4410 | 255.0806 | 2.3760 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 2.1950 [2.1428, 2.2826] regression
tiny total: 2.1917 [2.1365, 2.2754] regression
medium load: 10.2975 [10.1777, 10.4440] regression
medium total: 10.2567 [10.1429, 10.4037] regression
large load: 18.7504 [18.6096, 18.9033] regression
large total: 18.7412 [18.6008, 18.8910] regression
cl-ppcre load: 0.9386 [0.9277, 0.9448] pass
cl-ppcre total: 0.8813 [0.8737, 0.8884] pass
```

## Default build

[Raw samples](rwf-baseline.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1302 | 0.7098 / 1.3551 | 0.0062 | 0.7167 / 1.3622 | 19.3617 | 0.0136 |
| tiny | EGCL | 2128 | 1.9200 / 5.4080 | 0.0120 | 1.9330 / 5.4230 | 260.2856 | 1.5500 |
| medium | SBCL | 38783 | 1.2381 / 1.3723 | 0.0064 | 1.2459 / 1.3790 | 18.3672 | 0.0166 |
| medium | EGCL | 103622 | 14.9820 / 17.2960 | 0.0180 | 15.0000 / 17.3160 | 244.2654 | 1.9720 |
| large | SBCL | 1243901 | 19.5634 / 19.9745 | 0.0140 | 19.5777 / 19.9907 | 18.4883 | 0.3573 |
| large | EGCL | 3302815 | 423.8610 / 428.5910 | 0.0220 | 423.8820 / 428.6150 | 245.2463 | 7.6530 |
| cl-ppcre | SBCL | 851052 | 162.9226 / 166.0322 | 10.4869 | 173.3034 / 176.5502 | 19.5979 | 0.0788 |
| cl-ppcre | EGCL | 3107540 | 184.0330 / 186.4280 | 0.1410 | 184.1780 / 186.5650 | 272.2964 | 2.9250 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 2.6555 [2.5781, 2.7796] regression
tiny total: 2.6494 [2.5750, 2.7710] regression
medium load: 12.0851 [11.8431, 12.3918] regression
medium total: 12.0395 [11.7995, 12.3389] regression
large load: 21.6905 [21.5490, 21.7408] regression
large total: 21.6781 [21.5360, 21.7257] regression
cl-ppcre load: 1.1232 [1.1220, 1.1318] regression
cl-ppcre total: 1.0570 [1.0547, 1.0627] regression
```

## Where to look next

A separate diagnostic sampled user cycles every 250,003 events with perf
and frame pointers on the ordinary build. Sampling ran between the ready
and first-result markers with JIT maps enabled. On 4,096 functions,
917 of 2,823 stacks included ENCODE-METADATA, 494 included PRIVATE-HELPER-SYMBOL,
271 included MATERIALIZE-LITERAL and 199 included DECODE-METADATA.
On CL-PPCRE, 484 of 1,380 stacks included ENCODE-METADATA. These inclusive
counts overlap and include instrumentation overhead. The loader prepares
live helper pools by encoding metadata again (eg2-4t38) and rebuilds helper
groups while publishing functions (eg2-stsh). Eliminating byte-at-a-time
reads alone cannot account for this gap.

## After the three P1 changes

Each change received a fresh comparison against SBCL on CPU 3 using
the same protocol and default build. The rows show paired median
EGCL/SBCL ratios for load / through first result. Samples were paired
within each row, so differences between rows include machine drift.
The default build missed all eight thresholds in each run.

| Merged code | One function | 128 functions | 4,096 functions | CL-PPCRE |
|---|---:|---:|---:|---:|
| [7a5926af baseline](rwf-baseline.csv) | 2.655 / 2.649 | 12.085 / 12.040 | 21.691 / 21.678 | 1.123 / 1.057 |
| [196115ba bulk reads](rwf-cp92.csv) | 2.664 / 2.658 | 12.248 / 12.199 | 22.076 / 22.066 | 1.128 / 1.061 |
| [f1336896 private symbols](rwf-nine.csv) | 2.741 / 2.732 | 12.085 / 12.025 | 22.021 / 22.005 | 1.111 / 1.045 |
| [dd433202 stamp paths](rwf-wnoi.csv) | 2.573 / 2.569 | 12.066 / 12.025 | 21.693 / 21.679 | 1.092 / 1.028 |

The release run below uses `make release` at dd433202. SHA-256
`f32dc103b096b293f87ddc235e40a9b08174f5111cf154036a87c7f71956bf3c`. The other measurements above
use `make build` unless explicitly labeled as release results.
The minimum positive clock increments were 30 ns for SBCL and
1 microsecond for EGCL. Both CL-PPCRE bounds pass. The six generated
workload comparisons still fail, leaving eg2-rwf open.

The optimized image also showed both helper costs in a separate
diagnostic at 7a5926af. On 4,096 functions, 410 of 2,342 user-cycle
samples included PRIVATE-HELPER-SYMBOL and 682 included
ENCODE-METADATA. The counts use the same sampling settings as the
default-build profile above. No diagnostics ran in the paired trials.

## Optimized release after the batch

[Raw samples](rwf-merged-release.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1302 | 0.6027 / 0.6654 | 0.0049 | 0.6074 / 0.6709 | 18.5370 | 0.0126 |
| tiny | EGCL | 2128 | 1.2360 / 1.3890 | 0.0090 | 1.2450 / 1.3980 | 231.9541 | 1.0950 |
| medium | SBCL | 38783 | 1.1986 / 1.2515 | 0.0057 | 1.2045 / 1.2576 | 18.6731 | 0.0163 |
| medium | EGCL | 103622 | 11.9930 / 12.5160 | 0.0110 | 12.0040 / 12.5270 | 232.9580 | 1.3860 |
| large | SBCL | 1243901 | 18.9303 / 19.2726 | 0.0101 | 18.9403 / 19.2836 | 18.7785 | 0.2852 |
| large | EGCL | 3302815 | 352.4250 / 355.1790 | 0.0190 | 352.4440 / 355.1980 | 232.8415 | 6.3100 |
| cl-ppcre | SBCL | 851052 | 159.9965 / 161.7030 | 10.1939 | 170.1891 / 171.9295 | 20.1729 | 0.0748 |
| cl-ppcre | EGCL | 3107540 | 145.0100 / 148.9790 | 0.1090 | 145.1250 / 149.0890 | 253.2068 | 2.3350 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 2.0500 [1.9726, 2.0875] regression
tiny total: 2.0470 [1.9710, 2.0836] regression
medium load: 10.3007 [10.0228, 10.3972] regression
medium total: 10.2651 [9.9862, 10.3606] regression
large load: 18.5814 [18.3750, 18.6741] regression
large total: 18.5740 [18.3648, 18.6659] regression
cl-ppcre load: 0.9050 [0.9019, 0.9116] pass
cl-ppcre total: 0.8516 [0.8484, 0.8575] pass
```

## Reusing the publication key

The resident session can keep the symbol for %PUBLISH-FUNCTION while
looking up its current function on each publication (eg2-stsh).
[Direct comparison](rwf-publisher-pairs.csv) on the same host and CPU
using the harness fixtures, 15 fresh-process pairs per fixture, random
order within pairs (seed 2026). Both binaries used `make release`.
The reference is dd433202. The candidate is 7ab952a6 plus this change,
SHA-256 `ac4a07bd785102171e8c3ee3d9a5738901f69dc4db49e541deb701976a4f26a7`.
Times are medians in milliseconds. Ratio columns give the paired
candidate/reference median and 95% interval (10,000 bootstrap samples,
seed 2026).

| Fixture | LOAD | Ratio | Through first result | Ratio |
|---|---:|---:|---:|---:|
| 1 | 1.370 → 1.308 | 0.961 [0.887, 1.037] | 1.379 → 1.317 | 0.961 [0.889, 1.041] |
| 128 | 12.090 → 9.775 | 0.807 [0.792, 0.824] | 12.100 → 9.785 | 0.807 [0.792, 0.827] |
| 4096 | 352.853 → 276.855 | 0.789 [0.784, 0.792] | 352.873 → 276.874 | 0.789 [0.784, 0.792] |
| cl-ppcre | 144.988 → 141.453 | 0.977 [0.964, 0.980] | 145.092 → 141.562 | 0.977 [0.964, 0.980] |

## Publisher change against SBCL, 21 pairs

[Raw samples](rwf-stsh-rel-gate.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1303 | 0.6005 / 0.6397 | 0.0051 | 0.6062 / 0.6457 | 18.6140 | 0.0125 |
| tiny | EGCL | 2132 | 1.2150 / 1.3380 | 0.0090 | 1.2240 / 1.3470 | 232.9340 | 1.1090 |
| medium | SBCL | 38784 | 1.2148 / 1.2808 | 0.0056 | 1.2209 / 1.2861 | 18.7849 | 0.0163 |
| medium | EGCL | 103626 | 9.8320 / 10.2480 | 0.0110 | 9.8410 / 10.2630 | 233.3831 | 1.3430 |
| large | SBCL | 1243902 | 18.9071 / 19.2304 | 0.0085 | 18.9159 / 19.2426 | 18.8506 | 0.2734 |
| large | EGCL | 3302819 | 278.5790 / 282.6190 | 0.0190 | 278.5980 / 282.6380 | 233.0684 | 6.2900 |
| cl-ppcre | SBCL | 851069 | 160.5192 / 162.2619 | 10.1576 | 170.9206 / 172.5199 | 20.2230 | 0.0729 |
| cl-ppcre | EGCL | 3107608 | 142.5990 / 144.3000 | 0.1110 | 142.7130 / 144.4360 | 254.2033 | 2.3560 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 1.9926 [1.9317, 2.0569] regression
tiny total: 1.9926 [1.9301, 2.0551] regression
medium load: 8.0284 [7.9317, 8.3185] regression
medium total: 7.9995 [7.9022, 8.2891] regression
large load: 14.7300 [14.6839, 14.7960] regression
large total: 14.7251 [14.6794, 14.7906] regression
cl-ppcre load: 0.8874 [0.8836, 0.8898] pass
cl-ppcre total: 0.8356 [0.8319, 0.8374] pass
```
