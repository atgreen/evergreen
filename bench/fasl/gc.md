# Babel collection costs on Linux x86-64

Compiler heaps now collect the old generation according to promotions
since the last full trace. They also track the subset of young keys
with an identity hash. This avoids probing the identity table for
every discarded cell. The [heap notes](../../docs/concurrency.md)
describe the thresholds and relocation rules.

## Attribution

[Collection totals](babel-collections.csv) come from CPU 5 on the
Intel Core Ultra 7 255H. Each instrumented executable built Babel
once then loaded its 51 FASLs in three fresh processes. Values below
are cumulative collector times for the build or medians of load runs.
They exclude entry into the slow poll, external root enumeration and
the final uncollected allocations. Instrumentation and concurrent
activity on other CPUs affect wall times.

| Observation | Previous | Sparse hashes | Both changes |
|---|---:|---:|---:|
| Full traces in build | 40 | 40 | 6 |
| Time in build full traces | 12.89 s | 12.10 s | 1.81 s |
| Total GC in build | 18.54 s | 15.63 s | 5.83 s |
| Full traces per cached load | 5 | 5 | 1 |
| Total GC per cached load | 882 ms | 615 ms | 457 ms |
| Cons hash cleanup and relocation phase per load | 187 ms | 0.8 ms | 0.8 ms |

Previously some hash work was charged to tracing and object cleanup.
The new hash phase includes both cons and variable object keys.
Collector p95 fell from 397 to 60 ms in the build. The longest
collection still took 597 ms. Quantiles use nearest ranks. The
allocation columns sum newly allocated bytes since the previous
collection, excluding survivor copies and bookkeeping. The copied
and promoted columns count cons cells.

## Memory tradeoff

A separate CPU 4 run with GNU time around each executable measured
peak resident memory in KiB. The empty-cache build rose from 635104 to
717556 KiB (13%). Two cached processes went from 161028 and 159688
to 167128 and 167188 KiB. Waiting longer between sweeps allows dead
old objects to remain resident. The 128 MiB promotion ceiling limits
when the next trace is requested. It does not bound total memory.

## Reproduction

Use the [Babel setup](babel.md) with release builds and the same
pinned sources. Apply instrumentation only in a disposable archive.
Use this revision's probe scripts for both revisions. Omit both
`--allocations` arguments for the collection timing experiment.

```sh
lab=$(mktemp -d "$PWD/build/gc.XXXXXXXX")
git archive HEAD | tar -x -C "$lab"
python3 bench/fasl/instrument.py "$lab" --collections --allocations
(cd "$lab" && compiler/bootstrap/build-asdf-repl.sh)
taskset -c 5 python3 bench/fasl/profile.py "$lab" --babel \
  --collections "$lab/gc.csv" --allocations "$lab/cons.csv" >"$lab/phases.csv"
python3 bench/fasl/collections_report.py both="$lab/gc.csv"
```

## Paired timings

Each comparison starts from the same compact metadata binary built
from 76d54de. Use [the paired protocol](babel.md#compact-metadata).
Measurements ran on Linux 7.3.4-200.fc44.x86_64 with the performance
governor. Concurrent tests on separate cores affected absolute times.
Compare within each pair. These runs have no hardware counters and
do not establish SBCL parity.

The [hash-only comparison](babel-hash-pairs.csv) on CPU 3 changed
median cached load from 2865 to 2599 ms. The median paired ratio
was 0.8987 with a 95% bootstrap interval of [0.8954, 0.9134].

The [allocation probe](babel-allocation.csv) counts fresh cons cells
when the mutator publishes the allocation frontier and charges their
bytes to the innermost active Lisp marker. It also includes the final
allocation interval before shutdown. Of 326,698,832 bytes in a cached
process, 245,927,120 (75%) were allocated during metadata decoding.
The T1 emitter accounted for 393,923,152 bytes during the build.
These are allocation volumes, independent of survival.

Release binary SHA-256 values in order of previous, sparse and both

```
0da84dd940002288a2d26358a7b05807059c5f8a2915e541c218ae294d23701c
eab91c37405a3be2b99aeff57226a5f283c86ec3d5b852ca3003463d0935bcee
ec64d69195972238e5ec357272c3616e7a12007a48ac95c7b6f2842df6e8573f
```

The [combined comparison](babel-gc-pairs.csv) on CPU 6 reduced
median load from 3441 to 2821 ms. Median paired ratio was 0.8116
[0.8094, 0.8377] over 21 pairs. Including first use gave 0.8119
[0.8098, 0.8381]. The two setup builds took 59.83 and 40.71 s.
These are single observations, including all dependency loads.

After the concurrent tests finished, a separate [CPU 3 check](babel-gc.csv)
with `babel.py` measured 25.47 s for one empty-cache build and a median
1.975 s for five fresh cached loads (1.956–2.019 s). Use the randomized
pairs above for estimating the effect of the changes.
