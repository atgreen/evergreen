# Warm template emission on Linux x86-64

The SBCL-hosted emitter reached 2.31 million core operations per second on
a checked arithmetic corpus. The [42 samples](x64.csv) compare the emitter
at bef32d5 with direct byte writes and exact-sized EGC1 serialization.
Median throughput was 686,727 versus 2,309,140 operations/s. The paired
median new/old wall time per batch was 0.2974 with a 95% bootstrap interval
of [0.2940, 0.3019]. CPU time ratio was 0.2995 [0.2955, 0.3020].

Each function contains a distinct constant, 27 checked adds, a poll, a
return and a labeled failure path. This exercises fixups and map emission
in the spill-everything baseline. All 10,000 objects per batch matched
byte for byte across policies, with 1,411 text bytes and 1,492 metadata
bytes each (44.09 and 46.63 bytes per operation). All first calls checked
the value count and exact answer. The checksum was 1,350,205,000.

| Phase, microseconds per function | Old p50 | New p50 | New p95 | New p99 |
|---|---:|---:|---:|---:|
| Emit | 37.583 | 11.164 | 16.144 | 17.549 |
| Verify object and maps | 1.696 | 1.691 | 1.897 | 2.178 |
| Relocate and install RX | 2.126 | 2.140 | 3.750 | 5.460 |
| First invocation through host adapter | 0.465 | 0.463 | 0.541 | 0.581 |

These are medians of nearest-rank percentiles from the last batch per
process. The native adapter measures each phase for each function in
sequence, excluding file I/O. The first call includes the host boundary.
Emission throughput uses whole batches including clocks and host GC.
The corpus starts at prebuilt core. Reader, macro expansion, lowering,
cold startup, self-hosting and native FASL load require separate studies.

Host allocation fell from 3,287 to 612 bytes per operation. Median peak
host RSS rose from 159,888 to 170,988 KiB. The faster emitter completed
two batches to reach 200 ms and retained the first for comparison.
The old emitter needed one batch. Peak RSS includes that difference and
SBCL startup. This experiment cannot establish a reduction in peak memory.

## Reproduce

Run from the repository root with an unused output path and the baseline
commit available locally. Only run the native adapter on trusted local
compiler output. It executes machine code.

```sh
mkdir -p build
python3 bench/templates/run.py build/templates.csv
python3 bench/templates/summarize.py build/templates.csv
```

Measured on an Intel Core Ultra 7 255H, CPU 0, performance governor,
Linux 7.3.4-200.fc44.x86_64, SBCL 2.6.10, rustc 1.94.1, Cargo release.
Each of 21 randomized blocks uses two fresh SBCL processes, each warmed
with 500 functions and a full GC. Linux CLOCK_MONOTONIC and process CPU
time cover emission alone. Each policy runs a fresh Rust process after
emission. Pair ordering and the 10,000-resample bootstrap use seed 771.
Hardware counters were not collected. This is local engineering evidence.
