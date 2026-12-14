# Indexing library names during ASDF loads

The compiler searched every row of its standard library table to find
the package and repeated the search to resolve private aliases. A single
EQUAL lookup now supplies both. The table retains the first declaration
of each name and skips row markers.

The two-file ASDF probe made 571 calls to LIBRARY-BINDING in both
instrumented builds. LIBRARY-FUNCTION-ENTRY fell from 1,195 calls to 511
and LIBRARY-ENTRY-NAME from 183,233 to 205. These counts came from
separate profile builds including the experimental resident allocator.
Timing used ordinary release bundles built from 4884792 and that revision
with only the library lookup change, without the allocator experiment.

## Measurement

Run [asdf-pairs.py](asdf-pairs.py) from the repository root with two
bundles built using `compiler/bootstrap/build-cold.sh --bundle`.

```sh
taskset -c 3 python3 bench/fasl/asdf-pairs.py BEFORE AFTER >pairs.csv
```

Each trial starts two new processes with a private home and empty PATH.
The first loads and compiles the two-file ASDF fixture. The next reuses
the FASLs. Both must return 42 and the compilation log must show exactly
one compilation of each source in dependency order. Times include process
startup and shutdown. The cache labels refer to ASDF, not kernel file pages.

The [raw samples](library-index-pairs.csv) include 40 balanced, shuffled
pairs of three trials per build after an untimed warmup. The paired
ratio is the median of after/before block means, with a 95% percentile
interval from 10,000 bootstrap resamples (seed 1). Times below are medians
of block means in milliseconds per process.

Intel Core Ultra 7 255H, logical CPU 3, powersave governor, x86-64 Linux
7.3.4-200.fc44.x86_64, rustc 1.94.1, Cargo release defaults for this
workspace. Wall time uses Python's monotonic clock and CPU time uses
child resource usage. Hardware counters, GC allocation and code/map
breakdowns were not collected. The executable grew by 3,328 bytes.
This is a small end-to-end regression probe. It does not establish
FASL parity with SBCL or predict the improvement on Babel.

| ASDF cache | Clock | Before | After | Paired ratio | 95% interval |
| --- | --- | ---: | ---: | ---: | ---: |
| Cold | Wall | 120.60 | 109.81 | 0.915 | 0.902–0.943 |
| Cold | CPU | 119.18 | 108.42 | 0.914 | 0.900–0.942 |
| Warm | Wall | 106.53 | 97.37 | 0.908 | 0.872–0.976 |
| Warm | CPU | 105.28 | 96.07 | 0.906 | 0.872–0.977 |
