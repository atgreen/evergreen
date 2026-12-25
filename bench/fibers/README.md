# EGCL fibers and native threads

Run the comparison from the Evergreen repository root with GNU Make.
The default target builds the local EGCL executable, runs each case in
a fresh process and generates a Markdown report with plots. Reporting
requires Python 3 and Matplotlib.

```sh
make -C bench/fibers
```

To collect CSV data without Matplotlib, use the `benchmark` target.
The following run includes the mutex case and uses four carriers.

```sh
make -C bench/fibers benchmark CONCURRENCY=100,1000 CARRIERS=4 SCENARIOS=yield,sleep,mutex
make -C bench/fibers report
```

Each task performs 200 yields, 20 one-millisecond sleeps or 400 increments
under a shared mutex. Throughput counts completed tasks per second.
Latency measures time inside each task. The fiber timer starts after
descriptor creation, before RUN-FIBERS. The thread timer includes native
thread creation.

## Settings

| Make variable | Default | Purpose |
| --- | --- | --- |
| `EGCL` | `../../target/release/egcl` | Override with an absolute path to compare another build |
| `PYTHON` | `python3` | Interpreter for the report generator |
| `CONCURRENCY` | `100,500,1000` | Tasks per case |
| `REPEATS` | `3` | Runs per configuration |
| `CARRIERS` | Online CPU count, falling back to 4 | Native threads hosting fibers |
| `MODES` | `fibers,threads` | Implementations to measure |
| `SCENARIOS` | `sleep,yield` | Workloads, optionally including `mutex` |
| `CPUSET` | Unset | CPU list for `taskset -c`, such as `0-7` |
| `ISOLATE_PROCESSES` | `1` | Set to 0 to run all cases in one process |
| `SLO_P99_MS` | `50` | p99 latency limit for the best throughput comparison |
| `SLO_SWEEP_MS` | `10,20,50,100` | Latency limits for the throughput sweep |

The `publication` target runs 11 repeats of yield and sleep with up to
25,000 tasks. Check native thread limits first. Override the sweep with
`PUB_CONCURRENCY`, `PUB_REPEATS` and `PUB_SCENARIOS`.

## Results

Each benchmark invocation replaces `results/benchmark.csv` in this directory.
Check the CSV status and error columns before comparing configurations.
The report in `report/benchmark-report.md` links to `report/plots/`. It
includes throughput, latency percentiles, the p99/p50 ratio, approximate
95% confidence intervals across repeats and throughput at each latency limit.

On Linux the driver reads RSS and peak RSS from `/proc/self/status`.
`egcl-prim:clock` supplies process-wide allocation and GC counters.
EGCL has a single GC time counter, so `gc_run_ms` and `gc_real_ms` match.
