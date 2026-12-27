# Native FASL load through first use

Linux x86-64, Intel Core Ultra 7 255H, CPU 3, SBCL 2.6.11-2.fc44,
Evergreen 7a5926af. CL-PPCRE source at a2ea581c23fdc184168423adbd4b4c1f48d42743.
Both configurations ran with default tiering on a shared host. Cold-file
comparisons require an isolated machine and remain unverified, as do other
targets. The warm results below fail the [release criterion](../../docs/developer/validation.md#fasl-load-through-first-use).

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

## Compact worker transfer (eg2-4t38)

The 4,096-function workload repeatedly traversed packed Core to make
a private input for live optimization. In separate user-cycle profiles
of the default build, LIVE-HELPER-POOLS went from 985 of 2,242 samples
to 107 of 1,301, and ENCODE-METADATA from 902 to 1. The remaining
samples include 290 in READ-NATIVE-FILE, 264 in MATERIALIZE-LITERAL
and 253 in APPLY-FASL-ACTION. These are inclusive stack counts from
single diagnostic runs with incomplete unwinding. They can overlap.

[Direct comparisons](rwf-transfer-pairs.csv) used the same warm-page
procedure as the publisher comparison, 15 fresh-process pairs per
fixture. Both binaries used `make release`. The reference was the
publisher change merged in f714f38f. The candidate was f714f38f plus
the transfer change, SHA-256 `3dfee0196033e3fdf42e458f9b763660d3dddb05edb09073fb175844648f4726`.
Times are medians in milliseconds. Ratios are paired candidate/reference
medians with 95% intervals (10,000 bootstrap samples, seed 2026).

| Fixture | LOAD | Ratio | Through first result | Ratio |
|---|---:|---:|---:|---:|
| 1 | 1.331 → 1.409 | 1.033 [1.009, 1.090] | 1.340 → 1.419 | 1.033 [0.978, 1.090] |
| 128 | 9.920 → 6.662 | 0.669 [0.664, 0.683] | 9.932 → 6.673 | 0.670 [0.664, 0.683] |
| 4096 | 280.856 → 176.427 | 0.631 [0.623, 0.634] | 280.877 → 176.446 | 0.631 [0.623, 0.634] |
| cl-ppcre | 143.510 → 141.542 | 0.985 [0.972, 0.994] | 143.617 → 141.649 | 0.985 [0.972, 0.994] |

The first 15 pairs suggested a small regression on one definition.
A separate [101-pair repeat](rwf-transfer-tiny.csv) with the same
binaries and procedure did not reproduce a clear change.

| Fixture | LOAD | Ratio | Through first result | Ratio |
|---|---:|---:|---:|---:|
| 1 | 1.423 → 1.409 | 1.001 [0.983, 1.014] | 1.432 → 1.419 | 1.001 [0.983, 1.014] |

## Worker transfer against SBCL, optimized release

[Raw samples](rwf-transfer-rel-gate.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1303 | 0.6105 / 0.6877 | 0.0048 | 0.6153 / 0.6939 | 18.6679 | 0.0126 |
| tiny | EGCL | 2132 | 1.2930 / 1.3780 | 0.0090 | 1.3020 / 1.3880 | 233.8871 | 1.1630 |
| medium | SBCL | 38784 | 1.2079 / 1.2455 | 0.0053 | 1.2122 / 1.2522 | 18.8354 | 0.0163 |
| medium | EGCL | 103626 | 6.5060 / 6.8610 | 0.0110 | 6.5160 / 6.8730 | 233.4579 | 1.3370 |
| large | SBCL | 1243902 | 19.0292 / 19.5022 | 0.0100 | 19.0407 / 19.5147 | 18.9108 | 0.2740 |
| large | EGCL | 3302819 | 177.3630 / 181.1590 | 0.0190 | 177.3810 / 181.1800 | 234.0140 | 6.0340 |
| cl-ppcre | SBCL | 851069 | 161.8529 / 165.2853 | 10.4122 | 172.1967 / 176.1044 | 20.2874 | 0.0759 |
| cl-ppcre | EGCL | 3107608 | 143.9320 / 147.2710 | 0.1120 | 144.0430 / 147.4000 | 257.0962 | 2.3630 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 2.0751 [1.9703, 2.1746] regression
tiny total: 2.0775 [1.9765, 2.1717] regression
medium load: 5.4591 [5.3519, 5.5451] regression
medium total: 5.4276 [5.3388, 5.5233] regression
large load: 9.3587 [9.2465, 9.4617] regression
large total: 9.3545 [9.2427, 9.4583] regression
cl-ppcre load: 0.8868 [0.8838, 0.8920] pass
cl-ppcre total: 0.8346 [0.8310, 0.8383] pass
```

## Worker transfer against SBCL, default build

[Raw samples](rwf-transfer-default.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1303 | 0.7149 / 0.8162 | 0.0062 | 0.7211 / 0.8238 | 19.7872 | 0.0135 |
| tiny | EGCL | 2132 | 1.7490 / 1.9410 | 0.0110 | 1.7610 / 1.9540 | 253.6435 | 1.5130 |
| medium | SBCL | 38784 | 1.2362 / 1.3408 | 0.0063 | 1.2421 / 1.3476 | 18.3305 | 0.0171 |
| medium | EGCL | 103626 | 8.0790 / 8.3900 | 0.0140 | 8.0960 / 8.4060 | 247.5692 | 1.7690 |
| large | SBCL | 1243902 | 19.2167 / 19.4854 | 0.0125 | 19.2295 / 19.4963 | 18.6943 | 0.3280 |
| large | EGCL | 3302819 | 205.8140 / 209.4040 | 0.0220 | 205.8370 / 209.4260 | 246.8765 | 7.2510 |
| cl-ppcre | SBCL | 851069 | 163.0817 / 166.4495 | 10.4984 | 173.6180 / 181.4187 | 20.6363 | 0.0806 |
| cl-ppcre | EGCL | 3107608 | 174.5730 / 179.3910 | 0.1470 | 174.7170 / 179.5450 | 275.2425 | 2.9090 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 2.5172 [2.4735, 2.5446] regression
tiny total: 2.5105 [2.4672, 2.5402] regression
medium load: 6.4287 [6.2730, 6.5872] regression
medium total: 6.4087 [6.2557, 6.5709] regression
large load: 10.6537 [10.5756, 10.7373] regression
large total: 10.6481 [10.5683, 10.7332] regression
cl-ppcre load: 1.0692 [1.0631, 1.0776] regression
cl-ppcre total: 1.0054 [0.9996, 1.0133] inconclusive
```

Default build SHA-256 `eb2693ef10729832d405fdc88dd47a879ba19f3661a54544a37d0be86534b69a`.

## Empty destination package (eg2-64d6)

All three generated files begin with DEFPACKAGE using COMMON-LISP.
Checking every export for conflicts in a package with no present or
inherited names adds a fixed cost. Across 12 fresh one-function runs
of the default build, user-cycle sampling on CPU 5 found %CHECK-USE
in 191 stacks before the change and zero afterwards. Repeating the
profile on optimized releases gave 132 and zero. These separate
diagnostic runs have short sampling windows and incomplete stacks.

[Release pairs](rwf-pkg-pairs.csv) compare 7df6d8f2 with the package
change using the same 15-pair procedure as the transfer comparison.
Release SHA-256 `6a985fd05fbdcba1fb1652e15cae9c4b34c978d8b8b4153fabc045d80f05e6a7`.
Times are medians in milliseconds. Ratios are paired candidate/reference
medians with 95% intervals (10,000 bootstrap samples, seed 2026).

| Fixture | LOAD | Ratio | Through first result | Ratio |
|---|---:|---:|---:|---:|
| 1 | 1.382 → 0.566 | 0.402 [0.396, 0.426] | 1.391 → 0.576 | 0.406 [0.399, 0.429] |
| 128 | 6.861 → 5.981 | 0.873 [0.860, 0.883] | 6.874 → 5.992 | 0.873 [0.860, 0.880] |
| 4096 | 177.350 → 175.600 | 0.987 [0.981, 0.997] | 177.370 → 175.618 | 0.987 [0.983, 0.997] |
| cl-ppcre | 143.389 → 142.652 | 0.999 [0.981, 1.006] | 143.496 → 142.770 | 0.999 [0.981, 1.006] |

## Package change against SBCL, optimized release

[Raw samples](rwf-pkg-rel-gate.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1303 | 0.6228 / 0.7137 | 0.0050 | 0.6275 / 0.7197 | 18.8801 | 0.0128 |
| tiny | EGCL | 2132 | 0.5260 / 0.5950 | 0.0090 | 0.5340 / 0.6060 | 234.3178 | 1.5400 |
| medium | SBCL | 38784 | 1.2160 / 1.2727 | 0.0061 | 1.2230 / 1.2800 | 18.9157 | 0.0166 |
| medium | EGCL | 103626 | 5.9580 / 6.1850 | 0.0110 | 5.9680 / 6.1960 | 230.9073 | 1.6220 |
| large | SBCL | 1243902 | 19.5356 / 52.4978 | 0.0147 | 19.5505 / 52.5153 | 19.4755 | 0.3471 |
| large | EGCL | 3302819 | 179.5270 / 191.8860 | 0.0200 | 179.5480 / 191.9080 | 231.7005 | 6.3800 |
| cl-ppcre | SBCL | 851069 | 162.4085 / 202.9221 | 10.4997 | 172.8646 / 214.7800 | 20.7829 | 0.0782 |
| cl-ppcre | EGCL | 3107608 | 144.8860 / 401.2020 | 0.1190 | 145.0090 / 401.3290 | 253.3997 | 2.4390 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 0.8528 [0.8302, 0.8792] pass
tiny total: 0.8613 [0.8379, 0.8882] pass
medium load: 4.9418 [4.8570, 4.9653] regression
medium total: 4.9263 [4.8390, 4.9503] regression
large load: 9.1920 [9.1507, 9.2435] regression
large total: 9.1881 [9.1460, 9.2384] regression
cl-ppcre load: 0.8888 [0.8838, 0.8974] pass
cl-ppcre total: 0.8353 [0.8314, 0.8431] pass
```

## Package change against SBCL, default build

[Raw samples](rwf-pkg-default.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1303 | 0.6301 / 0.6899 | 0.0052 | 0.6358 / 0.6952 | 18.3200 | 0.0136 |
| tiny | EGCL | 2132 | 0.6420 / 0.6760 | 0.0110 | 0.6530 / 0.6870 | 242.2212 | 1.9000 |
| medium | SBCL | 38784 | 1.2424 / 1.3359 | 0.0063 | 1.2488 / 1.3426 | 19.1191 | 0.0176 |
| medium | EGCL | 103626 | 7.0500 / 7.4670 | 0.0150 | 7.0710 / 7.4820 | 244.8367 | 2.0610 |
| large | SBCL | 1243902 | 19.3841 / 19.6809 | 0.0129 | 19.3954 / 19.6975 | 19.1422 | 0.3258 |
| large | EGCL | 3302819 | 204.2290 / 209.1180 | 0.0210 | 204.2500 / 209.1410 | 241.1834 | 7.2180 |
| cl-ppcre | SBCL | 851069 | 162.5603 / 163.6613 | 10.4038 | 172.9947 / 174.2482 | 20.5759 | 0.0779 |
| cl-ppcre | EGCL | 3107608 | 173.8100 / 175.3630 | 0.1450 | 173.9660 / 175.5080 | 269.3417 | 2.9280 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 1.0214 [0.9912, 1.0335] inconclusive
tiny total: 1.0295 [1.0003, 1.0438] regression
medium load: 5.6077 [5.5201, 5.7408] regression
medium total: 5.5962 [5.5026, 5.7255] regression
large load: 10.5418 [10.4774, 10.5812] regression
large total: 10.5356 [10.4724, 10.5753] regression
cl-ppcre load: 1.0717 [1.0614, 1.0761] regression
cl-ppcre total: 1.0078 [0.9987, 1.0120] inconclusive
```

Default build SHA-256 `f0d9864901ff627284935001382e969cf0d675db19ed823ad66f619c218981d9`.

## Resolving file keywords once (eg2-0vk9)

Preflight retains each keyword's contract. The loader can reuse its
resolved symbol across actions until KEYWORD changes. A single-body
ordinary function also needs no operand stack or local callable table.
In a 4,096-definition default-build diagnostic, MATERIALIZE-KEYWORD
appeared in 58 of 1,296 user-cycle samples before and 1 of 1,241 after.
These single-run sample counts include incomplete stacks.

[Release pairs](rwf-defs-pairs.csv) compare d4d8032e with both
changes using the same 15-pair procedure as the package comparison.
Release SHA-256 `f64bf96737cd9df7fabe1d1beddf687840e1cd489f3ac4c3dec93c7e3f4dbeaa`.
Times are medians in milliseconds. Ratios are paired candidate/reference
medians with 95% intervals (10,000 bootstrap samples, seed 2026).

| Fixture | LOAD | Ratio | Through first result | Ratio |
|---|---:|---:|---:|---:|
| 1 | 0.522 → 0.515 | 0.972 [0.958, 0.996] | 0.531 → 0.524 | 0.973 [0.959, 0.997] |
| 128 | 6.002 → 5.845 | 0.971 [0.943, 0.986] | 6.013 → 5.856 | 0.971 [0.943, 0.981] |
| 4096 | 178.044 → 172.210 | 0.965 [0.959, 0.969] | 178.063 → 172.229 | 0.965 [0.959, 0.973] |
| cl-ppcre | 144.696 → 143.077 | 0.990 [0.979, 0.999] | 144.809 → 143.190 | 0.990 [0.979, 0.999] |

### Time before the first load action

In a [separate diagnostic](rwf-defs-preflight.csv), each sample started
a fresh release process on CPU 3 with warm pages. The driver opened the
same source-free artifact, consumed the leading zero byte, then timed
only READ-NATIVE-FILE using GET-INTERNAL-REAL-TIME. After the timer it
counted the returned actions and checked that the fixture package did
not exist. The 11-run medians were 1.850 ms for 128 definitions and
49.420 ms for 4,096. This includes reading the payload, decoding the
graphs, checking native objects and Core, and building the action list.
These medians alone exceed the full SBCL load medians in the paired run
below. Improvements to installation alone cannot close the gap.

## File keyword reuse and function installation against SBCL, optimized release

[Raw samples](rwf-defs-rel-gate.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1303 | 0.6020 / 0.6522 | 0.0050 | 0.6064 / 0.6574 | 18.1085 | 0.0128 |
| tiny | EGCL | 2132 | 0.5350 / 0.5810 | 0.0090 | 0.5450 / 0.5900 | 230.2165 | 1.5010 |
| medium | SBCL | 38784 | 1.1930 / 1.2306 | 0.0054 | 1.1984 / 1.2356 | 18.1260 | 0.0174 |
| medium | EGCL | 103626 | 5.7680 / 6.3220 | 0.0100 | 5.7780 / 6.3430 | 229.8262 | 1.6350 |
| large | SBCL | 1243902 | 19.2357 / 19.5509 | 0.0106 | 19.2483 / 19.5661 | 18.3388 | 0.3149 |
| large | EGCL | 3302819 | 171.9870 / 176.0550 | 0.0200 | 172.0070 / 176.0750 | 231.1189 | 6.1020 |
| cl-ppcre | SBCL | 851069 | 162.8397 / 165.7032 | 10.3881 | 173.2781 / 176.3951 | 20.0462 | 0.0756 |
| cl-ppcre | EGCL | 3107608 | 141.9390 / 145.0430 | 0.1180 | 142.0500 / 145.1660 | 252.7835 | 2.4190 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 0.8739 [0.8431, 0.9136] pass
tiny total: 0.8827 [0.8521, 0.9194] pass
medium load: 4.8298 [4.7362, 4.9374] regression
medium total: 4.8173 [4.7237, 4.9249] regression
large load: 8.9857 [8.9248, 9.0296] regression
large total: 8.9823 [8.9201, 9.0254] regression
cl-ppcre load: 0.8724 [0.8687, 0.8784] pass
cl-ppcre total: 0.8210 [0.8162, 0.8267] pass
```

## File keyword reuse and function installation against SBCL, default build

[Raw samples](rwf-defs-default.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1303 | 0.6077 / 0.6420 | 0.0049 | 0.6126 / 0.6465 | 18.6440 | 0.0126 |
| tiny | EGCL | 2132 | 0.5760 / 0.6110 | 0.0100 | 0.5860 / 0.6210 | 237.2970 | 1.6560 |
| medium | SBCL | 38784 | 1.1967 / 1.2323 | 0.0056 | 1.2023 / 1.2377 | 18.8360 | 0.0163 |
| medium | EGCL | 103626 | 6.4560 / 6.6740 | 0.0120 | 6.4680 / 6.6860 | 237.8299 | 1.8540 |
| large | SBCL | 1243902 | 18.9272 / 19.4275 | 0.0096 | 18.9362 / 19.4399 | 18.9178 | 0.2725 |
| large | EGCL | 3302819 | 192.3630 / 194.8050 | 0.0200 | 192.3820 / 194.8260 | 237.2121 | 6.9480 |
| cl-ppcre | SBCL | 851069 | 159.6507 / 160.9538 | 10.1205 | 169.7332 / 171.1238 | 20.1619 | 0.0711 |
| cl-ppcre | EGCL | 3107608 | 165.9810 / 168.7760 | 0.1330 | 166.1150 / 168.9140 | 263.9008 | 2.8040 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 0.9564 [0.9288, 0.9770] pass
tiny total: 0.9643 [0.9367, 0.9840] pass
medium load: 5.4381 [5.3257, 5.4567] regression
medium total: 5.4199 [5.3125, 5.4457] regression
large load: 10.1359 [10.0657, 10.2449] regression
large total: 10.1322 [10.0608, 10.2407] regression
cl-ppcre load: 1.0405 [1.0333, 1.0463] regression
cl-ppcre total: 0.9801 [0.9725, 0.9847] pass
```

Default build SHA-256 `d3015dfd2e14e238b8ac8adf3f3962fd66def643252169f60cf84c2594b50857`.

## Preflight for repeated definitions (eg2-rw2r)

The [preflight diagnostic](rwf-rw2r-preflight.csv) above was repeated
with af7ec23f and the new loader on Linux x86-64. Each series used 11
fresh processes, CPU 3 and warm file pages. Before any package action,
median READ-NATIVE-FILE time fell from 1.884 to 0.958 ms for
128 definitions and from 49.482 to 18.620 ms for 4,096. The loader
compares each matching graph against a validated record, checks each
object and checksum, and shares immutable index shells until the load
actions create private vectors and pairs. The full measurements below
include materialization, symbol lookup, installation and Core retention.

[Optimized release pairs](rwf-rw2r-pairs.csv) compare af7ec23f with
this change. Medians are in milliseconds. Ratios use 15 randomized
pairs and 95% bootstrap intervals (10,000 resamples, seed 2026).
Release SHA-256 `83accd5f035738340e39fc36d176dc97c9d133696ddeb938bd4b29aa3e799cdf`.

| Fixture | LOAD | Ratio | Through first result | Ratio |
|---|---:|---:|---:|---:|
| 1 | 0.499 → 0.517 | 1.036 [1.002, 1.116] | 0.508 → 0.526 | 1.037 [1.000, 1.114] |
| 128 | 5.745 → 4.994 | 0.879 [0.857, 0.897] | 5.756 → 5.005 | 0.879 [0.859, 0.892] |
| 4096 | 172.714 → 142.018 | 0.823 [0.818, 0.835] | 172.734 → 142.038 | 0.823 [0.818, 0.835] |
| cl-ppcre | 140.432 → 141.118 | 1.002 [0.996, 1.012] | 140.543 → 141.229 | 1.001 [0.996, 1.012] |

An independent [61-pair tiny repeat](rwf-rw2r-tiny.csv) used order
seed 2027 and bootstrap seed 2026. LOAD rose from 0.490 to 0.505 ms
with a ratio of 1.039 [1.025, 1.053]. Total rose from 0.498 to
0.514 ms with a ratio of 1.039 [1.026, 1.050]. This small regression
is tracked in eg2-ghqv. The release still beats SBCL on tiny and
CL-PPCRE. Preflight fits below SBCL's full median LOAD on medium and
large by itself. Complete loads still exceed the budget on both.

## Repeated definitions against SBCL, optimized release

[Raw samples](rwf-rw2r-rel-gate.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1303 | 0.5993 / 0.6696 | 0.0049 | 0.6053 / 0.6743 | 18.0814 | 0.0125 |
| tiny | EGCL | 2132 | 0.5420 / 0.5710 | 0.0090 | 0.5500 / 0.5790 | 229.9014 | 1.4180 |
| medium | SBCL | 38784 | 1.1855 / 1.2208 | 0.0060 | 1.1916 / 1.2269 | 17.7188 | 0.0163 |
| medium | EGCL | 103626 | 4.9830 / 5.1620 | 0.0100 | 4.9930 / 5.1720 | 230.4169 | 1.5830 |
| large | SBCL | 1243902 | 18.9653 / 19.3382 | 0.0105 | 18.9757 / 19.3494 | 18.4353 | 0.2900 |
| large | EGCL | 3302819 | 139.8630 / 143.0400 | 0.0190 | 139.8820 / 143.0600 | 229.6323 | 5.9260 |
| cl-ppcre | SBCL | 851069 | 160.1545 / 161.7653 | 10.1840 | 170.4542 / 172.3452 | 19.7842 | 0.0721 |
| cl-ppcre | EGCL | 3107608 | 139.8470 / 143.5710 | 0.1180 | 139.9590 / 143.6850 | 249.8786 | 2.3440 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 0.9027 [0.8770, 0.9179] pass
tiny total: 0.9086 [0.8848, 0.9219] pass
medium load: 4.2127 [4.1729, 4.2886] regression
medium total: 4.2051 [4.1599, 4.2751] regression
large load: 7.3486 [7.3103, 7.4272] regression
large total: 7.3462 [7.3070, 7.4234] regression
cl-ppcre load: 0.8756 [0.8695, 0.8776] pass
cl-ppcre total: 0.8245 [0.8187, 0.8264] pass
```

## Repeated definitions against SBCL, default build

[Raw samples](rwf-rw2r-default.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1303 | 0.6172 / 0.6487 | 0.0052 | 0.6235 / 0.6541 | 18.2667 | 0.0126 |
| tiny | EGCL | 2132 | 0.6120 / 0.6300 | 0.0100 | 0.6230 / 0.6400 | 240.5150 | 1.8520 |
| medium | SBCL | 38784 | 1.2537 / 1.3253 | 0.0065 | 1.2604 / 1.3321 | 18.5280 | 0.0170 |
| medium | EGCL | 103626 | 5.6970 / 5.9370 | 0.0130 | 5.7100 / 5.9520 | 242.2317 | 1.9980 |
| large | SBCL | 1243902 | 19.2045 / 19.6842 | 0.0117 | 19.2143 / 19.6990 | 18.6444 | 0.3121 |
| large | EGCL | 3302819 | 157.7860 / 159.7210 | 0.0210 | 157.8090 / 159.7430 | 240.9491 | 7.3090 |
| cl-ppcre | SBCL | 851069 | 161.9919 / 162.7102 | 10.4020 | 172.4606 / 173.2364 | 19.6167 | 0.0759 |
| cl-ppcre | EGCL | 3107608 | 170.3840 / 172.7210 | 0.1440 | 170.5340 / 172.8650 | 267.7685 | 2.9160 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 0.9848 [0.9685, 1.0229] inconclusive
tiny total: 0.9938 [0.9791, 1.0327] inconclusive
medium load: 4.5481 [4.5043, 4.5818] regression
medium total: 4.5347 [4.4937, 4.5723] regression
large load: 8.1995 [8.1558, 8.2285] regression
large total: 8.1947 [8.1522, 8.2253] regression
cl-ppcre load: 1.0525 [1.0479, 1.0553] regression
cl-ppcre total: 0.9900 [0.9858, 0.9935] pass
```

Default build SHA-256 `9d78087c6afe73fd79141b92fa4ddc2acfde13e46d3b1665bec110031f20d8b1`.

## Newest body first (eg2-xh87)

Publishing a newly installed definition used to scan older bodies first.
Reverse traversal checks the newest body in one comparison and still
accepts aliases of older bodies. On 4,096 definitions the self sample
count in symbol_cell_slow fell from 87/957 to 5/887 in separate default
build profiles (perf cycles:u, period 250003, LOAD through first result).
The samples include other symbol operations.

[Scaling runs](rwf-xh87-scale.csv) compare 3e311a6a with this change,
using default builds, fresh processes and warm file pages on CPU 3.
[Release pairs](rwf-xh87-pairs.csv) compare the same revisions using
make release. Each comparison uses 15 randomized pairs per fixture.
Times are medians in milliseconds, ratios are paired medians with
95% bootstrap intervals (10,000 resamples, seed 2026).

| Default build | LOAD | Ratio | Through first result | Ratio |
|---|---:|---:|---:|---:|
| 1024 | 37.269 → 36.421 | 0.987 [0.964, 1.002] | 37.289 → 36.440 | 0.987 [0.964, 1.002] |
| 2048 | 75.347 → 72.102 | 0.959 [0.947, 0.964] | 75.367 → 72.124 | 0.959 [0.953, 0.964] |
| 4096 | 156.688 → 144.685 | 0.922 [0.912, 0.928] | 156.711 → 144.708 | 0.922 [0.913, 0.928] |
| 8192 | 347.342 → 303.439 | 0.874 [0.868, 0.882] | 347.369 → 303.468 | 0.874 [0.865, 0.883] |

| Optimized release | LOAD | Ratio | Through first result | Ratio |
|---|---:|---:|---:|---:|
| 1 | 0.526 → 0.524 | 0.982 [0.967, 1.032] | 0.534 → 0.533 | 0.984 [0.968, 1.034] |
| 128 | 5.026 → 5.006 | 0.996 [0.970, 1.020] | 5.036 → 5.016 | 0.996 [0.970, 1.020] |
| 4096 | 140.710 → 127.542 | 0.917 [0.900, 0.930] | 140.727 → 127.562 | 0.917 [0.901, 0.924] |
| cl-ppcre | 139.274 → 138.481 | 0.995 [0.985, 1.000] | 139.388 → 138.592 | 0.995 [0.985, 0.999] |

Release SHA-256 `35104fcddc82ba74bab898c0770de0f359596164fd4c79fe39027b158e93975c`.
Default SHA-256 `017fd5cf5e8efb0e2c4906466d925e09a4564395f5e946d56fa9604e0c65dc4a`.

## Newest body first against SBCL, optimized release

[Raw samples](rwf-xh87-rel-gate.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1303 | 0.5995 / 0.6402 | 0.0092 | 0.6090 / 0.6499 | 19.1123 | 0.0123 |
| tiny | EGCL | 2132 | 0.5020 / 0.5630 | 0.0090 | 0.5160 / 0.5720 | 228.9664 | 1.3910 |
| medium | SBCL | 38784 | 1.1846 / 1.2408 | 0.0097 | 1.1954 / 1.2508 | 19.2973 | 0.0161 |
| medium | EGCL | 103626 | 4.9040 / 5.1010 | 0.0100 | 4.9160 / 5.1110 | 229.7837 | 1.5370 |
| large | SBCL | 1243902 | 19.0049 / 19.5103 | 0.0145 | 19.0208 / 19.5281 | 19.4733 | 0.2949 |
| large | EGCL | 3302819 | 129.5100 / 132.2910 | 0.0180 | 129.5270 / 132.3110 | 230.6840 | 6.0410 |
| cl-ppcre | SBCL | 851069 | 160.6025 / 162.4395 | 10.1816 | 170.7686 / 172.8445 | 20.7747 | 0.0726 |
| cl-ppcre | EGCL | 3107608 | 139.3690 / 142.2140 | 0.1180 | 139.4840 / 142.3490 | 251.0501 | 2.3540 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 0.8340 [0.8092, 0.8983] pass
tiny total: 0.8358 [0.8111, 0.9011] pass
medium load: 4.1076 [4.0904, 4.2115] regression
medium total: 4.0806 [4.0650, 4.1820] regression
large load: 6.8094 [6.7597, 6.8470] regression
large total: 6.8057 [6.7552, 6.8421] regression
cl-ppcre load: 0.8687 [0.8644, 0.8733] pass
cl-ppcre total: 0.8174 [0.8133, 0.8219] pass
```

## Newest body first against SBCL, default build

[Raw samples](rwf-xh87-default.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1303 | 0.6568 / 0.6982 | 0.0056 | 0.6629 / 0.7043 | 18.5976 | 0.0130 |
| tiny | EGCL | 2132 | 0.6250 / 0.6790 | 0.0100 | 0.6350 / 0.6900 | 242.8736 | 1.9280 |
| medium | SBCL | 38784 | 1.2245 / 1.3494 | 0.0063 | 1.2313 / 1.3555 | 18.0734 | 0.0171 |
| medium | EGCL | 103626 | 5.6960 / 5.9910 | 0.0130 | 5.7100 / 6.0050 | 244.0951 | 2.0250 |
| large | SBCL | 1243902 | 19.2635 / 19.4790 | 0.0118 | 19.2753 / 19.4922 | 18.0828 | 0.3044 |
| large | EGCL | 3302819 | 147.0200 / 148.6030 | 0.0220 | 147.0400 / 148.6240 | 241.4932 | 7.3650 |
| cl-ppcre | SBCL | 851069 | 162.2123 / 163.8750 | 10.4253 | 172.5239 / 174.4089 | 19.9953 | 0.0776 |
| cl-ppcre | EGCL | 3107608 | 170.3010 / 173.0270 | 0.1470 | 170.4400 / 173.1740 | 269.0023 | 2.9720 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 0.9616 [0.9322, 0.9791] pass
tiny total: 0.9704 [0.9399, 0.9862] pass
medium load: 4.6473 [4.6093, 4.7586] regression
medium total: 4.6355 [4.5989, 4.7468] regression
large load: 7.6137 [7.5795, 7.6641] regression
large total: 7.6106 [7.5759, 7.6611] regression
cl-ppcre load: 1.0531 [1.0443, 1.0608] regression
cl-ppcre total: 0.9907 [0.9818, 0.9972] pass
```

## Symbol resolution (eg2-bt7m)

On an ordinary package, INTERN can resolve an existing name or create
a fresh one in a single lookup. Publication also reads the symbol's
home package once. Access checks for external names, COMMON-LISP and
KEYWORD still use the existing reader logic.

[Default build pairs](rwf-bt7m-direct.csv) compare 7390c513 with this
change over 21 randomized pairs for 128 and 4096 functions on CPU 3.
[Release pairs](rwf-bt7m-pairs.csv) compare the same revisions over
15 pairs for all workloads. Times are medians in milliseconds, ratios
are paired medians with 95% bootstrap intervals (10,000 resamples,
seed 2026).

| Default build | LOAD | Ratio | Through first result | Ratio |
|---|---:|---:|---:|---:|
| 128 | 5.615 → 5.582 | 1.005 [0.990, 1.014] | 5.629 → 5.595 | 1.005 [0.990, 1.014] |
| 4096 | 146.666 → 144.319 | 0.987 [0.977, 0.999] | 146.720 → 144.341 | 0.987 [0.977, 0.999] |

| Optimized release | LOAD | Ratio | Through first result | Ratio |
|---|---:|---:|---:|---:|
| 1 | 0.508 → 0.514 | 0.987 [0.960, 1.053] | 0.516 → 0.523 | 0.991 [0.955, 1.022] |
| 128 | 4.989 → 4.981 | 0.989 [0.973, 1.012] | 4.998 → 4.990 | 0.989 [0.971, 1.009] |
| 4096 | 130.170 → 128.540 | 0.993 [0.971, 1.001] | 130.187 → 128.561 | 0.993 [0.971, 1.001] |
| cl-ppcre | 138.729 → 139.422 | 1.000 [0.989, 1.010] | 138.835 → 139.533 | 1.000 [0.993, 1.010] |

All four 15-pair LOAD intervals include 1. An independent
[61-pair repeat](rwf-bt7m-repeat.csv) with order seed 2027 and
bootstrap seed 2026 measured the large release fixture again.

| Release repeat | LOAD | Ratio | Through first result | Ratio |
|---|---:|---:|---:|---:|
| 4096 | 128.729 → 126.939 | 0.985 [0.979, 0.996] | 128.747 → 126.957 | 0.985 [0.977, 0.996] |

Release SHA-256 `a15a632343b6542f28dcb71285255053976dcee9234ca7c37ecfcaa2cf9e8757`.
Default SHA-256 `104b1bbaed3184697a88603f0722ff90595915632a3c4129855c7f62f9fe27ed`.

## Symbol resolution against SBCL, optimized release

[Raw samples](rwf-bt7m-rel-gate.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1303 | 0.6061 / 0.6510 | 0.0093 | 0.6158 / 0.6600 | 19.1908 | 0.0125 |
| tiny | EGCL | 2132 | 0.5090 / 0.5420 | 0.0080 | 0.5180 / 0.5520 | 229.5832 | 1.3530 |
| medium | SBCL | 38784 | 1.1989 / 1.2307 | 0.0101 | 1.2091 / 1.2412 | 19.3498 | 0.0161 |
| medium | EGCL | 103626 | 4.8830 / 5.1110 | 0.0100 | 4.8930 / 5.1220 | 230.2696 | 1.5550 |
| large | SBCL | 1243902 | 18.8900 / 19.2418 | 0.0129 | 18.9019 / 19.2565 | 19.4721 | 0.2694 |
| large | EGCL | 3302819 | 127.2020 / 129.9400 | 0.0180 | 127.2200 / 129.9570 | 229.6212 | 5.8880 |
| cl-ppcre | SBCL | 851069 | 160.7064 / 162.4269 | 10.1716 | 170.8780 / 172.6915 | 20.7440 | 0.0709 |
| cl-ppcre | EGCL | 3107608 | 138.6500 / 140.9050 | 0.1170 | 138.7660 / 141.0230 | 250.4517 | 2.3340 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 0.8533 [0.8246, 0.8899] pass
tiny total: 0.8574 [0.8262, 0.8932] pass
medium load: 4.0596 [4.0121, 4.0965] regression
medium total: 4.0322 [3.9908, 4.0711] regression
large load: 6.7315 [6.6634, 6.7819] regression
large total: 6.7282 [6.6607, 6.7784] regression
cl-ppcre load: 0.8648 [0.8609, 0.8714] pass
cl-ppcre total: 0.8141 [0.8103, 0.8195] pass
```

## Symbol resolution against SBCL, default build

[Raw samples](rwf-bt7m-default.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1303 | 0.6223 / 0.6770 | 0.0068 | 0.6290 / 0.6852 | 17.9343 | 0.0125 |
| tiny | EGCL | 2132 | 0.6150 / 0.6570 | 0.0100 | 0.6260 / 0.6670 | 241.7887 | 1.9200 |
| medium | SBCL | 38784 | 1.1894 / 1.2482 | 0.0078 | 1.1975 / 1.2568 | 18.3024 | 0.0164 |
| medium | EGCL | 103626 | 5.5520 / 5.6520 | 0.0120 | 5.5640 / 5.6660 | 240.7272 | 1.9030 |
| large | SBCL | 1243902 | 19.3533 / 19.5457 | 0.0141 | 19.3674 / 19.5621 | 18.2143 | 0.3510 |
| large | EGCL | 3302819 | 145.6680 / 147.7980 | 0.0220 | 145.6870 / 147.8200 | 241.9760 | 7.3460 |
| cl-ppcre | SBCL | 851069 | 161.8931 / 164.0906 | 10.4748 | 172.3939 / 175.8423 | 20.7457 | 0.0776 |
| cl-ppcre | EGCL | 3107608 | 170.4830 / 172.1170 | 0.1480 | 170.6320 / 172.2660 | 268.9338 | 2.9540 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 0.9885 [0.9639, 1.0140] inconclusive
tiny total: 0.9953 [0.9691, 1.0207] inconclusive
medium load: 4.6594 [4.5727, 4.6741] regression
medium total: 4.6390 [4.5538, 4.6559] regression
large load: 7.5321 [7.4985, 7.5620] regression
large total: 7.5266 [7.4942, 7.5578] regression
cl-ppcre load: 1.0522 [1.0468, 1.0550] regression
cl-ppcre total: 0.9894 [0.9833, 0.9912] pass
```

## Cold-file diagnostic on the shared host (eg2-chy4)

This run exercises the Linux page check. **Host isolation remains
unverified.** Each of the 168 processes waited for zero resident pages
across its private fixtures before beginning LOAD. These measurements
cannot satisfy the isolated-host gate in eg2-5xix. The executable is
the optimized symbol resolution build above (01125949). CPU 3, the
same library revision and SBCL version, 21 randomized pairs.

[Raw samples](rwf-chy4-diagnostic.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1303 | 0.6528 / 0.7193 | 0.0097 | 0.6631 / 0.7302 | 19.4552 | 0.0126 |
| tiny | EGCL | 2132 | 0.6150 / 0.7700 | 0.0090 | 0.6240 / 0.7810 | 236.1251 | 1.4840 |
| medium | SBCL | 38784 | 2.4613 / 2.6985 | 0.0102 | 2.4717 / 2.7090 | 19.4834 | 0.0163 |
| medium | EGCL | 103626 | 5.9040 / 15.0280 | 0.0090 | 5.9130 / 15.0370 | 235.5211 | 1.6590 |
| large | SBCL | 1243902 | 20.7447 / 29.5289 | 0.0141 | 20.7603 / 29.5423 | 19.5456 | 0.2958 |
| large | EGCL | 3302819 | 132.4180 / 140.6150 | 0.0190 | 132.4360 / 140.6340 | 235.5862 | 5.9750 |
| cl-ppcre | SBCL | 851069 | 170.9982 / 177.8052 | 10.2231 | 181.0769 / 188.2176 | 21.0013 | 0.0722 |
| cl-ppcre | EGCL | 3107608 | 161.5230 / 168.8380 | 0.1130 | 161.6370 / 168.9520 | 256.6209 | 2.4070 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 0.9848 [0.9282, 1.0272] inconclusive
tiny total: 0.9731 [0.9282, 1.0088] inconclusive
medium load: 2.8143 [2.2878, 3.9444] regression
medium total: 2.8040 [2.2832, 3.9249] regression
large load: 6.4152 [6.1473, 6.5117] regression
large total: 6.4125 [6.1438, 6.5086] regression
cl-ppcre load: 0.9451 [0.9215, 0.9571] pass
cl-ppcre total: 0.8900 [0.8713, 0.9031] pass
```

## Worker dictionary reuse (eg2-yah8)

When loading repeated graph shapes, the live compiler transfer can
copy one file-local prefix for the keyword spellings and write private
labels and packed instructions afresh. The default-build 4,096-function
profiles found FLAT-HELPER-INPUT on 100 of 849 sampled user-cycle
stacks before and 58 of 775 after (perf cycles:u, period 250003, LOAD
through first result). Some stacks are incomplete.

[Default build pairs](rwf-yah8-direct.csv) compare 97b4bb6e with this
change over 21 randomized pairs for 128 and 4096 functions on CPU 3.
[Release pairs](rwf-yah8-pairs.csv) compare the same revisions over
15 pairs for all workloads. Times are medians in milliseconds, ratios
are paired medians with 95% bootstrap intervals (10,000 resamples,
seed 2026).

| Default build | LOAD | Ratio | Through first result | Ratio |
|---|---:|---:|---:|---:|
| 128 | 5.505 → 5.068 | 0.932 [0.914, 0.943] | 5.517 → 5.080 | 0.933 [0.914, 0.943] |
| 4096 | 143.062 → 128.900 | 0.910 [0.901, 0.912] | 143.083 → 128.922 | 0.910 [0.901, 0.912] |

| Optimized release | LOAD | Ratio | Through first result | Ratio |
|---|---:|---:|---:|---:|
| 1 | 0.502 → 0.489 | 0.970 [0.925, 1.022] | 0.510 → 0.497 | 0.973 [0.922, 1.019] |
| 128 | 4.906 → 4.542 | 0.918 [0.894, 0.928] | 4.915 → 4.551 | 0.918 [0.895, 0.931] |
| 4096 | 126.868 → 116.247 | 0.915 [0.912, 0.924] | 126.887 → 116.265 | 0.915 [0.912, 0.921] |
| cl-ppcre | 138.723 → 139.113 | 1.003 [0.989, 1.020] | 138.834 → 139.223 | 1.003 [0.994, 1.010] |

Release SHA-256 `cd3fd93e0839b216833b76ab6470de9d00021866a6655030bd72f1fe73e03291`.
Default SHA-256 `e26c9540eb29cce6d969926d9a40d4330b183944df3286fb31c5d2db8ad6fd49`.

## Worker dictionary reuse against SBCL, optimized release

[Raw samples](rwf-yah8-rel-gate.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1315 | 0.6135 / 0.6679 | 0.0095 | 0.6230 / 0.6778 | 19.3108 | 0.0125 |
| tiny | EGCL | 2180 | 0.5160 / 0.5600 | 0.0090 | 0.5250 / 0.5690 | 229.4625 | 1.4470 |
| medium | SBCL | 38796 | 1.1884 / 1.2405 | 0.0098 | 1.2011 / 1.2510 | 19.3185 | 0.0164 |
| medium | EGCL | 103674 | 4.5690 / 4.7590 | 0.0100 | 4.5790 / 4.7680 | 228.4132 | 1.5150 |
| large | SBCL | 1243914 | 18.8970 / 19.3380 | 0.0135 | 18.9116 / 19.3531 | 19.3773 | 0.2898 |
| large | EGCL | 3302867 | 116.6710 / 119.8420 | 0.0190 | 116.6900 / 119.8600 | 228.6954 | 5.9500 |
| cl-ppcre | SBCL | 851273 | 160.9397 / 162.7558 | 10.1834 | 171.0913 / 172.9607 | 20.8661 | 0.0725 |
| cl-ppcre | EGCL | 3108424 | 139.2110 / 142.1540 | 0.1100 | 139.3290 / 142.2720 | 250.0254 | 2.3060 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 0.8577 [0.8190, 0.8735] pass
tiny total: 0.8608 [0.8209, 0.8741] pass
medium load: 3.8479 [3.7898, 3.8939] regression
medium total: 3.8242 [3.7651, 3.8686] regression
large load: 6.1184 [6.0763, 6.1989] regression
large total: 6.1151 [6.0734, 6.1950] regression
cl-ppcre load: 0.8648 [0.8616, 0.8726] pass
cl-ppcre total: 0.8129 [0.8114, 0.8216] pass
```

## Worker dictionary reuse against SBCL, default build

[Raw samples](rwf-yah8-default.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1303 | 0.6089 / 0.6681 | 0.0095 | 0.6188 / 0.6788 | 19.1514 | 0.0125 |
| tiny | EGCL | 2132 | 0.5900 / 0.6320 | 0.0100 | 0.5990 / 0.6420 | 238.2483 | 1.7420 |
| medium | SBCL | 38784 | 1.2183 / 1.2697 | 0.0103 | 1.2285 / 1.2809 | 19.2931 | 0.0167 |
| medium | EGCL | 103626 | 5.1410 / 5.4000 | 0.0120 | 5.1530 / 5.4120 | 240.2038 | 1.9880 |
| large | SBCL | 1243902 | 18.9328 / 19.2111 | 0.0132 | 18.9454 / 19.2280 | 19.2905 | 0.2757 |
| large | EGCL | 3302819 | 127.5350 / 130.5690 | 0.0210 | 127.5570 / 130.5910 | 238.9134 | 7.0510 |
| cl-ppcre | SBCL | 851069 | 160.9181 / 162.4793 | 10.1741 | 170.9491 / 172.8374 | 20.8342 | 0.0710 |
| cl-ppcre | EGCL | 3107608 | 168.1350 / 171.6930 | 0.1430 | 168.2760 / 171.8360 | 266.6787 | 2.8350 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 0.9787 [0.9493, 1.0063] inconclusive
tiny total: 0.9793 [0.9496, 1.0101] inconclusive
medium load: 4.2220 [4.1590, 4.3349] regression
medium total: 4.1977 [4.1343, 4.3137] regression
large load: 6.7580 [6.7260, 6.7746] regression
large total: 6.7545 [6.7221, 6.7712] regression
cl-ppcre load: 1.0490 [1.0427, 1.0536] regression
cl-ppcre total: 0.9870 [0.9814, 0.9911] pass
```

## Worker dictionary reuse with nonresident files on the shared host (diagnostic only)

[Raw samples](rwf-yah8-cold.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1303 | 0.6749 / 0.7880 | 0.0101 | 0.6844 / 0.7991 | 19.7024 | 0.0130 |
| tiny | EGCL | 2132 | 0.6240 / 0.7670 | 0.0100 | 0.6400 / 0.7780 | 232.0450 | 1.6270 |
| medium | SBCL | 38784 | 1.7150 / 2.6016 | 0.0106 | 1.7261 / 2.6123 | 19.5837 | 0.0167 |
| medium | EGCL | 103626 | 5.7350 / 14.5860 | 0.0100 | 5.7460 / 14.5950 | 230.0322 | 1.6430 |
| large | SBCL | 1243902 | 20.5039 / 29.4804 | 0.0141 | 20.5166 / 29.4984 | 19.6935 | 0.2839 |
| large | EGCL | 3302819 | 121.2090 / 128.5420 | 0.0190 | 121.2280 / 128.5600 | 231.0737 | 5.9030 |
| cl-ppcre | SBCL | 851069 | 168.4610 / 175.5607 | 10.2154 | 178.5473 / 185.5413 | 21.1067 | 0.0724 |
| cl-ppcre | EGCL | 3107608 | 157.7370 / 164.9460 | 0.1080 | 157.8600 / 165.0560 | 251.1944 | 2.4010 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 0.9219 [0.9020, 0.9692] pass
tiny total: 0.9236 [0.9120, 0.9672] pass
medium load: 3.0365 [2.8168, 3.6264] regression
medium total: 3.0249 [2.8052, 3.6106] regression
large load: 5.8552 [4.3794, 6.0444] regression
large total: 5.8523 [4.3782, 6.0415] regression
cl-ppcre load: 0.9338 [0.9234, 0.9408] pass
cl-ppcre total: 0.8814 [0.8713, 0.8870] pass
```

## Where the remaining LOAD time goes (eg2-341t)

[Raw diagnostic samples](rwf-341t.csv) compare an uninstrumented
optimized release at d401f1b0 and a disposable build of the same source
with exclusive wall timers. Each runs its own source-free artifacts,
with the fixtures, result checks and warm-page conditions above. Each
sample starts a new process. This experiment measures probe overhead
and phase costs separately from the SBCL gate.

| Workload | Control LOAD (ms) | Instrumented LOAD (ms) | Paired probe/control ratio [95% interval] |
|---|---:|---:|---:|
| tiny | 0.526 | 0.541 | 1.019 [0.990, 1.046] |
| medium | 4.619 | 5.135 | 1.107 [1.074, 1.122] |
| large | 116.448 | 133.277 | 1.150 [1.140, 1.154] |
| cl-ppcre | 138.610 | 143.335 | 1.031 [1.026, 1.035] |

Medians over 21 pairs per workload on CPU 3. Intervals are bootstrap
percentiles of the paired median with 10,000 resamples and seed 2026.
Probe overhead includes any change in code generation from the markers.
Do not scale individual phases by the aggregate ratio.

| Exclusive time (ms) | Tiny | Medium | Large | CL-PPCRE |
|---|---:|---:|---:|---:|
| File read and checksum | 0.008 | 0.083 | 2.378 | 2.536 |
| Native object verification | 0.011 | 0.335 | 4.537 | 6.368 |
| Decode and pattern match | 0.054 | 0.328 | 6.671 | 10.380 |
| Other preflight | 0.102 | 0.356 | 8.782 | 13.124 |
| Symbol resolution | 0.011 | 0.486 | 13.494 | 3.824 |
| Other literal reconstruction | 0.038 | 0.364 | 10.383 | 4.234 |
| Link resolution | 0.008 | 0.066 | 1.771 | 1.966 |
| Worker input | 0.057 | 0.380 | 8.249 | 41.463 |
| Code installation | 0.041 | 1.822 | 55.283 | 17.773 |
| Core retention | 0.002 | 0.114 | 2.846 | 0.581 |
| Publication | 0.009 | 0.374 | 10.962 | 0.970 |
| Remaining actions | 0.063 | 0.262 | 6.600 | 35.905 |
| Seed emission | 0.000 | 0.000 | 0.000 | 1.215 |
| Other native time | 0.004 | 0.020 | 0.726 | 0.218 |

The timer begins after opening the file and recognizing its first byte.
Pathname handling, open, close and the surrounding LOAD calls contribute
to elapsed time outside these rows. Each cell is a median of per-sample
sums, so columns need not sum to the median elapsed time. Missing phase
fields in probe rows indicate no calls. Controls have no phase counters.

Native object verification includes the runtime preflight call. Other
preflight includes section bookkeeping, Core checks, binding checksums
and link validation. Symbol resolution covers TARGET-SYMBOL for literal
symbols. Keyword handling stays in literal reconstruction. Worker input
measures LIVE-HELPER-POOLS. Publication starts after evaluating the body
argument, excluding code installation. The remaining actions include
dispatch and initialization effects. No slow polls or garbage collections were
recorded inside these native loads.

Code installation dominates both generated workloads that missed the
gate. At 4,096 functions it took 55.283 ms, versus the complete SBCL LOAD
median of 18.897 ms in the preceding warm release comparison. Even the
unmodified 116.448 ms LOAD would need to shed about 98 ms to match
that median. Target installation first (eg2-0a80), then address the
remaining preflight and symbol costs together. A faster installer alone
is unlikely to close the gap.

For N generated definitions each probe published N functions, verified,
installed and retained N+1 bodies and performed 4N+5 literal symbol
lookups. CL-PPCRE instead spent the most time preparing worker inputs
and running the remaining actions. Its 17 files accounted for 762
preflight calls, 836 installation calls and three EMIT-SEED calls.

Control SHA-256 `cd3fd93e0839b216833b76ab6470de9d00021866a6655030bd72f1fe73e03291`.
Probe SHA-256 `dd050e2817c3c026546dc8390ab6e09501c0382d372e6a407c6ddda403b6b0ad`.

To repeat on Linux x86-64 with a disk-backed TMPDIR and PPCRE pointing
to the pinned sources, run from a clean checkout at the report revision.

```sh
make release
mkdir -p build
lab=$(mktemp -d "$PWD/build/native.XXXXXXXX")
git archive HEAD | tar -x -C "$lab"
python3 bench/fasl/instrument.py "$lab" --native
make -C "$lab" release
taskset -c 3 python3 bench/fasl/native_phases.py target/release/egcl \
    "$lab/target/release/egcl" --ppcre "$PPCRE" --samples 21 > phases.csv
```

## Packed live counters (eg2-0a80)

The Linux x86-64 helper window can reuse the remaining space in a
previous writable counter page for a new body. Each body still gets its
own text pages and becomes executable before publication. This permits
adjacent executable mappings to coalesce.

A diagnostic default-build run counted lines in /proc/PID/maps just
before LOAD and after the correct first result and traversal. For
4,096 functions the increase fell from 8,198 mappings to 128. The
change in VmRSS fell from 44,392 KiB to 28,156 KiB in that run.
There were no writable executable mappings at either observation.
Separate whole-process strace -c runs counted 8,981 mprotect calls
in each case. These single-run observations are outside the timing
samples.

[Default build pairs](rwf-0a80-direct.csv) and
[optimized release pairs](rwf-0a80-pairs.csv) compare 86c365f1 with
this change over 21 randomized pairs per fixture on CPU 3. The
release control is the same executable measured for eg2-341t.
Times are medians in milliseconds. Ratios are paired medians with
95% bootstrap intervals (10,000 resamples, seed 2026).

| Default build | LOAD | Ratio | Through first result | Ratio |
|---|---:|---:|---:|---:|
| 128 | 5.111 → 4.476 | 0.885 [0.863, 0.893] | 5.123 → 4.489 | 0.885 [0.863, 0.893] |
| 4096 | 130.929 → 110.012 | 0.842 [0.834, 0.849] | 130.949 → 110.033 | 0.842 [0.834, 0.849] |

| Optimized release | LOAD | Ratio | Through first result | Ratio |
|---|---:|---:|---:|---:|
| 1 | 0.539 → 0.525 | 0.959 [0.947, 0.977] | 0.549 → 0.534 | 0.960 [0.948, 0.975] |
| 128 | 4.653 → 3.959 | 0.860 [0.837, 0.865] | 4.665 → 3.969 | 0.860 [0.838, 0.866] |
| 4096 | 118.666 → 97.454 | 0.826 [0.820, 0.830] | 118.684 → 97.472 | 0.826 [0.820, 0.831] |
| cl-ppcre | 141.879 → 138.789 | 0.969 [0.964, 0.979] | 141.993 → 138.903 | 0.969 [0.964, 0.979] |

Release SHA-256 `46cb477b70a3e863f298b89f58f8ca2f64183e8f0e6750308590c1eab4d973d0`.
Default SHA-256 `7d1ac71a6c8be45f6fed7ef58077af3d6375f2723607151532b8a73134d20bb0`.

## Packed live counters against SBCL, optimized release

[Raw samples](rwf-0a80-rel-gate.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1303 | 0.6001 / 0.6684 | 0.0079 | 0.6095 / 0.6762 | 18.4470 | 0.0126 |
| tiny | EGCL | 2132 | 0.5270 / 0.5640 | 0.0090 | 0.5360 / 0.5730 | 231.2152 | 1.4700 |
| medium | SBCL | 38784 | 1.1884 / 1.2506 | 0.0098 | 1.1963 / 1.2604 | 19.2937 | 0.0164 |
| medium | EGCL | 103626 | 3.9890 / 4.1220 | 0.0100 | 3.9990 / 4.1320 | 230.5878 | 1.4760 |
| large | SBCL | 1243902 | 19.1248 / 19.3368 | 0.0129 | 19.1412 / 19.3521 | 18.5255 | 0.3210 |
| large | EGCL | 3302819 | 97.4720 / 99.5090 | 0.0190 | 97.4910 / 99.5290 | 231.8236 | 5.9350 |
| cl-ppcre | SBCL | 851069 | 161.6189 / 164.0661 | 10.3016 | 171.9102 / 174.6042 | 19.9213 | 0.0737 |
| cl-ppcre | EGCL | 3107608 | 136.4300 / 138.4930 | 0.1170 | 136.5430 / 138.6080 | 252.6226 | 2.3910 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 0.8657 [0.8332, 0.8890] pass
tiny total: 0.8697 [0.8381, 0.8941] pass
medium load: 3.3477 [3.3197, 3.3747] regression
medium total: 3.3289 [3.3079, 3.3599] regression
large load: 5.0870 [5.0617, 5.1197] regression
large total: 5.0853 [5.0597, 5.1173] regression
cl-ppcre load: 0.8456 [0.8407, 0.8469] pass
cl-ppcre total: 0.7953 [0.7906, 0.7961] pass
```

## Packed live counters against SBCL, default build

[Raw samples](rwf-0a80-default-gate.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1303 | 0.6595 / 0.7148 | 0.0098 | 0.6696 / 0.7247 | 19.4349 | 0.0138 |
| tiny | EGCL | 2132 | 0.5990 / 0.6720 | 0.0100 | 0.6090 / 0.6830 | 242.5530 | 1.8830 |
| medium | SBCL | 38784 | 1.2354 / 1.3128 | 0.0105 | 1.2464 / 1.3246 | 19.3608 | 0.0182 |
| medium | EGCL | 103626 | 4.5380 / 4.6480 | 0.0120 | 4.5510 / 4.6600 | 242.0880 | 1.9680 |
| large | SBCL | 1243902 | 19.4121 / 19.6588 | 0.0171 | 19.4311 / 19.6789 | 19.9152 | 0.3433 |
| large | EGCL | 3302819 | 112.2970 / 133.1740 | 0.0220 | 112.3200 / 133.2000 | 243.4106 | 7.2780 |
| cl-ppcre | SBCL | 851069 | 164.8694 / 197.4871 | 10.7069 | 175.5764 / 210.9062 | 21.0680 | 0.0819 |
| cl-ppcre | EGCL | 3107608 | 169.2180 / 214.1470 | 0.1490 | 169.3580 / 214.3090 | 271.1759 | 3.0120 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 0.9259 [0.8958, 0.9367] pass
tiny total: 0.9266 [0.8983, 0.9386] pass
medium load: 3.6926 [3.6030, 3.7447] regression
medium total: 3.6727 [3.5799, 3.7231] regression
large load: 5.7697 [5.7574, 5.7777] regression
large total: 5.7653 [5.7533, 5.7740] regression
cl-ppcre load: 1.0245 [1.0117, 1.0354] regression
cl-ppcre total: 0.9629 [0.9513, 0.9735] pass
```

## Packed live counters with nonresident files on the shared host (diagnostic only)

[Raw samples](rwf-0a80-cold.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1303 | 0.6827 / 0.7575 | 0.0074 | 0.6901 / 0.7652 | 18.3309 | 0.0130 |
| tiny | EGCL | 2132 | 0.6490 / 0.7430 | 0.0100 | 0.6580 / 0.7520 | 233.7840 | 1.6320 |
| medium | SBCL | 38784 | 2.4041 / 2.8337 | 0.0084 | 2.4131 / 2.8427 | 18.5039 | 0.0165 |
| medium | EGCL | 103626 | 5.2970 / 14.2330 | 0.0100 | 5.3070 / 14.2430 | 232.8435 | 1.7120 |
| large | SBCL | 1243902 | 20.7939 / 29.4362 | 0.0135 | 20.8069 / 29.4463 | 18.6525 | 0.3047 |
| large | EGCL | 3302819 | 101.6940 / 109.3060 | 0.0190 | 101.7120 / 109.3250 | 232.9013 | 5.9610 |
| cl-ppcre | SBCL | 851069 | 170.4552 / 178.7305 | 10.3496 | 180.7130 / 189.0661 | 20.0979 | 0.0733 |
| cl-ppcre | EGCL | 3107608 | 158.5190 / 165.8440 | 0.1060 | 158.6310 / 165.9580 | 253.4368 | 2.4220 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 0.9851 [0.9524, 1.0059] inconclusive
tiny total: 0.9891 [0.9555, 1.0096] inconclusive
medium load: 2.3255 [2.0629, 3.3061] regression
medium total: 2.3217 [2.0604, 3.2985] regression
large load: 4.8994 [4.7493, 5.0668] regression
large total: 4.8973 [4.7467, 5.0641] regression
cl-ppcre load: 0.9144 [0.9016, 0.9504] pass
cl-ppcre total: 0.8633 [0.8518, 0.8963] pass
```

## Resident dictionary symbols (eg2-jqj4)

After preflight an ordinary symbol descriptor can keep the symbol
itself and check its current home against the package registered for the
original name. With N generated definitions, the loader encounters 4N+5
ordinary symbol references. Each function repeats NIL and %ADD-ERROR
and the last action repeats its name. The native phase timer includes
both the identity checks and their fallbacks.

[Default build pairs](rwf-jqj4-direct.csv) and
[optimized release pairs](rwf-jqj4-pairs.csv) compare 3341ef54 with
this change over 21 and 31 randomized pairs per fixture respectively
on CPU 3. Times are medians in milliseconds. Ratios are paired medians
with 95% bootstrap intervals (10,000 resamples, seed 2026).

| Default build | LOAD | Ratio | Through first result | Ratio |
|---|---:|---:|---:|---:|
| 128 | 4.531 → 4.473 | 0.986 [0.982, 1.000] | 4.543 → 4.485 | 0.986 [0.980, 1.000] |
| 4096 | 109.165 → 108.584 | 0.991 [0.988, 0.997] | 109.186 → 108.607 | 0.991 [0.988, 0.997] |

| Optimized release | LOAD | Ratio | Through first result | Ratio |
|---|---:|---:|---:|---:|
| 1 | 0.503 → 0.501 | 0.974 [0.960, 1.024] | 0.511 → 0.510 | 0.973 [0.961, 1.024] |
| 128 | 3.999 → 3.952 | 0.986 [0.966, 1.001] | 4.015 → 3.961 | 0.986 [0.966, 1.001] |
| 4096 | 97.340 → 95.713 | 0.982 [0.975, 0.987] | 97.358 → 95.731 | 0.982 [0.975, 0.987] |
| cl-ppcre | 135.614 → 135.169 | 0.997 [0.996, 1.002] | 135.740 → 135.278 | 0.997 [0.996, 1.002] |

Release SHA-256 `a02fa125c20d113244212fb215ff6ed8174eebe8ae1f467926aacfa1f2d22c9d`.
Default SHA-256 `caef6b7af891e3a5f67fac3d48846b19db93d0446ed72e115fd8d12de8dc2599`.

## Resident dictionary symbols against SBCL, optimized release

[Raw samples](rwf-jqj4-rel-gate.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1303 | 0.6284 / 0.6750 | 0.0095 | 0.6386 / 0.6854 | 19.3270 | 0.0125 |
| tiny | EGCL | 2132 | 0.4970 / 0.5570 | 0.0090 | 0.5060 / 0.5660 | 229.3939 | 1.4460 |
| medium | SBCL | 38784 | 1.1948 / 1.2442 | 0.0098 | 1.2050 / 1.2535 | 19.3172 | 0.0161 |
| medium | EGCL | 103626 | 3.9410 / 4.1440 | 0.0100 | 3.9510 / 4.1550 | 229.8501 | 1.5500 |
| large | SBCL | 1243902 | 19.0099 / 19.2993 | 0.0146 | 19.0258 / 19.3138 | 19.4321 | 0.3018 |
| large | EGCL | 3302819 | 95.7180 / 96.3030 | 0.0180 | 95.7370 / 96.3210 | 229.8379 | 5.8500 |
| cl-ppcre | SBCL | 851069 | 161.0585 / 162.2203 | 10.2327 | 171.3121 / 172.6114 | 20.7763 | 0.0729 |
| cl-ppcre | EGCL | 3107608 | 136.1340 / 137.6540 | 0.1090 | 136.2430 / 137.8070 | 251.4865 | 2.3450 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 0.7972 [0.7723, 0.8335] pass
tiny total: 0.7993 [0.7741, 0.8336] pass
medium load: 3.3235 [3.2782, 3.4077] regression
medium total: 3.3032 [3.2601, 3.3831] regression
large load: 5.0238 [4.9605, 5.0556] regression
large total: 5.0207 [4.9579, 5.0522] regression
cl-ppcre load: 0.8467 [0.8406, 0.8497] pass
cl-ppcre total: 0.7966 [0.7907, 0.7993] pass
```

## Resident dictionary symbols against SBCL, default build

[Raw samples](rwf-jqj4-default-gate.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1303 | 0.6421 / 0.7343 | 0.0098 | 0.6509 / 0.7449 | 19.3893 | 0.0134 |
| tiny | EGCL | 2132 | 0.6070 / 0.6980 | 0.0110 | 0.6180 / 0.7100 | 242.0730 | 1.8440 |
| medium | SBCL | 38784 | 1.2485 / 1.3147 | 0.0107 | 1.2591 / 1.3269 | 19.7272 | 0.0181 |
| medium | EGCL | 103626 | 4.5800 / 4.7840 | 0.0130 | 4.5930 / 4.7980 | 243.8236 | 1.9720 |
| large | SBCL | 1243902 | 19.2288 / 19.4211 | 0.0167 | 19.2447 / 19.4393 | 19.6143 | 0.3404 |
| large | EGCL | 3302819 | 109.8500 / 113.0050 | 0.0240 | 109.8760 / 113.0310 | 242.2612 | 6.9820 |
| cl-ppcre | SBCL | 851069 | 162.1534 / 163.4715 | 10.4221 | 172.4057 / 173.8619 | 21.0541 | 0.0758 |
| cl-ppcre | EGCL | 3107608 | 165.8550 / 168.0510 | 0.1440 | 165.9990 / 168.2020 | 269.7072 | 2.8990 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 0.9345 [0.9240, 0.9973] pass
tiny total: 0.9358 [0.9270, 0.9999] pass
medium load: 3.6616 [3.6107, 3.7796] regression
medium total: 3.6424 [3.5874, 3.7567] regression
large load: 5.6971 [5.6587, 5.7448] regression
large total: 5.6940 [5.6549, 5.7416] regression
cl-ppcre load: 1.0219 [1.0183, 1.0239] regression
cl-ppcre total: 0.9612 [0.9578, 0.9624] pass
```

## Resident dictionary symbols with nonresident files on the shared host (diagnostic only)

[Raw samples](rwf-jqj4-cold.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1303 | 0.6522 / 0.7380 | 0.0099 | 0.6627 / 0.7485 | 19.5177 | 0.0129 |
| tiny | EGCL | 2132 | 0.6110 / 0.7070 | 0.0100 | 0.6200 / 0.7180 | 231.3393 | 1.5960 |
| medium | SBCL | 38784 | 2.5553 / 2.9288 | 0.0102 | 2.5663 / 2.9387 | 19.6212 | 0.0164 |
| medium | EGCL | 103626 | 5.2040 / 14.2340 | 0.0100 | 5.2140 / 14.2450 | 232.0515 | 1.7020 |
| large | SBCL | 1243902 | 20.3855 / 29.5961 | 0.0146 | 20.3973 / 29.6101 | 19.5610 | 0.3069 |
| large | EGCL | 3302819 | 98.5600 / 105.9790 | 0.0190 | 98.5790 / 105.9970 | 231.0690 | 5.8970 |
| cl-ppcre | SBCL | 851069 | 170.8876 / 179.9678 | 10.1790 | 181.1848 / 190.1232 | 21.0221 | 0.0731 |
| cl-ppcre | EGCL | 3107608 | 155.5320 / 163.0540 | 0.1060 | 155.6360 / 163.8030 | 251.9825 | 2.3690 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 0.9312 [0.9138, 0.9728] pass
tiny total: 0.9313 [0.9145, 0.9735] pass
medium load: 2.6868 [2.0256, 4.8057] regression
medium total: 2.6755 [2.0218, 4.7929] regression
large load: 4.9010 [4.7374, 4.9695] regression
large total: 4.8988 [4.7352, 4.9669] regression
cl-ppcre load: 0.9053 [0.8935, 0.9302] pass
cl-ppcre total: 0.8572 [0.8448, 0.8774] pass
```

## Batched helper text (eg2-mbs8)

The Linux x86-64 helper window packs subsequent equal-size bodies
into the unused space on a new text page before the RX transition.
Each action verifies its own relocated bytes and publishes only its
own callable. See [native installation](../../docs/developer/fasl.md).

In a separate default-build run of the 4,096-function workload, the
increase in minor faults from READY through traversal fell from 7,040
to 3,339. Resident growth fell from 28,160 to 13,356 KiB. Each run
added 128 mappings, with no major faults and no writable executable
mappings at either observation. These counts come from /proc/PID/stat,
status and maps. Whole-process strace -c -e mprotect runs counted
8,981 protection calls before the change and 1,557 after. Timing
samples exclude all tracing.

[Default build pairs](rwf-mbs8-direct.csv) and
[optimized release pairs](rwf-mbs8-pairs.csv) compare 62335d73 with
this change over 21 randomized pairs per fixture on CPU 3.
Times are medians in milliseconds. Ratios are paired medians with
95% bootstrap intervals (10,000 resamples, seed 2026).

| Default build | LOAD | Ratio | Through first result | Ratio |
|---|---:|---:|---:|---:|
| 128 | 4.630 → 3.947 | 0.845 [0.838, 0.864] | 4.643 → 3.961 | 0.846 [0.838, 0.864] |
| 4096 | 115.833 → 89.273 | 0.766 [0.748, 0.782] | 115.856 → 89.309 | 0.766 [0.748, 0.782] |

| Optimized release | LOAD | Ratio | Through first result | Ratio |
|---|---:|---:|---:|---:|
| 1 | 0.482 → 0.483 | 0.981 [0.970, 1.015] | 0.491 → 0.492 | 0.982 [0.969, 1.016] |
| 128 | 3.844 → 3.169 | 0.823 [0.811, 0.826] | 3.853 → 3.178 | 0.823 [0.812, 0.827] |
| 4096 | 95.565 → 72.727 | 0.759 [0.757, 0.761] | 95.584 → 72.746 | 0.759 [0.757, 0.761] |
| cl-ppcre | 133.530 → 133.182 | 1.000 [0.987, 1.006] | 133.637 → 133.291 | 1.000 [0.987, 1.006] |

Using the warm SBCL release comparison below as the reference,
this recovers about 25% of the prior 128-definition LOAD gap and
30% of the 4,096-definition gap. The remaining median differences in
the separate warm comparison are 1.95 and 53.69 ms. Only tiny and
CL-PPCRE pass for both LOAD and total in the optimized release.
The shared host cannot establish cold-file parity.

Release SHA-256 `4ade3b40682767edc447e2c2241bb6b67668917a011d4d1c948bfc25f0767a3b`.
Default SHA-256 `8ba2dde6148ab9de1731ec5890e67406ec18e87ca3f6cd29ce9585f66f7b4de6`.

## Batched helper text against SBCL, optimized release

[Raw samples](rwf-mbs8-rel-gate.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1303 | 0.5989 / 0.6388 | 0.0091 | 0.6079 / 0.6487 | 19.1187 | 0.0124 |
| tiny | EGCL | 2132 | 0.4990 / 0.5920 | 0.0090 | 0.5070 / 0.6010 | 229.3386 | 1.4000 |
| medium | SBCL | 38784 | 1.1827 / 1.2379 | 0.0095 | 1.1915 / 1.2471 | 19.3269 | 0.0161 |
| medium | EGCL | 103626 | 3.1350 / 3.3780 | 0.0090 | 3.1440 / 3.3880 | 228.8816 | 1.4480 |
| large | SBCL | 1243902 | 18.9325 / 19.2023 | 0.0136 | 18.9460 / 19.2204 | 19.3140 | 0.2813 |
| large | EGCL | 3302819 | 72.6250 / 73.5840 | 0.0170 | 72.6430 / 73.6030 | 228.4103 | 5.3240 |
| cl-ppcre | SBCL | 851069 | 160.1343 / 162.2688 | 10.1767 | 170.4344 / 172.5313 | 20.8343 | 0.0703 |
| cl-ppcre | EGCL | 3107608 | 134.0490 / 135.5700 | 0.1100 | 134.1580 / 135.6780 | 249.8612 | 2.3280 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 0.8298 [0.8030, 0.8999] pass
tiny total: 0.8319 [0.8032, 0.9013] pass
medium load: 2.6928 [2.6368, 2.7288] regression
medium total: 2.6787 [2.6227, 2.7167] regression
large load: 3.8336 [3.8104, 3.8440] regression
large total: 3.8317 [3.8086, 3.8421] regression
cl-ppcre load: 0.8328 [0.8278, 0.8374] pass
cl-ppcre total: 0.7833 [0.7790, 0.7884] pass
```

## Batched helper text against SBCL, default build

[Raw samples](rwf-mbs8-default-gate.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1303 | 0.6671 / 0.7090 | 0.0077 | 0.6753 / 0.7205 | 19.0137 | 0.0132 |
| tiny | EGCL | 2132 | 0.6400 / 0.6630 | 0.0110 | 0.6500 / 0.6740 | 242.1629 | 1.9140 |
| medium | SBCL | 38784 | 1.2543 / 1.3269 | 0.0081 | 1.2622 / 1.3355 | 18.8486 | 0.0174 |
| medium | EGCL | 103626 | 3.8550 / 3.9820 | 0.0130 | 3.8680 / 3.9960 | 241.9989 | 2.0120 |
| large | SBCL | 1243902 | 19.5795 / 19.9081 | 0.0168 | 19.5978 / 19.9238 | 19.8289 | 0.3626 |
| large | EGCL | 3302819 | 87.5820 / 90.7720 | 0.0220 | 87.6060 / 90.7940 | 244.2978 | 7.0040 |
| cl-ppcre | SBCL | 851069 | 168.6757 / 233.1046 | 11.0177 | 179.9037 / 245.3806 | 21.5489 | 0.0832 |
| cl-ppcre | EGCL | 3107608 | 169.5010 / 352.2990 | 0.1500 | 169.6500 / 352.4520 | 271.8138 | 2.9800 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 0.9661 [0.9307, 0.9980] pass
tiny total: 0.9659 [0.9318, 1.0043] inconclusive
medium load: 3.0569 [3.0222, 3.1275] regression
medium total: 3.0444 [3.0125, 3.1187] regression
large load: 4.4773 [4.4417, 4.5203] regression
large total: 4.4750 [4.4388, 4.5170] regression
cl-ppcre load: 1.0049 [0.9972, 1.0277] inconclusive
cl-ppcre total: 0.9438 [0.9361, 0.9649] pass
```

## Batched helper text with nonresident files on the shared host (diagnostic only)

[Raw samples](rwf-mbs8-cold.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1303 | 0.6536 / 0.7127 | 0.0097 | 0.6634 / 0.7233 | 19.3878 | 0.0126 |
| tiny | EGCL | 2132 | 0.6130 / 0.6780 | 0.0090 | 0.6230 / 0.6870 | 229.9627 | 1.4570 |
| medium | SBCL | 38784 | 2.2358 / 2.9712 | 0.0103 | 2.2440 / 2.9822 | 19.4123 | 0.0162 |
| medium | EGCL | 103626 | 4.5350 / 13.3180 | 0.0100 | 4.5450 / 13.3280 | 230.4726 | 1.5530 |
| large | SBCL | 1243902 | 20.4646 / 29.5123 | 0.0142 | 20.4765 / 29.5265 | 19.6366 | 0.2912 |
| large | EGCL | 3302819 | 75.7470 / 84.3860 | 0.0180 | 75.7640 / 84.4060 | 230.7860 | 5.4120 |
| cl-ppcre | SBCL | 851069 | 169.6435 / 178.6747 | 10.1857 | 179.8718 / 188.6621 | 20.9965 | 0.0689 |
| cl-ppcre | EGCL | 3107608 | 155.4460 / 163.9180 | 0.1070 | 155.5540 / 164.0190 | 251.3382 | 2.3370 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 0.9513 [0.9231, 0.9699] pass
tiny total: 0.9525 [0.9246, 0.9712] pass
medium load: 2.8242 [2.2306, 4.8576] regression
medium total: 2.8105 [2.2227, 4.8467] regression
large load: 3.7027 [3.6357, 3.7379] regression
large total: 3.7014 [3.6336, 3.7359] regression
cl-ppcre load: 0.9026 [0.8997, 0.9309] pass
cl-ppcre total: 0.8554 [0.8480, 0.8818] pass
```

## After batching, exclusive native LOAD times (eg2-mbs8)

[Raw diagnostic samples](rwf-mbs8-phases.csv) use the eg2-341t protocol
above with this optimized release and a new instrumented build. Each
row summarizes 21 pairs on CPU 3. Report the probe overhead separately
because timer costs differ by phase.

| Workload | Control LOAD (ms) | Instrumented LOAD (ms) | Paired probe/control ratio [95% interval] |
|---|---:|---:|---:|
| tiny | 0.514 | 0.531 | 1.054 [1.022, 1.072] |
| medium | 3.178 | 3.757 | 1.173 [1.155, 1.191] |
| large | 73.193 | 89.735 | 1.221 [1.210, 1.238] |
| cl-ppcre | 133.850 | 138.785 | 1.037 [1.033, 1.044] |

| Exclusive time (ms) | Tiny | Medium | Large | CL-PPCRE |
|---|---:|---:|---:|---:|
| File read and checksum | 0.008 | 0.083 | 2.362 | 2.523 |
| Native object verification | 0.011 | 0.336 | 4.600 | 6.337 |
| Decode and pattern match | 0.054 | 0.325 | 6.836 | 10.302 |
| Other preflight | 0.103 | 0.359 | 8.813 | 13.070 |
| Symbol resolution | 0.011 | 0.428 | 11.755 | 3.709 |
| Other literal reconstruction | 0.038 | 0.366 | 10.227 | 4.330 |
| Link resolution | 0.008 | 0.060 | 1.640 | 1.875 |
| Worker input | 0.061 | 0.396 | 7.312 | 41.472 |
| Code installation | 0.035 | 0.504 | 16.865 | 13.748 |
| Core retention | 0.002 | 0.116 | 2.278 | 0.549 |
| Publication | 0.009 | 0.359 | 10.182 | 0.938 |
| Remaining actions | 0.063 | 0.253 | 5.844 | 35.649 |
| Seed emission | 0.000 | 0.000 | 0.000 | 1.188 |
| Other native time | 0.004 | 0.018 | 0.563 | 0.210 |

The large probe still verified and installed 4,097 bodies and published
4,096 functions. Installation now accounts for 16.865 ms of its
89.735 ms median LOAD. Symbol resolution and the rest of literal
reconstruction together cost about 22 ms. Preflight and publication
also remain material. No one of these phases accounts for the entire
53.69 ms uninstrumented gap to SBCL.

Probe SHA-256 `f2aad845ae8458481b2a4959c5f851b3c691e8c7350d57482ae44ce712102f2d`.

## Reusing the literal layout (eg2-2ogs)

A matched FASL action now uses four lists of node positions built
during preflight. The lists select symbol descriptors in resolution
order, octets, vector shells with their edges and pairs. This avoids
classifying the full graph twice per action. See [the FASL format](../../docs/developer/fasl.md).

[Default build pairs](rwf-2ogs-direct.csv) and
[optimized release pairs](rwf-2ogs-pairs.csv) compare 0ca6347f with
this change over 21 randomized pairs per fixture on CPU 3.
Default tiny and CL-PPCRE pairs ran separately from the other two.
Times are medians in milliseconds. Ratios are paired medians with
95% bootstrap intervals (10,000 resamples, seed 2026).

| Default build | LOAD | Ratio | Through first result | Ratio |
|---|---:|---:|---:|---:|
| 1 | 0.653 → 0.599 | 0.908 [0.897, 0.951] | 0.664 → 0.609 | 0.910 [0.896, 0.950] |
| 128 | 3.950 → 3.948 | 0.989 [0.967, 1.019] | 3.965 → 3.961 | 0.989 [0.966, 1.019] |
| 4096 | 87.392 → 84.625 | 0.961 [0.956, 0.969] | 87.415 → 84.647 | 0.961 [0.956, 0.969] |
| cl-ppcre | 167.952 → 168.020 | 0.995 [0.989, 1.004] | 168.092 → 168.165 | 0.995 [0.989, 1.004] |

| Optimized release | LOAD | Ratio | Through first result | Ratio |
|---|---:|---:|---:|---:|
| 1 | 0.481 → 0.495 | 1.012 [0.968, 1.041] | 0.489 → 0.504 | 1.010 [0.967, 1.040] |
| 128 | 3.145 → 3.164 | 1.008 [0.980, 1.022] | 3.154 → 3.173 | 1.008 [0.980, 1.022] |
| 4096 | 72.196 → 70.771 | 0.979 [0.975, 0.982] | 72.214 → 70.789 | 0.979 [0.975, 0.982] |
| cl-ppcre | 133.070 → 133.944 | 1.009 [0.994, 1.015] | 133.177 → 134.046 | 1.009 [0.994, 1.015] |

The large LOAD change recovers about 2.7% of the release gap measured
against the warm SBCL reference below. The three other release
comparisons with the prior build are inconclusive. Default CL-PPCRE
LOAD trails SBCL, with no clear change against the prior default
build. Only tiny and CL-PPCRE pass both warm release measures. The
remaining release LOAD gaps are 1.87 ms for medium and 52.31 ms for
large. Cold results on the shared host are diagnostic only.

Release control SHA-256 `be548e426a37a705ebc26c06398e95974f679f0323795f89e20145bcecd9b14d`.
Release SHA-256 `ba6732301c714470260fced33f70de47ff7abdd9fb58ebf675b1a4622ab989c3`.
Default SHA-256 `fd281d39e43a3b5f01efc08d41043deb63ab10a6a718f913bdb9f7c2a0faec35`.

## Shared literal layouts against SBCL, optimized release

[Raw samples](rwf-2ogs-rel-gate.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1303 | 0.5908 / 0.6319 | 0.0058 | 0.5966 / 0.6376 | 18.7330 | 0.0125 |
| tiny | EGCL | 2132 | 0.5030 / 0.5380 | 0.0080 | 0.5120 / 0.5460 | 227.2986 | 1.3030 |
| medium | SBCL | 38784 | 1.1769 / 1.2166 | 0.0063 | 1.1836 / 1.2229 | 18.7931 | 0.0162 |
| medium | EGCL | 103626 | 3.0460 / 3.1730 | 0.0090 | 3.0550 / 3.1820 | 226.5596 | 1.3900 |
| large | SBCL | 1243902 | 18.7674 / 19.1351 | 0.0098 | 18.7789 / 19.1445 | 18.9335 | 0.2483 |
| large | EGCL | 3302819 | 71.0790 / 72.1360 | 0.0180 | 71.0980 / 72.1540 | 227.1589 | 5.4030 |
| cl-ppcre | SBCL | 851069 | 159.7058 / 161.1004 | 10.1161 | 169.8514 / 171.3537 | 20.3245 | 0.0693 |
| cl-ppcre | EGCL | 3107608 | 133.5970 / 134.6850 | 0.1080 | 133.7080 / 134.7940 | 247.7883 | 2.2430 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 0.8548 [0.8327, 0.8783] pass
tiny total: 0.8599 [0.8384, 0.8843] pass
medium load: 2.5844 [2.5596, 2.6520] regression
medium total: 2.5776 [2.5531, 2.6452] regression
large load: 3.7562 [3.7424, 3.7863] regression
large total: 3.7552 [3.7412, 3.7850] regression
cl-ppcre load: 0.8352 [0.8324, 0.8374] pass
cl-ppcre total: 0.7855 [0.7820, 0.7883] pass
```

## Shared literal layouts against SBCL, default build

[Raw samples](rwf-2ogs-default-gate.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1303 | 0.7169 / 0.8481 | 0.0102 | 0.7274 / 0.8583 | 20.2104 | 0.0135 |
| tiny | EGCL | 2132 | 0.6470 / 3.9020 | 0.0110 | 0.6590 / 3.9150 | 242.0731 | 1.9640 |
| medium | SBCL | 38784 | 1.2845 / 1.3227 | 0.0108 | 1.2945 / 1.3342 | 19.8544 | 0.0173 |
| medium | EGCL | 103626 | 3.8980 / 4.1320 | 0.0130 | 3.9100 / 4.1460 | 242.8301 | 1.9730 |
| large | SBCL | 1243902 | 19.4348 / 19.7676 | 0.0155 | 19.4525 / 19.7831 | 18.8477 | 0.3553 |
| large | EGCL | 3302819 | 84.4990 / 86.1250 | 0.0220 | 84.5210 / 86.1460 | 240.0562 | 6.9630 |
| cl-ppcre | SBCL | 851069 | 162.1079 / 164.0991 | 10.4125 | 172.5467 / 174.9741 | 20.8908 | 0.0770 |
| cl-ppcre | EGCL | 3107608 | 165.3290 / 167.0880 | 0.1450 | 165.4670 / 167.2340 | 266.9230 | 2.9170 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 0.9142 [0.8943, 0.9420] pass
tiny total: 0.9171 [0.8973, 0.9455] pass
medium load: 3.0737 [3.0018, 3.1266] regression
medium total: 3.0574 [2.9854, 3.1096] regression
large load: 4.3411 [4.3276, 4.3855] regression
large total: 4.3384 [4.3255, 4.3830] regression
cl-ppcre load: 1.0182 [1.0104, 1.0216] regression
cl-ppcre total: 0.9564 [0.9505, 0.9598] pass
```

## Shared literal layouts against SBCL, nonresident files on the shared host (diagnostic only)

[Raw samples](rwf-2ogs-cold.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1303 | 0.6254 / 0.6598 | 0.0060 | 0.6317 / 0.6657 | 18.8843 | 0.0127 |
| tiny | EGCL | 2132 | 0.5870 / 0.6340 | 0.0090 | 0.5960 / 0.6420 | 227.9484 | 1.5270 |
| medium | SBCL | 38784 | 2.4293 / 2.6238 | 0.0064 | 2.4368 / 2.6308 | 18.9902 | 0.0162 |
| medium | EGCL | 103626 | 4.4800 / 13.2220 | 0.0090 | 4.4890 / 13.2300 | 228.3242 | 1.6020 |
| large | SBCL | 1243902 | 20.0110 / 29.2573 | 0.0102 | 20.0224 / 29.2668 | 19.1374 | 0.2782 |
| large | EGCL | 3302819 | 74.0010 / 82.0970 | 0.0180 | 74.0180 / 82.1150 | 228.2281 | 5.4080 |
| cl-ppcre | SBCL | 851069 | 168.9061 / 178.8538 | 10.2990 | 179.4942 / 189.6687 | 20.6433 | 0.0745 |
| cl-ppcre | EGCL | 3107608 | 156.2510 / 165.0860 | 0.1070 | 156.3590 / 165.1990 | 251.5457 | 2.3960 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 0.9278 [0.8892, 0.9605] pass
tiny total: 0.9410 [0.8950, 0.9637] pass
medium load: 2.3520 [1.8045, 5.0891] regression
medium total: 2.3500 [1.8029, 5.0797] regression
large load: 3.6859 [3.6346, 3.7712] regression
large total: 3.6848 [3.6335, 3.7699] regression
cl-ppcre load: 0.9103 [0.9069, 0.9207] pass
cl-ppcre total: 0.8594 [0.8540, 0.8686] pass
```

## Exclusive native LOAD times with shared literal layouts (eg2-2ogs)

[Raw diagnostic samples](rwf-2ogs-phases.csv) use the eg2-341t protocol
above with this optimized release and a new instrumented build. Each
row summarizes 21 pairs on CPU 3. The probe overhead varies by phase.

| Workload | Control LOAD (ms) | Instrumented LOAD (ms) | Paired probe/control ratio [95% interval] |
|---|---:|---:|---:|
| tiny | 0.509 | 0.537 | 1.057 [1.034, 1.077] |
| medium | 3.105 | 3.702 | 1.193 [1.166, 1.208] |
| large | 70.298 | 86.481 | 1.234 [1.230, 1.244] |
| cl-ppcre | 133.022 | 137.054 | 1.031 [1.026, 1.037] |

| Exclusive time (ms) | Tiny | Medium | Large | CL-PPCRE |
|---|---:|---:|---:|---:|
| File read and checksum | 0.008 | 0.083 | 2.355 | 2.422 |
| Native object verification | 0.011 | 0.336 | 4.638 | 6.255 |
| Decode and pattern match | 0.056 | 0.332 | 6.608 | 10.267 |
| Other preflight | 0.103 | 0.353 | 8.799 | 13.123 |
| Symbol resolution | 0.012 | 0.460 | 11.571 | 3.707 |
| Other literal reconstruction | 0.037 | 0.311 | 8.350 | 4.243 |
| Link resolution | 0.007 | 0.063 | 1.735 | 1.887 |
| Worker input | 0.059 | 0.379 | 7.236 | 40.883 |
| Code installation | 0.029 | 0.496 | 16.467 | 13.550 |
| Core retention | 0.016 | 0.118 | 2.140 | 0.543 |
| Publication | 0.016 | 0.355 | 10.138 | 0.958 |
| Remaining actions | 0.062 | 0.250 | 5.801 | 35.218 |
| Seed emission | 0.000 | 0.000 | 0.000 | 1.171 |
| Other native time | 0.004 | 0.018 | 0.555 | 0.210 |

The large instrumented run spent 8.350 ms on literal reconstruction
outside symbol resolution, down from 10.227 ms in the previous probe.
The uninstrumented paired LOAD measurements above determine the
end-to-end improvement. The probe still pays for eager code installation,
symbol resolution and publication on every function.

Probe SHA-256 `dce05a8bc2fc81b998c73d4333590de889f58600dae3cbccb04aeb87cae33c0d`.

## Computing Adler-32 in parallel columns (eg2-nsek)

The native helper computes both Adler-32 sums in 16 independent
columns for blocks of 128 to 65,536 bytes. Short blocks and tails
use the serial recurrence. On Linux x86-64, objdump shows packed
32-bit additions for the column sums. The format, seed, poll interval
and checks on both file and group bytes are unchanged.

[Default build pairs](rwf-nsek-direct.csv) and
[optimized release pairs](rwf-nsek-pairs.csv) compare dc2a7043 with
this change over 21 randomized pairs per fixture on CPU 3.
Traversal times are in the raw samples.
Times are medians in milliseconds. Ratios are paired medians with
95% bootstrap intervals (10,000 resamples, seed 2026).

| Default build | LOAD | Ratio | Through first result | Ratio |
|---|---:|---:|---:|---:|
| 1 | 0.687 → 0.662 | 0.992 [0.917, 1.019] | 0.697 → 0.673 | 0.993 [0.919, 1.020] |
| 128 | 4.105 → 3.937 | 0.953 [0.928, 0.983] | 4.119 → 3.950 | 0.953 [0.928, 0.983] |
| 4096 | 84.995 → 82.687 | 0.967 [0.959, 0.976] | 85.018 → 82.707 | 0.967 [0.959, 0.976] |
| cl-ppcre | 164.371 → 162.389 | 0.989 [0.979, 0.999] | 164.512 → 162.534 | 0.989 [0.979, 0.999] |

| Optimized release | LOAD | Ratio | Through first result | Ratio |
|---|---:|---:|---:|---:|
| 1 | 0.524 → 0.517 | 0.992 [0.959, 1.047] | 0.533 → 0.525 | 0.993 [0.958, 1.046] |
| 128 | 3.284 → 3.086 | 0.961 [0.927, 0.990] | 3.294 → 3.095 | 0.961 [0.926, 0.990] |
| 4096 | 71.589 → 68.469 | 0.956 [0.947, 0.960] | 71.610 → 68.488 | 0.956 [0.947, 0.960] |
| cl-ppcre | 134.326 → 131.445 | 0.981 [0.978, 0.995] | 134.433 → 131.559 | 0.981 [0.978, 0.995] |

The medium and large release changes recover about 9% and 6% of the
previous gaps using the warm SBCL medians below. CL-PPCRE improved
in both builds. The change on tiny is inconclusive. In the separate
warm release comparison tiny and CL-PPCRE pass both gates. Medium
and large still exceed SBCL LOAD by 1.86 and 48.94 ms. Nonresident
file results on this shared workstation are diagnostic only.

Release control SHA-256 `0c87bdd913a344d6212ef6a9426d98a7b05b350d2c63e5529cdf2fec17e7e8a6`.
Release SHA-256 `19dacc099b58b115c04af7c67d4ff6b28ea076ae9baf76e4cd49e934a265030d`.
Default SHA-256 `eb3c25e3cadf42ff3a1bca5eea9bfa1a449a8557267169e2d148740d53340e25`.

## Parallel Adler-32 columns against SBCL, optimized release

[Raw samples](rwf-nsek-rel-gate.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1303 | 0.5901 / 0.6641 | 0.0056 | 0.5956 / 0.6696 | 18.8331 | 0.0124 |
| tiny | EGCL | 2132 | 0.4970 / 0.5610 | 0.0080 | 0.5050 / 0.5690 | 227.1675 | 1.3880 |
| medium | SBCL | 38784 | 1.1771 / 1.2219 | 0.0063 | 1.1829 / 1.2284 | 18.8706 | 0.0161 |
| medium | EGCL | 103626 | 3.0410 / 3.1400 | 0.0090 | 3.0500 / 3.1490 | 227.0548 | 1.5060 |
| large | SBCL | 1243902 | 18.8070 / 19.0351 | 0.0095 | 18.8175 / 19.0473 | 18.9749 | 0.2665 |
| large | EGCL | 3302819 | 67.7420 / 68.9830 | 0.0180 | 67.7610 / 69.0000 | 226.9382 | 5.4840 |
| cl-ppcre | SBCL | 851069 | 159.8300 / 160.9664 | 10.0608 | 169.9582 / 171.1790 | 20.3171 | 0.0694 |
| cl-ppcre | EGCL | 3107608 | 130.5840 / 132.6090 | 0.1060 | 130.6890 / 132.7170 | 247.9566 | 2.3110 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 0.8293 [0.8109, 0.8585] pass
tiny total: 0.8337 [0.8150, 0.8650] pass
medium load: 2.5698 [2.5373, 2.5936] regression
medium total: 2.5634 [2.5311, 2.5882] regression
large load: 3.6066 [3.5869, 3.6284] regression
large total: 3.6059 [3.5860, 3.6277] regression
cl-ppcre load: 0.8148 [0.8116, 0.8176] pass
cl-ppcre total: 0.7674 [0.7639, 0.7701] pass
```

## Parallel Adler-32 columns against SBCL, default build

[Raw samples](rwf-nsek-default-gate.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1303 | 0.6448 / 0.7115 | 0.0061 | 0.6508 / 0.7192 | 19.0186 | 0.0130 |
| tiny | EGCL | 2132 | 0.6030 / 0.7120 | 0.0110 | 0.6130 / 0.7220 | 241.6318 | 1.8860 |
| medium | SBCL | 38784 | 1.2451 / 1.2920 | 0.0072 | 1.2521 / 1.3081 | 19.3097 | 0.0166 |
| medium | EGCL | 103626 | 3.7300 / 3.9390 | 0.0130 | 3.7430 / 3.9520 | 240.7121 | 1.9130 |
| large | SBCL | 1243902 | 19.4929 / 20.0755 | 0.0148 | 19.5079 / 20.0915 | 19.5106 | 0.3537 |
| large | EGCL | 3302819 | 83.0480 / 85.7450 | 0.0250 | 83.0760 / 85.7680 | 242.8536 | 7.0400 |
| cl-ppcre | SBCL | 851069 | 164.2951 / 167.5713 | 10.5307 | 175.0610 / 178.4218 | 20.8498 | 0.0783 |
| cl-ppcre | EGCL | 3107608 | 163.2260 / 173.3350 | 0.1430 | 163.3690 / 173.5110 | 271.1095 | 2.9070 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 0.9329 [0.9040, 0.9612] pass
tiny total: 0.9406 [0.9170, 0.9663] pass
medium load: 3.0078 [2.9324, 3.0430] regression
medium total: 2.9990 [2.9269, 3.0285] regression
large load: 4.2741 [4.2168, 4.3157] regression
large total: 4.2716 [4.2148, 4.3137] regression
cl-ppcre load: 0.9954 [0.9887, 1.0093] inconclusive
cl-ppcre total: 0.9346 [0.9299, 0.9486] pass
```

## Parallel Adler-32 columns against SBCL, nonresident files on the shared host (diagnostic only)

[Raw samples](rwf-nsek-cold.csv). Times in milliseconds. LOAD and total show median / p95 (nearest rank). Other columns show medians.

| Workload | Engine | Bytes | LOAD | First call | Total | Startup | Traversal |
|---|---|---:|---:|---:|---:|---:|---:|
| tiny | SBCL | 1303 | 0.6385 / 0.7478 | 0.0060 | 0.6448 / 0.7535 | 18.9725 | 0.0127 |
| tiny | EGCL | 2132 | 0.5910 / 0.6410 | 0.0090 | 0.5990 / 0.6490 | 228.2792 | 1.5200 |
| medium | SBCL | 38784 | 2.3493 / 2.8152 | 0.0066 | 2.3548 / 2.8230 | 19.0722 | 0.0163 |
| medium | EGCL | 103626 | 4.2880 / 13.2420 | 0.0100 | 4.2970 / 13.2520 | 228.9529 | 1.6450 |
| large | SBCL | 1243902 | 20.1779 / 29.5106 | 0.0097 | 20.1858 / 29.5202 | 19.2470 | 0.2811 |
| large | EGCL | 3302819 | 71.2660 / 79.4880 | 0.0180 | 71.2850 / 79.5060 | 228.6042 | 5.4510 |
| cl-ppcre | SBCL | 851069 | 171.7758 / 175.6166 | 10.2196 | 181.9534 / 185.9405 | 20.8502 | 0.0734 |
| cl-ppcre | EGCL | 3107608 | 154.3230 / 160.0170 | 0.1080 | 154.4350 / 160.1310 | 251.2701 | 2.4060 |

Paired EGCL/SBCL median ratios and 95% bootstrap intervals

```text
tiny load: 0.9112 [0.8635, 0.9881] pass
tiny total: 0.9176 [0.8674, 0.9923] pass
medium load: 2.4805 [1.7023, 4.8129] regression
medium total: 2.4760 [1.7011, 4.8025] regression
large load: 3.5452 [3.3412, 3.6042] regression
large total: 3.5444 [3.3399, 3.6034] regression
cl-ppcre load: 0.8981 [0.8802, 0.9183] pass
cl-ppcre total: 0.8490 [0.8314, 0.8676] pass
```

## Exclusive native LOAD times with parallel Adler-32 columns (eg2-nsek)

[Raw diagnostic samples](rwf-nsek-phases.csv) use the eg2-341t protocol
above with this optimized release and a new instrumented build. Each
row summarizes 21 pairs on CPU 3. The probe overhead varies by phase.

| Workload | Control LOAD (ms) | Instrumented LOAD (ms) | Paired probe/control ratio [95% interval] |
|---|---:|---:|---:|
| tiny | 0.550 | 0.566 | 1.009 [0.996, 1.036] |
| medium | 3.116 | 3.738 | 1.210 [1.180, 1.228] |
| large | 69.157 | 85.980 | 1.246 [1.239, 1.251] |
| cl-ppcre | 137.781 | 142.544 | 1.031 [1.028, 1.038] |

| Exclusive time (ms) | Tiny | Medium | Large | CL-PPCRE |
|---|---:|---:|---:|---:|
| File read and checksum | 0.007 | 0.036 | 0.902 | 1.100 |
| Native object verification | 0.012 | 0.343 | 4.584 | 6.565 |
| Decode and pattern match | 0.056 | 0.339 | 6.945 | 10.902 |
| Other preflight | 0.110 | 0.314 | 7.568 | 12.174 |
| Symbol resolution | 0.013 | 0.448 | 12.023 | 4.038 |
| Other literal reconstruction | 0.039 | 0.311 | 8.360 | 4.621 |
| Link resolution | 0.008 | 0.062 | 1.752 | 2.054 |
| Worker input | 0.062 | 0.372 | 7.489 | 42.717 |
| Code installation | 0.033 | 0.511 | 17.269 | 15.126 |
| Core retention | 0.002 | 0.182 | 2.245 | 0.647 |
| Publication | 0.009 | 0.373 | 10.195 | 1.023 |
| Remaining actions | 0.069 | 0.261 | 5.915 | 36.884 |
| Seed emission | 0.000 | 0.000 | 0.000 | 1.346 |
| Other native time | 0.004 | 0.019 | 0.589 | 0.243 |

The instrumented large file read and checksum fell from 2.355 to
0.902 ms compared with the eg2-2ogs probe. Group checksums contribute
to other preflight time, which fell from 8.799 to 7.568 ms. These
separate profiles help locate the savings. The direct pairs above
measure the change without timer overhead.

Probe SHA-256 `4004494a582fccebcbee001e8922f7ac276d61657a067bbc8ee3940d48974990`.
