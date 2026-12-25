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
