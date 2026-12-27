# Deferred T1 experiment

Linux x86-64, release builds from 45cb3b4. This patch is for an isolated
archive and trusted local inputs only. It writes private EGF99 files.
Keep separate fresh caches for each build. Production EGF4 is unchanged.

The writer keeps outer initialization and special-variable actions native.
For eligible bodies it emits FOP 33, an empty native section and retained
Core. Preflight checks section/opcode agreement and walks Core. A pinned
T1 wrapper preserves the argument packet, forces the body once, reconstructs
a closure when needed and forwards all results. Ordinary calls still pass
through the wrapper after forcing. This measures a single-mutator prototype.
It lacks production entry replacement, synchronized forcing, full failure
handling and profiler integration. Deferred T1 emission can discover errors
after load. See [the intended contract](../../../docs/developer/fasl.md).

## Reproduce

Prepare the Babel ports as in [the benchmark](../babel.md). From the
repository root, use separate disposable directories on the same filesystem.

```sh
set -e
base=$(mktemp -d)
lab=$(mktemp -d)
git archive 45cb3b4 | tar -x -C "$base"
git archive 45cb3b4 | tar -x -C "$lab"
(cd "$base" && compiler/bootstrap/build-asdf-repl.sh)
patch -d "$lab" -p1 --batch < bench/fasl/lazy/experiment.patch
# For broad deferral, change 512 to 0 in the new eligibility test here.
(cd "$lab" && compiler/bootstrap/build-asdf-repl.sh)
taskset -c 3 python3 -B bench/fasl/loader_pair.py --babel \
  "$base/target/release/egcl-asdf" "$lab/target/release/egcl-asdf" > "$lab/result.csv"
python3 bench/fasl/loader_report.py "$lab/result.csv"
taskset -c 6 python3 -B bench/fasl/lazy/measure.py "$lab/target/release/egcl-asdf"
```

Each CSV has one clean build per binary and 21 randomized cached pairs
on CPU 3. Each process starts with ASDF ready, loads Babel and checks
both UTF-8 directions. All 51 cache files retain their timestamps.
Clean build times include dependency loads and are single observations.
Intervals are 95% bootstrap intervals for the median paired ratio.
Compare each policy with its own control.

| Deferral | Cache bytes | Clean seconds | Cached ms | First check ms | Load + check ms |
|---|---:|---:|---:|---:|---:|
| Outer definitions | 8,850,683 | 7.16 → 6.37 | 277.59 → 277.12 | 2.37 → 6.83 | 279.96 → 284.32 |
| Including nested | 3,510,909 | 7.25 → 6.13 | 278.59 → 271.11 | 2.38 → 20.59 | 281.02 → 291.61 |
| Over 512 operations | 8,212,414 | 7.19 → 6.45 | 280.08 → 278.33 | 2.39 → 8.29 | 282.46 → 286.57 |

| CSV | Cached ratio | Load + check ratio |
|---|---:|---:|
| outer.csv | 1.0019 [0.9915, 1.0078] | 1.0179 [1.0085, 1.0231] |
| nested.csv | 0.9738 [0.9704, 0.9818] | 1.0399 [1.0352, 1.0484] |
| large.csv | 1.0009 [0.9927, 1.0059] | 1.0215 [1.0139, 1.0282] |

The patch reproduces the large policy. The earlier nested build omitted
the size test. The initial outer build also kept all local bodies eager,
used a smaller three-home wrapper and had less strict opcode validation.
Treat those two CSVs as historical measurements.

In separate three-process probes on CPU 6, broad deferral forced 29 of
841 bodies during load and 47 through first conversion. Adding the 215
eager bodies gives the same totals as the [entry probe](../demand.md).
The size cutoff deferred 33 bodies. None were forced during load and
one was forced by conversion. Nine repeated requests forced no additional
bodies under either policy. Median repeat times per process ranged from
2.64 to 2.95 ms, including REPL overhead.

Keep native bodies by default for this workload. Broad deferral saves
69% of cache bytes and 2.6% of cached load time, but loses 4% through
first use. The size cutoff still puts a costly compilation on that path.
All policies pay for Core validation, literal construction and ASDF work.
