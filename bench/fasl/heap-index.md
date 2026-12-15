# Old-generation card index measurements

Linux x86-64, Intel Core Ultra 7 255H. Compare 1d02d4760 against
the compact index. Neither build runs a concurrent collector.

## Collection pauses

Run the same ignored test in both builds. For the baseline, copy only
the `measure_old_card_pauses` test into the objects.rs tests module.

```sh
taskset -c 3 cargo test --release --lib measure_old_card_pauses -- --ignored --nocapture
```

Promote 196,608 vectors of 512 bytes each. Keep them rooted for one
full collection, then simulate native pointer stores to every 257th
vector before each of 101 minor collections. Check a moved reference
after each pause. The synthetic heap is 96 MiB of live vector storage.
The same build and input can have different scan counts under ASLR.

| Alternating run | Full pause ms | Minor p50 ms | p95 ms | p99 ms | Logical cards scanned |
|---|---:|---:|---:|---:|---:|
| Before 1 | 189.87 | 2.011 | 3.827 | 4.031 | 225783 |
| After 1 | 117.44 | 1.893 | 2.056 | 2.123 | 225805 |
| Before 2 | 126.49 | 2.014 | 2.156 | 2.266 | 225781 |
| After 2 | 110.63 | 1.880 | 2.096 | 2.156 | 225808 |
| Before 3 | 128.74 | 2.025 | 2.188 | 2.374 | 225783 |
| After 3 | 109.33 | 1.881 | 2.011 | 2.321 | 225806 |

In three separate instrumented runs, elapsed time from entry to
ConsSpace::sweep through the end of its graph traversal was 100.2,
102.0 and 104.1 ms. Through the end of sweeping and rebuilding indexes
it was 112.5, 113.3 and 115.8 ms. This identifies work to investigate
for concurrent marking. A concurrent implementation would still need
root capture, synchronization, barrier processing and a final pause.

## Cached Babel

[Raw pairs](babel-heap-index-pairs.csv) from 25 randomized
`loader_pair.py --babel --pairs 25` runs on CPUs 6–7. The median
load time went from 305.477 to 303.384 ms. The paired ratio was
0.9978 with bootstrap 95% interval [0.9826, 1.0100]. No measurable
speedup here. Use `loader_report.py` to recompute the interval.

## Release image memory

With Rust dependencies already built, run `/usr/bin/time -v make release`
in separate checkouts on cores 2 and 4. One simultaneous comparison took
99.49 s before and 98.60 s after, including 1.34 s of Cargo setup
in the latter. Peak RSS fell from 788,356 KiB to 743,632 KiB, a
43.7 MiB reduction. This pair measures peak memory for image creation.
It cannot establish a wall-time improvement or predict application RSS.
