# Support diagnostics for EGCL developers

This page covers repository test and CI workflows for capturing diagnostics,
plus the retaining-path inspector used to investigate live heap references.
Start with the [end-user runtime tools guide](../user/runtime-tools.md) for
profiling applications and reading a live support report.

## Check the examples

After building the REPL and both bridge libraries, with JAVA_HOME set,
run `python3 tests/asdf/bridges.py` for cold and cached systems, Python
without its shim and event validation. Run `python3 tests/selfhost/embedded.py` to build a separate
executable, delete its inputs and check its binary and character reads.
Run `python3 tests/asdf/diagnostics.py` for diagnostic records,
`tests/threads/run.sh` for the profiler's thread cases, and
`python3 tests/ffi/embedded.py` for embedded shared libraries and saved images.

## Collect support evidence in CI



The Linux bootstrap and macOS CI jobs enable this for the thread and library
runners. To reproduce locally, use Bash 5.1 or newer and GNU timeout.

~~~sh
EGCL_CI_DIAGNOSTICS="$PWD/build/ci-diagnostics" tests/threads/run.sh
~~~

Each case gets a directory only if it reaches the collection window.
CI groups the dumps in the log and uploads the files for seven days.
A missing client or an unavailable snapshot leaves the test result intact.

The socket tests' harness (tests/sockets/harness.py) instead starts the
test with EGCL_SIGQUIT=1 and sends SIGQUIT before its timeout, then
prints the dump and saves it under EGCL_CI_DIAGNOSTICS. The macOS job
sets EGCL_CI_DIAGNOSTICS and uploads those files.

For other runners, start the test with EGCL_DIAGNOSTICS=1. Keep the PID of the actual
EGCL process. A runner can invoke this example 30 seconds before its
hard deadline with a fresh directory for each test. Keep the deadline
independent of the collector and retain the test's original exit status.

~~~sh
timeout 3 egclctl "$pid" threads >"$dir/threads-1.log" || :
timeout 4 egclctl "$pid" --rates 1 >"$dir/report.json" || :
timeout 3 egclctl "$pid" threads >"$dir/threads-2.log" || :
timeout 3 egclctl "$pid" memory >"$dir/memory.log" || :
~~~

The rates request samples a second of activity between the two dumps.
A repeated wait cycle with increasing wait times is evidence of a
possible deadlock. A quiet counter alone can also mean an idle worker.
Print the wait summary from the runner outside the test's captured
output, and save the files as CI artifacts. If the test started with
EGCL_FLIGHT=1, also capture `egclctl "$pid" recording` under a short
timeout while the process is alive.

### Inspect a long-running CI worker

The ASDF loop worker saves JSON reports after existing test phases.
Each worker attempt gets a separate directory. The harness captures the
live worker before shutdown or before killing it on a failed assertion.
If the worker has already exited, earlier samples remain available.
Only the manual workflow input `flight_recording` enables event history
for these tests. Reproduce that run from the repository root on Linux
with the following commands.

~~~sh
compiler/bootstrap/build-cold.sh --bundle --profile --preload tests/asdf/loop-worker.lisp
export EGCL_CI_DIAGNOSTICS="$PWD/build/ci-diagnostics"
EGCL_CI_FLIGHT=1 python3 tests/asdf/loop-worker.py
python3 tests/asdf/worker_diagnostics.py
~~~

The job summary flags probable wait cycles and three consecutive
increases in open descriptors, thread or fiber counts, or live bytes.
For live bytes it uses `live_at_last_major_bytes` only when
`major_collections` changes. The two fields appear after the first
major collection. Sampling never requests another collection.
Growth is advisory. The compiler may retain new definitions across
test phases, so compare equivalent phases before diagnosing a leak.

## Find a retaining path

Start a development image with EGCL_RETAINING_PATHS=1. Use a quiescent
window with no active workers. The inspector refuses parallel execution
and nested callbacks. It neither runs a GC nor installs a handle.

~~~lisp
(defparameter *cache* (vector (list (cons 4 5))))
(egcl-ext:retaining-path (car (svref *cache* 0)) :from '*cache*)
;; *CACHE* Strong path -> special[0] -> vector[0] -> car[0] ...
(egcl-ext:retaining-path (car (svref *cache* 0)) :limit 100000)
~~~

With FROM, traversal starts at the current value of that bound special.
This also works with a package or closure held in a special. Without
FROM, a breadth-first search starts at dynamic and global bindings,
property lists, installed closures, literal tables, helper caches and
external image roots. The report gives zero-based table or traced-field
indices. A closure edge follows only its environment. The search skips
the inspector's stack and transient argument and result packets so
passing the object does not explain its own retention. Weak hash-table
handles never contribute strong edges. A path through another strong
reference still counts.

The limit counts root entries and outgoing edges, including repeats.
The maximum is 250,000 with a 50 ms time budget checked every 128
entries. Very long paths show the root and the last 63 edges. Each
result reports work, distinct objects and search time in microseconds.
The time budget is cooperative. Scheduling and allocation can extend
the pause. Reaching a limit or finding no path among the inspected
roots cannot establish that an object is collectible.
