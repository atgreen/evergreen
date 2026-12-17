# Application comparison with SBCL

EGCL ran **recursive Fibonacci 2.3× faster** (13.9 vs 31.3 ms) and
**compiled and loaded Ironclad 2.2× faster** (13.44 vs 29.51 s) than
SBCL. Ironclad also had lower peak RSS on EGCL (443 vs 460 MiB),
though SBCL retained less memory after collection (46 vs 443 MiB).
SBCL had lower median times on the other eight workloads.

These are medians of three fresh processes per workload on an Intel
Core Ultra 7 255H running x86-64 Linux, with EGCL `5dd9f9bef` and
SBCL 2.6.10. Rows are sorted by EGCL time divided by SBCL time,
with incomplete comparisons last.

![EGCL and SBCL time, peak RSS and idle RSS on ten workloads](comparison.svg)

This suite compares EGCL with SBCL on small programs. It also tracks
which libraries EGCL can run. A workload that fails on EGCL stays in
the chart as a target. The [saved results](comparison.tsv) hold the
EGCL commit, both versions and the platform.

## Run it

Run from the repository root on Linux with Python 3.9+, SBCL, Git and
[ocicl](https://github.com/ocicl/ocicl):

```sh
python3 bench/apps/run.py --build-head          # full comparison, three runs
python3 bench/apps/run.py --runs 1 fib babel    # quick check with target/release/egcl
python3 bench/apps/run.py --lisp egcl ppcre     # one Lisp only
python3 bench/apps/chart.py                     # SVG beside build/bench-apps/results.tsv
```

`--build-head` builds the bundled `egcl` from the committed sources at
`HEAD` with `compiler/bootstrap/build-cold.sh --bundle`. Local edits do
not affect it, and the TSV records the commit. Without it, the runner
uses `target/release/egcl`, or the file `--egcl` names. It records the
commit that `--egcl-commit` gives, or `local`. Only publish results that
name their commit, for example
`--egcl /usr/bin/egcl --egcl-commit 15d448e2cf62` for the packaged build.

The first run fetches the [pinned libraries](ocicl.csv) into
`build/bench-apps/deps/`. Alexandria, Babel and trivial-features are the
Evergreen ports from `tests/asdf/ports/`. CL-PPCRE and CL-JSON are
upstream. Each Lisp's output goes to `build/bench-apps/LISP.log`. A failed
or timed-out workload has blank measurements. The runner continues and
exits nonzero.

## Update the published chart

```sh
python3 bench/apps/run.py --build-head
cp build/bench-apps/results.tsv bench/apps/comparison.tsv
python3 bench/apps/chart.py bench/apps/comparison.tsv
```

`chart.py` reads only the TSV. The same TSV always gives the same SVG.

## Method

Each sample is a fresh process. The runner starts the Lisp's REPL with
its standard input on a pipe. It sends forms and waits for marker lines
on standard output. Both implementations use the same external
wall clock.

1. **Setup (untimed).** Load ASDF for SBCL, point ASDF at the pinned
   libraries only, then load the workload's `setup.lisp` and `run.lisp`.
   Loading compiles the workload.
2. **Execution (timed).** Call `BENCH-APP::RUN` in a `HANDLER-CASE`. The
   time runs from sending the form to reading `BENCH-DONE`. `RUN` checks
   its own answer and signals an error if it is wrong.
3. **Memory.** After timing, the runner requests a full GC from each
   Lisp. One second after the reply, it reads `VmRSS`
   for idle RSS. Peak RSS is the largest of `VmHWM` and the two `VmRSS`
   samples. Both include loading the libraries and the workload.
   `smaps_rollup` would be more exact, but SBCL can run as non-dumpable,
   and then that file cannot be read.

`idle` measures only the time from launch to the REPL's first response.
`compile-alexandria` and `compile-ironclad` time `ASDF:LOAD-SYSTEM` with an
empty compiled-file cache for each sample. Ironclad's dependency, Bordeaux
Threads, compiles untimed during setup. The other workloads share a warm cache for each
Lisp, so their untimed setup stays short. The table reports medians of
three samples (`--runs`). Each phase has a time limit of 300 s
(`--timeout`).

This suite does not replace the paired experiments elsewhere in
`bench/`. It runs three samples, in a fixed order, with no CPU pinning.
Use it to see broad trends between commits. To decide about a compiler
change, use a paired protocol.

## Workloads

| Workload | What it does |
|---|---|
| `idle` | Start the REPL and answer once |
| `fib` | `(fib 32)` with no declarations |
| `tak` | `(tak 18 12 6)` 200 times |
| `sort` | `SORT` a 10⁶-element simple vector with `#'<`, then check it |
| `hash` | 200,000 string keys in an `EQUAL` table: insert, look up, remove half |
| `babel` | Encode and decode 1 MB of mixed-script text as UTF-8 and UTF-16LE, ten times |
| `compile-alexandria` | Compile and load Alexandria from source through ASDF |
| `compile-ironclad` | Compile and load Ironclad (about 41,000 lines) from source, then check a SHA-256 digest |
| `ppcre` | Parse 100,000 Apache log lines with CL-PPCRE and count clients and statuses |
| `json` | Encode and decode 20,000 records with CL-JSON, five times |

To add a workload, make `workloads/NAME/run.lisp`. Begin it with
`(in-package :bench-app)` and define `RUN`. Put untimed `ASDF:LOAD-SYSTEM`
calls in `workloads/NAME/setup.lisp`. Then add the name to `SUITE` in
`run.py` and a title to `TITLES` in `chart.py`. Pin any new library in
`ocicl.csv`.
