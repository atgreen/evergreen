# Where cached Babel load time goes

Linux x86-64, Intel Core Ultra 7 255H, EGCL release 14c7ff6 and Fedora
SBCL 2.6.10-1.fc44. Both use ASDF 3.3.7 and the same port registry.
The host was heavily loaded. Use the CPU series for attribution. These
are fresh measurements, not a decomposition of an earlier 127 ms wall
gap on a quieter machine. CPU time excludes descheduling but still
depends on CPU frequency, shared caches and memory contention.

## Request costs

[CPU data](babel-phase-cpu.csv), CPU 3. Median milliseconds. The control
uses external Linux process CPU clocks. Light probes wrap the 51 binary
loader invocations on the calling thread. Outside is process CPU minus
the inclusive binary time in that same request. It includes the REPL
request, ASDF, opening files and any work on other threads. Each gap
is the median of within-round differences with a 95% bootstrap interval.
Medians across separate probes need not add.

| Boundary | EGCL | SBCL | Paired difference |
|---|---:|---:|---:|
| Uninstrumented request | 345.34 | 189.20 | 159.16 [157.01, 215.41] |
| Inside binary loaders | 175.52 | 85.76 | 89.70 [87.36, 122.03] |
| Outside binary loaders | 171.21 | 106.54 | 66.96 [64.59, 85.43] |

Light and detailed process CPU medians were 349.53 and 354.06 ms for
EGCL, 191.76 and 192.19 for SBCL. The detailed builds shift the median
by about 2.5% and 1.6% respectively. Placement and machine load also
contribute. These differences cannot isolate timer overhead exactly.

## Inside the loader

EGCL exclusive thread CPU times from the detailed build. Grouped values
sum the relevant phases per request before taking the median.

| Work | CPU ms |
|---|---:|
| Metadata decoding, 779 graphs | 38.02 |
| Literal materialization | 24.06 |
| Core validation | 19.82 |
| All three above together | **81.77** |
| Native preflight and installation | 24.79 |
| Final action dispatch including initializers, methods and packages | 34.69 |
| Of those actions, execute and special-variable initialization | 19.62 |
| GC inside binary loads | 15.40 |
| T1 emission during load, 38 bodies | 5.52 |
| Payload reads | 1.30 |
| Checksums | 2.86 |
| Link resolution | 2.42 |

The rows overlap where indicated and omit small residual phases. There
were 1,056 native objects, 1,094 installs inside binary loads and another
14 emissions and installs outside. Even a cache hit runs some T1 code
generation. SBCL spent 78.07 ms in 321 FOP-FUNCALL* invocations and
7.92 ms in the remaining binary loader. FOP calls encompass arbitrary
Lisp execution and definition work. Their scope differs from EGCL's
final actions. The 81.77 ms is a target for investigation, not a claim
that all of it can be removed. Preserve validation before effects.

EGCL's five GCs took 28.56 ms combined in the detailed CPU run.
SBCL recorded three, all outside binary loads, with 15.49 ms of GC
runtime. SBCL's GC measurement overlaps other timers. Never add it to
the total or subtract it again from load time.

## Outside the loader

The three ASDF definition loads took 29.14 ms in EGCL versus 5.25 ms
in SBCL. The hooks surround different levels of ASD loading. EGCL
spent 25.85 ms checking 441 NEEDED-IN-IMAGE-P calls, 20.09 ms on
input/output stamp maps and 19.93 ms in action status exclusive of
nested probes. Dependency spec resolution took 10.93 ms. SBCL's
status and stamp wrappers measured 7.73 and 4.21 ms. ASDF generic
function wrappers and individual EGCL call sites have different
boundaries. Use the light probe for cross-implementation totals.

[Supplemental wall data](babel-phase-wall.csv) on CPU 2 included extra
EGCL literal and planner probes. Native wall medians were 498.96 and
279.91 ms. Light medians were 495.57 and 298.82 ms, detailed medians
532.59 and 291.60 ms. The extra timers themselves affect short calls.
Within this run, 9,205 symbol lookups and 10,019 keyword operations
took 19.86 ms together. Of 27.36 ms in file stamp pathname and date
operations, symlink resolution took 20.52 ms and 108 date lookups
took 2.81 ms. Computing output files took 32.00 ms and 49,225 method
applicability checks across the request took 45.09 ms. These wall
numbers cannot be added to the CPU breakdown.

[Linux perf](babel-phase-samples.csv) on CPU 4 recorded 15,574 user
cycle samples across five native EGCL requests. The executable accounts
for 52.3%, including control dispatch (11.6%), object writes (6.9%),
hash map insertion (4.0%) and polling (3.4%). Anonymous perf maps
account for 40.5%, libc 6.0% and other unknowns 1.2%. Anonymous
samples are consistent with generated code but lack function and tier
names. This does not establish how much faster T2 would be.

## Reproduce

Prepare the pinned ports described in [babel.md](babel.md). Use an
empty cache per build and engine. Each round shuffles six fresh
processes after one discarded clean request per combination. The
driver times only LOAD-SYSTEM after ASDF is ready and before either
conversion. It checks both directions, file sizes and modification
times. An initial wall series was interrupted by changing the SBCL
probe signature. Later temporary storage failures interrupted pilots.
All published series were restarted from scratch in build directories.

```sh
set -e
tree=$(mktemp -d "$PWD/build/phases.XXXXXXXX")
for kind in native light detail cpu/light cpu/detail; do
  mkdir -p "$tree/$kind"
  git archive 14c7ff6 | tar -x -C "$tree/$kind"
  case "$kind" in
    native) ;;
    light) python3 bench/fasl/instrument.py "$tree/$kind" --request --load-only ;;
    detail) python3 bench/fasl/instrument.py "$tree/$kind" --request --actions --literals --planning ;;
    cpu/light) python3 bench/fasl/instrument.py "$tree/$kind" --request --load-only --cpu ;;
    cpu/detail) python3 bench/fasl/instrument.py "$tree/$kind" --request --actions --cpu ;;
  esac
  (cd "$tree/$kind" && compiler/bootstrap/build-asdf-repl.sh)
done
ln -s "$tree/native" "$tree/cpu/native"
TMPDIR="$tree/cpu" taskset -c 3 python3 -B bench/fasl/phases.py "$tree/cpu" --cpu > "$tree/cpu.csv"
TMPDIR="$tree" taskset -c 2 python3 -B bench/fasl/phases.py "$tree" > "$tree/wall.csv"
python3 bench/fasl/phase_report.py --cpu "$tree/cpu.csv"
python3 bench/fasl/phase_report.py "$tree/wall.csv"
taskset -c 4 python3 -B bench/fasl/request_samples.py "$tree" > "$tree/perf.csv"
```

The two published series overlapped on separate cores. The perf
event defaults to cpu_core/cycles/u on this hybrid Intel system.
Use --event for a different PMU. The SBCL probe relies on internal
symbols in this version. The CPU timer patch targets Linux x86-64
and modifies only disposable copies.
