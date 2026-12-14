# Demand for Babel's native bodies

Run on Linux x86-64 in a disposable copy. The probe writes only to
that copy. It changes the runtime and measures counts, never latency.

```sh
lab=$(mktemp -d)
git archive HEAD | tar -x -C "$lab"
python3 bench/fasl/demand.py "$lab"
(cd "$lab" && compiler/bootstrap/build-asdf-repl.sh)
taskset -c 3 python3 bench/fasl/demand.py "$lab" --measure
```

The diagnostic build adds a nonpolling entry prefix before the
verified text of each installed helper. It records one byte through
R11, the ABI scratch register. The code registry still describes
the original text and PCs. Count only helpers installed from nonzero
file offsets, excluding the image and REPL. Count each body once
regardless of calls, and charge its entire text and all its Before
resume records as an estimate of T1 work. This counts reached code,
including nested calls. It does not measure instructions retired.

After a clean build, each of three fresh ASDF-ready processes at
e532052 reported the same results. Each reused all 51 cached files
and verified both UTF-8 conversions.

| Boundary | Bodies | Core operations | Native bytes |
|---|---:|---:|---:|
| All installed | 1,056 | 143,263 | 5,328,968 |
| Through LOAD-SYSTEM | 244 | 6,363 | 185,078 |
| Through first UTF-8 round trip | 262 | 9,136 | 264,667 |

Each DEMAND row prints the three installed totals followed by the
three cumulative reached totals. The second row adds 18 bodies.
Only 4.44% of operations belonged to bodies reached during loading,
and 6.38% through first use. Their complements give workload-specific upper bounds
on potential skipped emission work in operation counts. A deferred
implementation must also account for fixed per-function cost, GC,
linking, first-call misses and later calls to unused library paths.
