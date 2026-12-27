# Application instruction scoreboard

[T2 allocator changes in PR #1628, 22 December 2026](scoreboard-e6639c0f.md) · [Checked index increments in PR #1598, 20 December 2026](scoreboard-3e091f1d.md) · [Counted-loop guards in PR #1594](scoreboard-805fd48b.md) · [Checked byte sums in PR #1588](scoreboard-c46370a5.md) · [Scalar loops in PR #1586](scoreboard-7c4d3ed8.md) · [Main at PR #1585](scoreboard-d376c8da.md) · [Earlier baseline](scoreboard-c4fcb0cb.md)

Use [scoreboard.py](scoreboard.py) on Linux x86-64 with an Intel
`cpu_core` PMU supporting precise retired instructions, near calls and
last branch records. Collection also needs `perf`, `readelf`, `nm`,
Capstone 5 (`libcapstone.so.5`), and the pinned OCICL sources listed in
[ocicl.csv](ocicl.csv). Use a fresh disk-backed output directory. A full
run includes several cold builds of Ironclad in separate caches.

```sh
export TMPDIR="$PWD/build/score-tmp"
export TMP="$TMPDIR" TEMP="$TMPDIR"
mkdir -p "$TMPDIR"
df -h .
make
mkdir -p build/score-deps
cp -f bench/apps/ocicl.csv build/score-deps/
(cd build/score-deps && ocicl install)
python3 bench/apps/scoreboard.py build/score-main --cpu 2 --deps build/score-deps/ocicl
```

For a quick comparison, name just the affected workloads and pass a
previous archive. Use the same CPU, input, safety, warmups and toolchain.
Supply `--egcl` and `--revision` together when testing a saved build.
The archive records the binary digest and the supplied Git revision.
Verify the build inputs match that revision.

```sh
python3 bench/apps/scoreboard.py build/score-next json babel --cpu 2 \
  --deps build/score-deps/ocicl --previous build/score-main
python3 bench/apps/scoreboard.py build/score-next --replay --previous build/score-main
python3 -m unittest discover -s bench/apps
```

Replay reads the completed pairs, sampled addresses, instruction bytes
and symbol maps on disk. It regenerates the following tables without
starting Lisp. An interrupted run retains its completed workloads.
A tier change discards the entire pair. The runner keeps rejected samples
in numbered directories, warms both processes for three more requests
and retries up to four times. If all attempts fail, use a fresh directory
for the failed workload and investigate the changing tiers.

- `scoreboard.csv` gives medians, EGCL minus SBCL and the EGCL change
  from the previous archive. Negative instruction changes mean less work.
  Blank fields are unavailable. `summary.json` stores the same measures
  by engine for subsequent comparisons.
- `locations.csv` lists exclusive instruction samples by tier and symbol,
  and call samples by caller and callee. Estimates multiply the sample
  fraction by the corresponding median hardware total.
- `speed.svg` compares clean elapsed medians with SBCL. Regenerate it
  from the speed-only table with `python3 bench/apps/chart.py build/score-main/speed.tsv`.
  Warm trials reuse each process. Startup and compilation launch fresh
  processes. The separate `trials.csv` lists the CPU, warmup count,
  engine and individual timing and counter repetitions.
- Per-workload `results.json` retains individual trials. Each process
  directory includes its REPL transcript. Counter and profile passes
  retain raw perf output and logs. Inspect lost events, sample volume,
  unresolved addresses and run variation before interpreting a change.

## CPU time and scheduling delays

For warmed timings the runner reads `/proc/<pid>/schedstat` on either
side of the request, outside the elapsed timer. The engineering table
gives median `cpu_seconds` spent running the application thread and
`wait_seconds` spent runnable in the queue. The raw timing rows in
`trials.csv` retain both deltas in nanoseconds. Time waiting on I/O
or other threads, work on helper threads and timing overhead can make
the sum differ from elapsed time. Medians are computed independently.

A missing, decreasing or still-zero cumulative counter gives a blank
field. If any repetition lacks a reading, the summary leaves that
median blank. Earlier archives and cold runs lack these readings.
Neither the speed chart nor instruction totals depend on these counters.

## Boundaries and interpretation

The runner checks the same Lisp programs as [run.py](run.py). It pins
the main thread, alternates run order and waits for perf to acknowledge
each measurement boundary. Each throughput pair reuses two warmed REPLs.
A changing T2 map invalidates a run. A stable map may include T1 callees.
Babel requires all eight T2 converters. Compression requires both hot
libraries. Startup measures through the first ready response using a
synchronized exec. Cold compilation uses a new process and cache on each
pass. Keep these separate from steady-state throughput.

Retired instructions, branches, branch misses and near calls count
main-thread user work, including synchronous GC. Background compiler
and worker CPU are excluded. Missing or multiplexed events fail the
counter pass. Separate unprofiled runs supply elapsed times. Use
`--no-profile` or `--no-diagnostics` for a quick screen only.

The location estimates use precise instruction IPs. Count Rust, C and
SBCL assembly helpers as native, including their internal moves. In
generated code, count MOV-family instructions with an RBP- or RSP-based
memory operand as stack moves. This includes argument and frame traffic.
Compare, test and conditional jumps form another group. Push, pop, call,
return and frame adjustments form a third. Unmapped or undecodable
samples stay separate. Call destinations use the newest recorded call
only when its source matches the precise sampled call. A missing branch
record leaves the destination unknown. Tail jumps are outside this count.
The estimates differ in method from the older basic-block reconstruction.

A separate diagnostic process measures Lisp allocation around the checked
RUN call using EGCL clock 5 and SBCL GET-BYTES-CONSED. These are engine
allocation measures, with different accounting granularity. They exclude
process resident memory. Startup has no in-Lisp interval for these probes.

For EGCL, a deliberate guard failure must produce eight exits and a stable
control must produce zero. Read the [event log](../../docs/user/runtime-tools.md)
after each invocation returns. Setup, warmup and measurement are separate.
Count exits on the recording thread. Older builds with lost events leave
the count unknown. Newer builds preserve an independent sum across ring
wraps. An absent invalidation or recompile counter is unknown. Inspect
tier names, promotions, demotions and repeated installations before
drawing conclusions about recompilation.
