# Babel loading and compilation on Linux x86-64

Use the [pinned ports](../../tests/asdf/README.md#babel-in-the-saved-repl)
and a release build. Each command measures one empty-cache build
followed by five fresh-process loads of those same 51 FASLs. The driver
checks that Babel starts unloaded, that no cached file is rewritten,
and that the exact UTF-8 bytes and decoded text agree. The ASDF column
times the request for (asdf:load-system :babel) through its reply.
Startup and the first conversion request are separate. An empty-cache
request includes dependency loading and initialization.

```sh
compiler/bootstrap/build-asdf-repl.sh
taskset -c 3 python3 bench/fasl/babel.py target/release/egcl-asdf
taskset -c 3 python3 bench/fasl/babel.py sbcl
```

SBCL 2.6.10-1.fc44 uses its bundled ASDF with no init files and emits
style warnings when compiling the ported sources. EGCL uses its saved
ASDF executable with PATH set to /nonexistent. The implementations
select different reader conditionals. Both use the same source tree
and a temporary HOME on the Intel Core Ultra 7 255H. Times are wall
clock observations from separate runs. Ranges show sample variation
and each cold figure is a single observation.

## Results

[Raw times](babel.csv) compare the release build before the changes
(348a6c0 sources) with a clean archive plus this patch. Both exclude
unrelated local T2 work. The first baseline cold run briefly shared
CPU 3 with an SBCL trial. Cached samples and the reported SBCL run
were separate. Treat cold speedup as provisional.

| Wall time | EGCL before | EGCL after | SBCL |
|---|---:|---:|---:|
| Cached ASDF median | 8165 ms | 3572 ms | 149 ms |
| Cached range | 8094–8273 ms | 3542–3581 ms | 148–150 ms |
| Cached plus UTF-8 check median | 8170 ms | 3579 ms | 150 ms |
| Empty cache, compile and load | 67.89 s | 51.48 s | 1.50 s |
| Total FASL bytes | 24,347,577 | 24,337,813 | 1,883,146 |

The cached load improved 2.29× and remains 24× slower than SBCL.
The small artifact size change does not explain this improvement.

## Loader changes

A file used to occupy a vector of tagged integer slots, with separate
copies for metadata and every native body. The loader now reads into
one packed octet vector. It keeps offsets across collections and
borrows checked slices during preflight and installation. It still
checks the entire envelope before executing any load action. Output
packs the adjustable builder for a bulk file write. Rebuild the image
and cached FASLs for primitive version 45.

## Profiling

For a separate instrumented build, follow the [loader probe
instructions](loader.md#reproduction) and run

```sh
taskset -c 3 python3 bench/fasl/profile.py "$lab" --babel
```

The wall row covers the whole process. Other rows are exclusive
timers. GC is attributed to the point where it runs. Emission includes
temporary helpers as well as persistent code. The process timer covers
source processing outside separately timed operations. The write timer
excludes the checksum. The other timer includes ASDF, startup and
unattributed work.

In the [instrumented run](babel-profile.csv), three fresh cached
loads had a median process time of 3.71 s. Decoding 779 metadata
graphs took 1.72 s, GC inside loads 752 ms, link resolution 237 ms
and materialization 223 ms. Reading the payloads took 4 ms and
constructing section ranges took under 1 ms. Removing transient
metadata allocations could reduce both decode and GC time.

The one instrumented cold process took 51.66 s. Metadata encoding
took 14.56 s, T1 emission 6.35 s and other action construction 6.83 s.
GC took 15.37 s outside loads and 2.38 s inside them. Output took
92 ms plus 127 ms for the checksum. These exclusive times include
work across the dependency tree. They do not isolate the cost of
compiling Babel alone.

## Forced SBCL compilation audit

The original 1.50 s empty-cache measurement was a single request.
An independent [five-run check](sbcl-force.csv) used GNU time around
each SBCL process and Lisp TIME around ASDF:LOAD-SYSTEM with
`:force :all`. SBCL started with no init files, an empty HOME and
a registry restricted to the pinned tree. Each process checked that
the packages were initially absent. The driver matched each distinct
source in the compiler log to a new FASL in that run's HOME. Source
pages could be in the OS file cache. No installed FASLs were reused
for these three libraries.

| System | Files | Median ASDF | Median whole process | Whole process range |
|---|---:|---:|---:|---:|
| Babel including dependencies | 51 | 1.620 s | 1.68 s | 1.65–1.72 s |
| Alexandria alone | 22 | 0.323 s | 0.38 s | 0.35–0.39 s |

Of the 51 files, 28 were Babel, 22 Alexandria and one Trivial
Features (tf-sbcl.lisp). All five runs verified the UTF-8 round trip.
The port emits seven style warnings including an undefined reference
to BABEL-ENCODINGS::HANDLE-ERROR. This workload exercises valid input.
SBCL's bundled ASDF was already loaded for the inner measurement.
The outer measurement includes startup, loading ASDF, the checks and
shutdown. Another EGCL benchmark ran on CPU 3 during these checks.

Reproduce from the repository root. The audit keeps compiler logs
and output files under the printed build directory.

```sh
taskset -c 4 python3 bench/fasl/sbcl_force.py babel
taskset -c 4 python3 bench/fasl/sbcl_force.py alexandria
taskset -c 4 python3 bench/fasl/alexandria.py --mode direct --impl sbcl --samples 5
```

The [direct Alexandria control](alexandria-direct-sbcl.csv) timed
COMPILE-FILE including writes separately from loading dependencies.
Median compilation across the 22 files was 264 ms.

## Compact metadata

The EMG1 wire format is unchanged. Within the private graph, integers
are immediate and each pair of indices occupies the cons that will
link the decoded objects. Resolve complex components and populate
tables before replacing indices so a keyword at the head of a list
can never be mistaken for a record tag. Ordinary literal graphs can
still be materialized repeatedly. The encoder reserves nine bytes per
node as a starting estimate, grows for larger records, and handles
small integer widths without general INTEGER-LENGTH or division.

[Paired release runs](babel-compact-pairs.csv) used the previous
binary from the packed I/O measurement and a build from 8491d03 with
the compact codec. SHA-256 in that order follows.

```
7b0bd53884e3c3b62393fda485e32b2bdcbcd7c25a0f6af8c9b825e00296ca32
0da84dd940002288a2d26358a7b05807059c5f8a2915e541c218ae294d23701c
```

Each binary built a separate cache. Each of 21 pairs randomized the
order of two fresh processes using seed 2026. Each process checked
the decoded string and encoded bytes. The driver checked all 51 file
timestamps and names. Times use Python perf_counter_ns on CPU 3,
performance governor, Linux 7.3.4-200.fc44.x86_64. Other tests ran
on separate CPUs during setup and early samples. These development
measurements lack hardware counters and allocation totals. They do
not establish release parity. The interval uses 10,000 bootstrap
resamples of paired ratios.

```sh
taskset -c 3 python3 bench/fasl/loader_pair.py --babel build/before build/after >build/pairs.csv
python3 bench/fasl/loader_report.py build/pairs.csv
```

The [updated probe](babel-compact-profile.csv) ran on CPU 5.
Median decode took 710 ms across three loads compared with 1719 ms
in the earlier probe on CPU 3. GC during loading remained near 751 ms.
Encoding took 2.83 s in one build compared with 14.56 s previously.
Use these profiles for attribution and the paired runs for timing.

| Median wall time | Before | After | Median paired ratio and 95% interval |
|---|---:|---:|---:|
| Cached ASDF load | 3600.895 ms | 2376.705 ms | 0.6574 [0.6515, 0.6657] |
| Load and UTF-8 check | 3606.644 ms | 2382.243 ms | 0.6579 [0.6522, 0.6660] |

The single setup builds took 55.77 and 36.62 seconds respectively.
These combine compilation and loading. The earlier build overlapped
other test activity so the cold comparison is provisional.
