# Babel loading and compilation on Linux x86-64

See the [empty-cache compiler profile](#empty-cache-compiler-profile)
for user-cycle samples from the bundled REPL.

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
taskset -c 3 python3 bench/fasl/babel.py target/release/egcl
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

## Integer and Unicode checks

The EMG1 codec now uses closed integer intervals and EQL checks
for scalar bounds, sign, magnitude width and zero bytes. This avoids
rest lists in numeric comparisons. The wire format is unchanged.

Against fd1d149 the [21 fresh pairs](babel-scalar-pairs.csv) on CPU 3
reduced the median cached request from 1845.367 to 1658.969 ms. The
median paired ratio was 0.9141 with bootstrap 95% interval
[0.8967, 0.9224]. Including the conversion request gave 0.9144
[0.8970, 0.9227]. The single setup builds took 25.92 and 25.00 s.
Other CPUs ran validation and profiling concurrently. Use the paired
protocol above to reproduce.

The [allocation probe](babel-scalar-allocation.csv) on CPU 5 measured
17,605,632 cons bytes in decode, down from [52,037,136](babel-arithmetic-allocation.csv).
Across the whole process cons allocation dropped from 126,175,808 to
91,744,624 bytes. Collections fell from 34 to 26. See the [GC protocol](gc.md)
for instrumentation and accounting boundaries.

## Three loaders

Run the three commands in order on an otherwise quiet machine using
the same ports as above. The older Evergreen binary must be the saved
image with support for REQUIRE of ASDF. No user init files are loaded.

```sh
taskset -c 3 python3 bench/fasl/babel.py --layout target/release/egcl
taskset -c 3 python3 bench/fasl/babel.py sbcl
taskset -c 3 python3 bench/fasl/babel.py --evergreen ~/git/evergreen/target/egcl
```

[Observed times](babel-three.csv) on Linux x86-64 exclude startup.
Each row covers one empty-cache request and five cached loads.
These runs were sequential and unpaired. Each implementation
selects its own reader conditionals. All produced 51 files and
passed the same UTF-8 check in each fresh process.

| Implementation | Build and load | Cached median | Cached range | Cache bytes |
|---|---:|---:|---:|---:|
| EGCL T1 | 24.57 s | 1626 ms | 1616–1682 ms | 24,360,651 |
| SBCL 2.6.10-1.fc44 | 1.55 s | 152 ms | 149–171 ms | 1,883,146 |
| Evergreen 0.0.11 musl | 1.96 s | 1045 ms | 1015–1089 ms | 2,633,824 |

The older executable has SHA-256
`7538e5454ebc99fe6a04fa0e35570789350f6b062e7b2ecfa09b5bdb3e4b19cd`.
In a separate run, all 51 BFASL files contained a bytecode unit
(section 12, 2,627,578 bytes in total) and source map (section 5).
The local Evergreen source at c0926876, crates/egcl/src/cli.rs
load_bfasl_into_env, dispatches such units to bytecode::load_bbu.
Eager T1 compilation is opt-in in cli/bytecode/eager_fasl.rs.
The binary's exact source revision is unknown.

SBCL uses a compact stream of load operations. See src/code/load.lisp
in the local SBCL checkout at 20b0efd74, an earlier revision than
the installed binary. LOAD-FASL-GROUP decodes operations using a stack
and a shared object table. FOP-LIST builds a list from stack entries.
FOP-LOAD-CODE reads the instruction payload directly into the allocated
code component and applies fixups. To check the installed implementation,
repeat the cached load separately with SB-FASL::*SHOW-FOPS-P* set to T
after requiring ASDF. Summing the second hexadecimal operand of the
1,029 FOP-LOAD-CODE lines gave 647,552 bytes. This includes component
payload such as trailers. Components need not correspond one-to-one
with EGCL functions.

EGCL's [layout probe](layout.py) reads files after the timed trials.
It removes each pool/Core pair's Core edge and counts records reachable
from the detached Core roots but unreachable from the remaining action.
This assigns shared literals to the required load graph.

| EGCL section | Bytes |
|---|---:|
| Core-only graph records | 8,180,922 |
| Native text | 5,744,704 |
| Other metadata including shared records | 5,553,345 |
| Fixups | 2,556,408 |
| State records | 2,115,600 |
| Calls | 133,204 |
| Object headers and file framing | 76,468 |

The [instrumented phase medians](babel-scalar-phases.csv) on CPU 5
show where these sizes matter. Reading all files took about 4 ms.
Metadata decoding took 400 ms, materialization 182 ms, import resolution
254 ms, checksum 126 ms and Core operand checking 81 ms. Object preflight
and installation took about 16 and 29 ms. Instrumentation affects elapsed
times. The most promising change is to validate and retain compact Core
bytes, delaying list construction until T2 or introspection needs them,
as specified in [the FASL design](../../docs/developer/fasl.md). Simply removing
the Core retention table would save only about 2 ms of insertion time.

## Packed Core and in-place linking

[Core schema 2](../../docs/developer/fasl.md#resident-bootstrap-format) shares
instruction packing with the saved image. The loader checks operands
in preflight using raw edges and a reusable argument list. It resolves
private vectors in place after allocating shells. T2 reconstructs
operation lists on demand. A source-free test loads two revisions of
the same function, forces T2 on the older one and checks the identity
of a private symbol. The test explicitly installs the result.

Compared with 68e2a22 on Linux x86-64 using the pinned ports, all
51 files together shrank from 24,360,651 to 20,829,427 bytes. Run
`babel.py --layout` with each matching binary. The Core-only records
fell from 8,180,922 to 4,550,298 bytes. Other graph records grew
from 5,553,345 to 5,652,745 bytes. Native text, fixups and state
record sizes stayed the same.

The CPU 5 [allocation probe](babel-packed-allocation.csv) measured
74,945,744 bytes of cons allocation across the cached process, down
from 91,744,624. Decoding accounted for 6,018,432 bytes, materialization
798,544 and Core checking 11,079,696. [Whole-process collection counts](babel-packed-phases.csv)
fell from 26 to 18, including the first-use checks. Use each revision's
own instrumentation with both allocation and collection flags because
operand checking moved into preflight.

[Peak RSS](babel-packed-memory.csv) came from GNU time around each
child of `babel.py --samples 3 --layout` on CPU 6. The single build
fell from 707,696 to 634,996 KiB and median cached RSS from 176,796
to 160,520 KiB. These are fresh processes. The current strong
callable table keeps older revisions alive in long-running processes.

Using the paired protocol above on CPU 4, the [21 paired requests](babel-packed-pairs.csv)
fell from a median 1608.336 to 1372.147 ms. The median paired ratio
was 0.8566 with 95% bootstrap interval [0.8449, 0.8614]. Including
the UTF-8 check gave 0.8572 [0.8453, 0.8619]. The two setup builds
took 24.69 and 21.63 seconds. Each is a single observation with
concurrent work on other CPUs.

A [second series on CPU 3](babel-packed-cpu3.csv) gave a cached ratio
of 0.8588 [0.8531, 0.8639]. Disregard that series' two setup times
because another experiment shared CPU 3 during those builds.

## Body-local imports

A lifted function inherited the growing link vector from its parent
and earlier siblings. Each named call also allocated a fresh list that
POSITION could never match by EQL. Each body now numbers its own links
and interns function names by EQUAL during emission. The loader still
looks up the current binding when it installs the body.

With the pinned ports on Linux x86-64, the 51 files shrank from
20,829,427 to 19,352,243 bytes. The [21 pairs on CPU 4](babel-import-pairs.csv)
compare fd29bc2 with this change using fresh caches built by each
binary. Median cached ASDF time fell from 1337.206 to 994.995 ms.
The median paired ratio was 0.7441 with 95% bootstrap interval
[0.7412, 0.7453]. Including the UTF-8 test gave 0.7450
[0.7421, 0.7474]. Existing files remain readable. Recompile to get
the smaller tables.

The [CPU 5 counts](babel-import-counts.csv) come from adding
`--imports` to instrument.py in separate builds of both revisions.
Use this probe only for counts because each marker adds overhead.
Across 1,056 bodies the loader resolved 331,320 named links before
and 2,391 after. Helper counters also cover calls outside resolution.
Both runs created 248 new helper cells.

Without the extra markers, [phase measurements](babel-import-phases.csv)
show median exclusive resolution time falling from 268.3 to 3.5 ms.
[Cons allocation](babel-import-allocation.csv) in resolution fell
from 21,617,008 to 179,296 bytes. The cached process including startup
and first use went from 18 collections to 13, six inside FASL load.
The clean build still collected 206 times.

The [CPU 3 comparison](babel-import-three.csv) repeats the earlier
three-way protocol with other work on separate CPUs. Each build time
is a single observation. Cached medians use five fresh processes
per implementation. All passed the UTF-8 check.

| Implementation | Build and load | Cached median | Cached range |
|---|---:|---:|---:|
| EGCL T1 | 20.18 s | 1008 ms | 1004–1014 ms |
| Evergreen bytecode | 1.89 s | 988 ms | 982–1000 ms |
| SBCL | 1.58 s | 153 ms | 151–154 ms |

## Packed metadata references

The 1a42a8b cache contains 826,952 vector references and 95,574
table references. To reproduce, sum `len(refs)` in layout.py by
record kind (6 and 13 respectively) before appending to `edges`.
A bulk loop checks each span before allocation and validates each
index. The decoder shares a 256-entry table of second-byte values
across one file. It also records complex nodes as it goes. During
materialization only complex numbers and tables require separate
work before the final pass over pairs and vectors. The EMG1 encoding
and the order of observable load actions stay unchanged.

The [CPU 5 phase probe](babel-edges-phases.csv) compared with
[the previous probe](babel-import-phases.csv) shows median decode
time across three cached processes falling from 232.0 to 197.5 ms.
Materialization went from 104.6 to 98.1 ms. These are separate
instrumented runs. [Decoder cons allocation](babel-edges-allocation.csv)
rose from 5,918,080 to 6,068,800 bytes. Both versions collected
13 times in the cached process and 206 times on the empty-cache build.

In [21 randomized pairs on CPU 3](babel-edges-pairs.csv) the
uninstrumented median cached ASDF time fell from 996.159 to
944.934 ms. The paired median ratio was 0.9530 with a 95% bootstrap
interval of [0.9425, 0.9553]. Through the UTF-8 round trip the
ratio was 0.9536 [0.9429, 0.9559]. The two setup builds took
20.76 and 20.41 seconds, one observation each. Each binary built
its own 51 files. The caches differed by 3,196 metadata bytes
out of 19.35 MB. Native text and relocation sizes were unchanged.

## Batched Adler-32

EGCL now reduces both Adler sums once per 65,536 octets and after a
partial block. A counted inner loop avoids a generic EQL comparison at
each byte. The saved REPL checks against Python's zlib at block
boundaries, including an adjustable vector with spare capacity.

On Linux x86-64 the [CPU 5 probe](babel-adler-phases.csv) showed
median cached checksum time dropping from 98.0 to 69.0 ms compared
with [d90de3e](babel-edges-phases.csv). Checksumming the output
during the single build took 67.2 ms, down from 103.4 ms.

In [21 fresh-process pairs on CPU 3](babel-adler-pairs.csv),
the uninstrumented cached median fell from 970.268 to 944.020 ms.
The median paired ratio was 0.9767 with 95% bootstrap interval
[0.9723, 0.9815]. Including the UTF-8 test gave 0.9766
[0.9721, 0.9813]. Both caches totaled 19,349,047 bytes.
Setup took 21.27 and 20.37 seconds with concurrent work on other
CPUs. Compare within each series because system load varied.

## T1 byte emission

The x86-64 writer used LDB with a fresh BYTE specifier for each
octet. On EGCL each specifier occupied a 16-byte cons. Writing the
low byte first and shifting the remaining word still allocated
because ASH called BYTE internally. Passing position and size
directly to the same extraction routine as LDB eliminated the
remaining allocation. Arithmetic shift preserves sign extension.

The [allocation probe](babel-writer-counts.csv) adds `--emitter`
to instrument.py with both allocation and collection flags. Use
this revision of instrument.py on each disposable tree. The
intermediate build changes only compiler/template.lisp from
3a78ed7. Use the counts because the inner markers affect timing
and some runs shared CPU time with other builds. The OCTETS marker
starts after binding its rest argument.

| Babel clean build | 3a78ed7 | Writers only | Writers and ASH |
|---|---:|---:|---:|
| LITTLE cons bytes | 48,382,336 | 12,735,904 | 0 |
| WORD32 cons bytes | 100,329,920 | 35,807,232 | 0 |
| All emission cons bytes | 350,658,400 | 250,489,280 | 201,868,960 |
| Process collections | 206 | 183 | 174 |

The totals include EMIT, FINISH, LITTLE, OCTETS and WORD32.
Each build emitted 1,648 bodies with 755,974 LITTLE calls and
1,567,655 WORD32 calls. The cached process still collected 13
times with the combined change.

For uninstrumented measurements run the following commands in
separate shells with the two saved ASDF executables. The before
binary is 3a78ed7. Both measurements include the UTF-8 check in
a separate column.

```sh
taskset -c 5 python3 bench/fasl/build_pair.py "$before" "$after"
taskset -c 3 python3 bench/fasl/loader_pair.py --babel "$before" "$after"
```

[Cached loading](babel-writer-pairs.csv) fell from a median 973.971
to 953.718 ms across 21 pairs. The paired median ratio was 0.9887
with 95% bootstrap interval [0.9770, 0.9919]. Including the first
conversion gave 0.9880 [0.9760, 0.9908]. Reusing Babel's FASLs
still involved 61 T1 emissions in the instrumented process. The
load benchmark includes fresh REPL requests and initialization.
This small change is within the range where code placement matters.

In [five randomized clean-build pairs](babel-writer-builds.csv)
the median ASDF request fell from 20.69 to 19.22 seconds. The
median paired ratio was 0.914 with observations from 0.898 to
0.931. This small sample is descriptive. Each pair produced 51
matching native FASLs. The driver verifies the checksums, removes
only the image fingerprint from the header and normalizes the
corresponding cache path component. It compares all remaining
bytes, including metadata, native instructions and fixups.

A separate [same-CPU comparison](babel-writer-cpu3.csv) with
SBCL on CPU 3 gave a median of 941 ms for EGCL and 160 ms for
SBCL across five fresh cached processes each. The single builds
took 18.87 and 1.63 seconds respectively. Other processes ran on
different CPUs. These are ASDF measurements on the pinned ports,
with one UTF-8 workload. The full source-free release comparison
remains open.

In a [CPU 4 phase run](babel-writer-phases.csv) without inner
emitter probes, the clean process took 19.00 seconds. Exclusive
times included 5.98 s constructing load actions, 4.86 s emitting
T1 code, 3.01 s collecting garbage, 1.32 s encoding metadata and
0.14 s checksumming and writing output. The cached processes spent
roughly 190 ms decoding metadata and 97 ms materializing it. These
probes include startup and first use in process wall time.

## Narrow metadata fields

On the pinned Linux x86-64 workload, 272,705 integer records fit in
16 unsigned bits. Of the 921,631 references in vectors and tables,
921,561 belonged to graphs with at most 65,536 nodes. All 28,644
symbol records could use Latin-1 for both names. See the [record
definitions](../../docs/developer/fasl.md) for the wide alternatives.

Compared with b01d4db, the cache shrank from 19,349,047 to 15,033,219
bytes. Core-only records fell from 4,539,626 to 2,113,550 bytes.
Other graph records fell from 4,183,037 to 2,293,285 bytes. Native
text, fixups and state records occupied the same number of bytes.

The [CPU 4 comparison](babel-narrow-pairs.csv) used 21 randomized
pairs and a separate cache per binary. The median cached load fell
from 913.792 to 821.501 ms. The paired median ratio was 0.9086 with
95% bootstrap interval [0.9050, 0.9123]. Through the first checked
UTF-8 conversion the ratio was 0.9089 [0.9054, 0.9126].
An [intermediate build](babel-narrow-words.csv) with compact integers
and references alone gave 0.9493 [0.9423, 0.9583] on CPU 3. The
different CPU and code placement preclude attributing the difference
between trials solely to symbol encoding.

The [CPU 5 phase probe](babel-narrow-phases.csv) measured 132 ms
median cached decode time, compared with 190 ms in the earlier
[CPU 4 probe](babel-writer-phases.csv). The cached process still
collected 13 times. The clean process collected 168 times, down from
174. The [CPU 3 comparison](babel-narrow-cpu3.csv) with SBCL gave
five-load medians of 805 and 151 ms respectively. The single clean
builds took 17.07 and 1.52 seconds. Other work ran on separate CPUs.

### Comparing native code across encodings

Run `python3 bench/fasl/compare_metadata.py OLD_HOME NEW_HOME`
on the two cache trees to expand the compact records independently.
The check compares graph and native bytes for each action. On the
unmodified ports 778 of 779 actions matched. The exception was
zero-based action 10 of Babel's src/strings.fasl, the definition of
`*string-vector-mappings*`. Its macro iterates HASH-TABLE-KEYS of
`*abstract-mappings*`, changing the order of generated functions.

In a disposable copy, change only the default encodings expression
in INSTANTIATE-CONCRETE-MAPPINGS in src/encodings.lisp to
`(sort (hash-table-keys *abstract-mappings*) #'string< :key #'symbol-name)`.
Building both caches again with this controlled order gave 779 of 779
matches. All published timings above use the original port sources.

## Checking operands without building SSA input lists

On Linux x86-64, [21 paired cached loads](babel-operands-pairs.csv)
on CPU 3 against 1be1977 gave median ASDF times of 823.2 and
784.4 ms. The median paired ratio was 0.9547 with a 95% interval
of 0.9473–0.9581. Including the UTF-8 check gave 828.1 and 789.2 ms.
The single setup builds do not establish a compilation speedup.
The metadata comparison again differed only at action 10 of
strings.fasl and matched all 779 actions with controlled order.

On CPU 5 the [phase probe](babel-operands-phases.csv) measured
47.4 ms median exclusive Core validation time across three cached
processes, down from [83.1 ms](babel-narrow-phases.csv).
[Cons allocation](babel-operands-allocation.csv) in this phase fell
from 11,079,696 to 485,712 bytes. The whole cached process collected
11 times, down from 13, with 165 ms median elapsed in GC. The clean
process collected 163 times in 3.03 seconds of GC.

### Does SBCL collect too?

[SBCL 2.6.10 on CPU 3](babel-sbcl-gc.csv) collected 15 times
during the clean request (sample 0) and three times in each cached
request. Median cached GC CPU time was 10.56 ms. This measures
only the ASDF request. EGCL's probe includes startup and the UTF-8
check and measures elapsed time. The allocation counters also have
different scopes. GET-BYTES-CONSED covers all Lisp allocations.

To repeat, use the SBCL arm of babel.py with this form in place
of the load request in each fresh process. Read the collection count,
GC CPU time in internal time units (one microsecond here) and bytes
from standard error.

```lisp
(let ((count 0))
  (push (lambda () (incf count)) sb-ext:*after-gc-hooks*)
  (let ((start sb-ext:*gc-run-time*) (b (sb-ext:get-bytes-consed)))
    (prog1 (asdf:load-system :babel)
      (format *error-output* "~&GC-RESULT ~D ~D ~D~%"
              count (- sb-ext:*gc-run-time* start)
              (- (sb-ext:get-bytes-consed) b)))))
```

## Writing fixnums directly to simple vectors

Two independent experiments used 5785166 as the baseline on
Linux x86-64. Each ran 21 pairs on CPU 3 with the same 51 FASLs
per build, fresh processes and randomized order within pairs.

* [Replacing AREF with SVREF](babel-svref-pairs.csv) on the simple
  tables in CHECK-FASL-CORE, DECODE-METADATA and MATERIALIZE-LITERAL
  gave 794 and 800 ms. The median paired ratio was 1.0055 with a
  95% interval of 0.9959–1.0135. We discarded this variant.
* [Inlining fixnum stores](babel-fixstore-pairs.csv) in the x86-64
  vector template gave 803 and 741 ms with a paired ratio of 0.9173
  (95% interval 0.9073–0.9291). Including first use gave 808 and
  746 ms. The cache grew from 15,032,520 to 15,045,781 bytes. The
  single setup pair is insufficient to assess compilation speed.

The [CPU 5 probe](babel-fixstore-phases.csv) measured median cached
decode and materialization times of 99 and 78 ms, respectively,
compared with [130 and 97 ms](babel-operands-phases.csv) earlier.
Both runs collected 11 times per process. These phase observations
are unpaired. Other work ran on separate CPUs.

## Collector forwarding and address lookup

The [collector experiments](gc.md#remembering-survivor-edges-during-forwarding)
measure each change independently against its immediate predecessor.
A separate [CPU 3 comparison](babel-address-cpu3.csv) used the commands
above on the pinned ports with both changes enabled. The five fresh
cached loads gave medians of 642 ms for EGCL and 155 ms for SBCL.
Including the first conversion gave 647 and 156 ms. One empty-cache
request per implementation took 14.33 and 1.58 s. Concurrent clean
builds ran on another CPU. These requests exclude process startup.

During the [instrumented CPU 5 build](babel-address-phases.csv),
exclusive T1 emission took 4.63 s, action construction 3.92 s,
metadata encoding 704 ms and output including the checksum 107 ms.
GC took 2.10 s including 68 ms inside loads. The source and process
timers accounted for another 607 ms and 1.54 s. Each of the 51
dependency and target loads is included in this build. The phase
timers and collector probe use different boundaries around GC.

[Five clean pairs](babel-address-builds.csv) on CPU 4 compared
a8cf06d with both collector changes using build_pair.py. Median
empty-cache ASDF time fell from 15.894 to 14.101 s. The median
paired ratio was 0.8872 (observed range 0.8808–0.8925). The small
sample gives limited precision. Every pair matched all 51 FASLs
after excluding the compiler fingerprint. No source changes or
mapping-order controls were used.

## Separating ASDF from process overhead

The request probe instruments a disposable copy of ASDF. In a clean
archive of 61955b4 run the following from the original tree, using
the probe scripts from this revision.

```sh
lab=$(mktemp -d "$PWD/build/request.XXXXXXXX")
git archive 61955b4 | tar -x -C "$lab"
python3 bench/fasl/instrument.py "$lab" --request --allocations --collections
(cd "$lab" && compiler/bootstrap/build-asdf-repl.sh)
taskset -c 5 python3 bench/fasl/profile.py "$lab" --babel --request \
  --collections "$lab/gc.csv" --allocations "$lab/cons.csv" >"$lab/phases.csv"
```

The input pipe supplies six single-line forms together. Markers after
READ-LINE and before Lisp parsing separate startup, the package check,
LOAD-SYSTEM, four UTF-8 checks and shutdown at EOF. Each stage includes
the next READ-LINE. Timers are exclusive. Sum rows within one process
before taking medians. Loader, compiler, installer and collector
timers interrupt the enclosing ASDF timer. Allocation columns count
published cons bytes only.

| Three cached processes, CPU 5 | Median ms |
|---|---:|
| Process wall time | 740.9 |
| Runtime startup and first line | 88.2 |
| Check Babel starts unloaded | 0.6 |
| Evaluate LOAD-SYSTEM through the reply | 622.8 |
| Four verification forms | 12.0 |
| EOF to return from runtime | 11.7 |
| Outside timers including process launch and reporting | 5.5 |

Within the [request](babel-request-phases.csv), the fourteen ASDF
markers account for 150.3 ms and [23.62 MB of conses](babel-request-cons.csv)
out of 38.88 MB. Sum operate, plan, execute, perform, asd, registry,
translations, needed, status, dependencies, dependency_spec, input_stamps,
output_stamps and fasl_dispatch. These are call sites, so dependency
and stamp work can occur during both planning and execution. Reading
the three system definitions accounted for 26.4 ms. Input and output
stamp checks together took about 23 ms. NEEDED-IN-IMAGE-P ran 441
times and took 21.3 ms. GC within the request took 109.8 ms. Only
0.27 ms remained under request.other. Do not add startup to the
ASDF request or use the earlier whole-process other timer as ASDF time.

## A single applicable primary method

The shared Lisp dispatch path can call a sole applicable primary
directly after checking arguments. This saves the intermediate
method lists on calls that need no method combination.

In [21 randomized CPU 3 pairs](babel-primary-pairs.csv) against
61955b4 on Linux x86-64, the median cached request fell from
637.9 to 613.5 ms. The paired median ratio was 0.9547 with a 95%
bootstrap interval of 0.9489–0.9639. Including the UTF-8 conversion
gave 642.1 and 617.8 ms. Both caches occupied 15,045,781 bytes.

Using the same request probe, [cons allocation](babel-primary-cons.csv)
fell from 38.88 to 27.50 MB per cached request. The fourteen ASDF
sites accounted for 12.37 MB, down from 23.62 MB. Collections fell
from eleven to eight. [Instrumented request time](babel-primary-phases.csv)
rose from 623 to 667 ms in the separate CPU 5 runs. Other tests ran
concurrently and even unrelated phases such as decoding slowed down.
Use the paired measurements for the overall effect. The probe does
not establish an ASDF-only time improvement.

In a separate [CPU 3 run](babel-primary-cpu3.csv) on the pinned
sources, five cached requests gave medians of 612 ms for EGCL and
154 ms for SBCL. One clean request each took 14.08 and 1.57 s.
This comparison excludes startup. The clean samples alone do not
establish a compilation speedup.

### Bounded Adler-32 over packed bytes

On Linux x86-64, [21 randomized CPU 3 pairs](babel-adler-block-pairs.csv)
against 8cf22ca reduced the median cached ASDF request from 607.6 to
567.6 ms. The median paired ratio was 0.9284 with a 95% bootstrap
interval of 0.9127–0.9319. Including first UTF-8 use gave 611.8 and
571.8 ms with a ratio of 0.9290 (0.9137–0.9325). The two builds used
separate caches of 15,045,781 and 15,043,797 bytes across 51 files.

[CPU 5 phase measurements](babel-adler-block-phases.csv) show 3.57 ms
median cached checksum time, down from 53.9 ms in the earlier
[request probe](babel-primary-phases.csv). Both instrumented allocation
and collection. The new run omitted request tracing, so these separate
runs give approximate attribution. The cached process collected eight
times, six inside FASL loads, spending 98 ms median elapsed in GC.
The clean process collected 161 times in 2.22 s of GC.

In a [separate CPU 3 comparison](babel-adler-block-cpu3.csv), five
fresh cached requests gave medians of 532.7 ms for EGCL and 147.5 ms
for SBCL, excluding startup. Single clean builds including load took
13.43 and 1.48 s respectively. Use the randomized pairs above for
the effect of this change. The clean observations do not establish
a compilation speedup.

### Sharing symbol spellings across actions

Across 51 Babel files, 15,101 of 28,644 symbol records became backward
references. The cache shrank from 15,043,797 to 14,741,800 bytes.
Running compare_metadata.py on separate clean caches from a28e537
and format 2 found identical expanded graphs and native objects for
all 779 actions. Layout accounting charges a shared spelling to the
graph that defines it.

In [21 randomized CPU 3 pairs](babel-symbol-pairs.csv) on Linux x86-64
the median cached request fell from 549.9 to 531.0 ms. The median
paired ratio was 0.9620 with a 95% bootstrap interval of 0.9501–0.9865.
Including the UTF-8 check gave 554.1 and 535.2 ms with a ratio of
0.9623 (0.9504–0.9863). The two clean requests include compilation
and load and provide no estimate of compilation speedup.

On CPU 5, [median cached decode time](babel-symbol-phases.csv)
fell from [81.5 ms](babel-adler-block-phases.csv) to 69.1 ms.
[Decode cons allocation](babel-symbol-cons.csv) fell from 5,120,864
to 4,191,792 bytes. The cached process still collected eight times.
Five collections took place during FASL loading, down from six.

### Reading short integers in the metadata loop

Grouping adjacent EMG1 records by tag within each Babel graph gave
272,705 tag 14 integers in 60,830 runs. Of those integers, 218,478
had an adjacent tag 14 record and 127,621 occurred in runs of at
least 1,024. The longest run contained 15,023 integers. The reader
keeps a local cursor for these records, checking each three-byte span
against the current section. It passes the cursor to the other field
readers when a different tag occurs.

On Linux x86-64, [21 randomized CPU 3 pairs](babel-integer-pairs.csv)
against cea2d4b reduced median cached ASDF time from 532.5 to 515.0 ms.
The median paired ratio was 0.9690 with a 95% bootstrap interval of
0.9609–0.9769. Including first UTF-8 use gave 536.7 and 519.2 ms,
ratio 0.9700 (0.9610–0.9770). A separate build_pair.py run with
one pair on CPU 6 checked all 51 files byte for byte except the build
fingerprint. Both caches occupied 14,741,800 bytes.

On CPU 5, instrumented median cached decoding fell from
[69.1 ms](babel-symbol-phases.csv) to [51.5 ms](babel-integer-phases.csv).
The instrumented clean process spent 4.81 s emitting code, 4.01 s
building actions, 746 ms encoding metadata and 57 ms writing files.
A [separate CPU 3 comparison](babel-integer-cpu3.csv) gave five-run
cached medians of 523.0 ms for EGCL and 147.7 ms for SBCL, excluding
startup. One clean compile and load took 13.25 and 1.47 s respectively.
The single samples do not establish a compilation speedup.

### Compact cons references

Of 88,842 Babel cons records, 86,712 could use two 16-bit indices.
EGF format 3 saved four bytes per such pair, shrinking the cache
from 14,741,800 to 14,394,952 bytes. After expanding the references,
compare_metadata.py matched all 779 action graphs and native objects
in two independent builds of the 51 files.

On Linux x86-64, [21 randomized CPU 3 pairs](babel-cons-edge-pairs.csv)
against dadfd03 gave median cached requests of 518.8 and 505.7 ms.
The median paired ratio was 0.9660 with a 95% bootstrap interval of
0.9485–0.9842. Including first UTF-8 use gave 523.0 and 509.8 ms,
ratio 0.9661 (0.9487–0.9843). In separate CPU 5 runs, instrumented
median decoding fell from [51.5 ms](babel-integer-phases.csv) to
[43.2 ms](babel-cons-edge-phases.csv). The cached process still
collected eight times, five inside FASL loads.

A [separate CPU 3 comparison](babel-cons-edge-cpu3.csv) gave
five-run cached medians of 490.5 ms for EGCL and 149.4 ms for SBCL,
excluding startup. Single clean builds including load took 13.39
and 1.50 seconds. These observations cannot establish a compilation
speedup.

### Reusing the decoded node table

The 779 EMG1 headers in the Babel cache describe 407,477 nodes.
Taking ownership of the node vectors avoids another 3,259,816 bytes
of tagged array slots on Linux x86-64, excluding headers and padding.
This is a count of eliminated slots. It does not measure RSS.

[Reuse alone](babel-literal-reuse-pairs.csv) against badff7d gave
529.0 and 523.1 ms median cached request times in 21 CPU 3 pairs.
The median paired ratio was 0.9935 (95% bootstrap interval
0.9830–0.9976). [Reuse plus avoiding duplicate symbol lookups](babel-literal-pairs.csv)
against the same baseline gave 523.6 and 518.8 ms in a separate
21 pairs, ratio 0.9866 (0.9768–0.9994). Including the UTF-8 check
gave 528.0 and 523.0 ms, ratio 0.9869 (0.9773–0.9988). These small
effects are sensitive to placement. The two experiments do not isolate
the cost of symbol lookup alone.

[CPU 5 instrumentation](babel-literal-phases.csv) still reported eight
collections in each cached process. Six occurred inside FASL loads,
up from five. A separate build_pair.py run on CPU 6 confirmed that
all 51 files matched except for the compiler fingerprint.

In a [separate CPU 3 comparison](babel-literal-cpu3.csv) the five
cached requests per implementation gave medians of 516.5 ms for EGCL
and 156.4 ms for SBCL. One clean build each took 14.01 and 1.56 s.
Other tests ran on this host. Use the paired observations to assess
the change, and draw no conclusion about compilation speed from
these individual builds.

### EQUAL string keys

The compiler and package tables use EQUAL on string keys. Keeping
the length and the 32-bit hash recurrence in the loop saves a call
to %MIX per character. A build_pair.py check on CPU 6 matched all
51 FASLs except for the compiler fingerprint.

Two Linux x86-64 CPU 3 runs against ccb170d used 21 randomized pairs
each. The [first](babel-mix-pairs.csv) gave median cached requests of
511.9 and 510.1 ms with median paired ratio 0.9851 (95% bootstrap
interval 0.9704–0.9970). The [repeat](babel-mix-repeat.csv) gave
514.7 and 503.6 ms, ratio 0.9906 (0.9755–0.9992). With the first UTF-8
check included the ratios were 0.9849 (0.9703–0.9966) and 0.9904
(0.9751–0.9990). Both runs used the same binaries and randomization
seed. The small effect may depend on code placement. These runs do
not establish a compile-time improvement.

### Tracing object references

[Collector measurements and the paired comparisons](gc.md#tracing-slot-buffers-by-card)
cover the new card scan and evacuation worklist. Against 75661ab the
combined change reduced median cached time from 489.4 to 470.8 ms in
21 pairs. With first UTF-8 use included, medians fell from 493.4 to
474.8 ms. A [separate CPU 3 comparison](babel-scan-cpu3.csv) gave
five-run cached medians of 462.0 ms for EGCL and 150.1 ms for SBCL.
Single clean requests including compilation took 12.83 and 1.51 s.
All request times exclude startup.

### Short x86-64 writes in T1

A [width probe](babel-octets-widths.csv) on a clean Babel build found
1,031,803 calls to the local EMIT in EMIT-BASELINE and 81,312 to the
global OCTETS. The three-byte home instruction and two-byte conditional
branch prefix were particularly frequent. Use instrument.py with
`--emitter --widths --allocations --collections` in disposable trees
and profile.py with `--babel --allocations FILE --collections FILE`.
Count calls from the build rows only. Markers run after binding the
arguments and walking the list affects both allocation and time.

Fixed-argument Lisp writers for the frequent instructions left 79,253
local variadic calls. The global writer is unchanged. At 16 bytes per
cons, summing width times calls gives 63,381,664 and 4,304,400 bytes
of local rest lists. The emitter test grows each destination midway
through a write and checks every appended byte.

With the original ports, compare_metadata.py isolated one difference
in 779 actions against 353e7f7. As above, action 10 of strings.fasl
depends on Babel's hash iteration order. For build_pair.py only, copy
the pinned ports into a disposable checkout, sort the default encodings
of INSTANTIATE-CONCRETE-MAPPINGS there as described above, and run that
checkout's driver against both binaries. All 51 files matched in every
pair after the driver's fingerprint normalization, including the graph,
native text and fixups. Keep the original ports for loader_pair.py.

On Linux x86-64 CPU 3, [five clean pairs](babel-octets-builds.csv)
gave a paired median ratio of 1.009 (range 0.973–1.063). On CPU 5,
[21 cached pairs](babel-octets-pairs.csv) gave 1.0053 (95% bootstrap
interval 0.9843–1.0173). These measurements support an allocation
reduction. Neither shows a clear time improvement.

### Packing native FASL sections once

The compiler used to append every byte to a growing general vector
and copy it again into a byte array. Retain each finished metadata
and code vector alongside the object counts, compute the total length,
then write directly to one packed array before opening the file.
The section order, little-endian lengths, checksums and schema stay
unchanged. Section vectors must remain immutable until the file is
packed. This retains them for longer, so peak memory may depend on
the distribution of section sizes.

The following Linux x86-64 comparisons include both the short T1
writers and section packing against 353e7f7. For [allocation counts](babel-sections-counts.csv)
run instrument.py with `--emitter --allocations --collections` and
profile.py as above, omitting the width markers. The baseline and
combined runs used CPUs 6 and 7 respectively, so compare counts only.
The clean request emitted 1,648 bodies. Including FINISH, emission
cons allocation fell from 199,159,552 to 140,055,920 bytes. Across
the process, collections fell from 157 to 130, including four and
three major collections respectively. All six cached processes still
collected eight times each.

With fixed macro input order as above, [five clean pairs on CPU 4](babel-sections-builds.csv)
gave median requests of 13.48 and 12.67 s. The paired median ratio
was 0.927 (range 0.909–1.035). Other builds ran on the same host.
A [second five pairs on CPU 3](babel-sections-builds-repeat.csv)
gave 13.09 and 12.15 s, paired median ratio 0.923 (0.895–0.935).
Each pair matched all 51 payloads. Both sets used the same ordering
seed. These small samples describe the combined change and do not
isolate section packing.

On the original ports [21 cached CPU 5 pairs](babel-sections-pairs.csv)
gave a median paired ratio of 1.0069 (95% bootstrap interval
0.9836–1.0130), or 1.0066 (0.9840–1.0134) through first UTF-8 use.
There is no clear cached improvement. In a [separate CPU 3 comparison](babel-sections-cpu3.csv)
the five cached requests gave medians of 476.3 ms for EGCL and
154.8 ms for SBCL. Single clean requests took 12.45 and 1.52 s.

### Which load actions allocate?

Run instrument.py in two fresh copies of f1894db with
`--actions --allocations --collections`, adding `--initializers`
in the second copy. For each instrumented ASDF executable use
`profile.py LAB --babel --allocations FILE --collections FILE`.
The [cached rows](babel-actions.csv) pair the exclusive phase times
and cons counts by sample and label on CPU 6. Each sample checked
the UTF-8 bytes and round trip. The 779 dispatches exclude installation
and link resolution. The outer ACTIONS row counts residual work
around those dispatches. Use these instrumented times to locate work,
not to predict how much faster the request could be.

The first probe (act) charged 6,471,680 cons bytes and a median
71.0 ms to 196 EXECUTE actions. In comparison, publishing 198
functions used 57,024 cons bytes. The second probe (jpn) splits
EXECUTE by selected file stems, leaving unmatched files in
action_execute. It numbers executions of enc-jpn in process order.
The pinned port runs exactly 15 such actions in each cached process.
DEFVARs run as SPECIAL actions, outside this sequence.

| enc-jpn execution | Median time | Cons bytes per load |
|---|---:|---:|
| 1. Populate forward and reverse hash tables | 19.0 ms | 2,255,808 |
| 2. Convert EUC codes and insert CP932 mappings | 41.6 ms | 3,862,480 |

Together these two forms account for 94.5% of EXECUTE cons bytes.
Both perform repeated hash table writes. The second also computes
shifts and comparisons. The probe does not separate their individual
costs. No library sources were changed for these measurements.

### Direct links for registered private helpers

The resident package registry makes the physical bootstrap packages
visible to the loader. HELPER-CALLABLE consequently treated their
registered entries like redefinable user functions. Its forwarding
closure built an argument list and called APPLY on every invocation.
A fresh process loading a compiled GETHASH writer now finds the
registered %PUT function itself in its call pool. Only registered
private entries qualify, by package identity. Other calls retain
late binding and the resident FDEFINITION fallback.

With the initializer probe above on CPU 6, [three cached processes
per binary](babel-direct-actions.csv) against 84935d1 showed the
following counts on Linux x86-64.

| Cached Babel | Before | Direct |
|---|---:|---:|
| First enc-jpn form, cons bytes | 2,255,808 | 192 |
| Second enc-jpn form, cons bytes | 3,862,480 | 440,256 |
| Whole process, cons bytes | 27,849,152 | 21,859,904 |
| Whole process, collections | 8 | 7 |

The two forms together used 92.8% fewer cons bytes. These counts
exclude other heap allocations such as hash entries and bucket arrays.
The second form still computes shifts and comparisons on each pass.

Two CPU 3 runs of 21 randomized cached pairs on the original ports
used the same ordering seed. The [first](babel-direct-pairs.csv)
gave medians of 482.0 and 475.3 ms, median paired ratio 0.9934
(95% bootstrap interval 0.9780–1.0033). The [repeat](babel-direct-repeat.csv)
gave 484.1 and 472.4 ms, ratio 0.9855 (0.9693–1.0040). Neither
interval excludes 1.0. [Five clean pairs](babel-direct-builds.csv)
on CPU 4 with the fixed macro input order above matched all 51
payloads and gave a ratio of 0.999 (range 0.955–1.033).

A [separate CPU 3 comparison](babel-direct-cpu3.csv) includes both
direct links and the resident NCONC registration. On the original
ports EGCL and SBCL had five-run median cached times of 462.7 and
149.1 ms. One clean request each took 12.12 and 1.51 s respectively.

## Native fixnum right shifts

Babel's encoding initializers and the compiler both use ASH. T1 and
T2 now shift tagged fixnums directly and clear the discarded bit.
The Lisp wrapper handles large negative counts before negation.

Against 58fa658 on Linux x86-64, [21 randomized cached pairs](babel-shift-pairs.csv)
on CPU 3 with unmodified ports took 484.6 and 466.4 ms at the median
for ASDF alone. The median paired ratio was 0.9675 (bootstrap 95%
interval 0.9596–0.9814). Including the UTF-8 check gave 488.6 and
470.1 ms (ratio 0.9667, interval 0.9590–0.9805).

[Five clean pairs](babel-shift-builds.csv) on CPU 4 used the fixed
macro input order described above. Median compile-and-load times
were 12.30 and 11.19 s, paired ratio 0.905 (range 0.879–0.939).
All 51 payloads matched after excluding the compiler fingerprint.
Other build and test jobs ran concurrently on separate CPUs.

## Extracting fixnum fields

LDB now uses two bounded shifts and LOGAND. For a focused check on
CPU 6, define the following in each ASDF-ready REPL and time eight
requests for (ldb-test 100000) using alexandria.py's request helper.
Each returned 19481280. Excluding the first request, the median fell
from 18.75 ms at b23ba47 to 3.20 ms. This includes the REPL request.

```lisp
(defun ldb-test (n)
  (let ((sum 0))
    (dotimes (i n) (incf sum (ldb (byte 16 8) i)))
    sum))
```

There was no detectable benefit for cached Babel in [21 pairs on
CPU 3](babel-mask-pairs.csv). The median paired ratio was 0.9997
(bootstrap 95% interval 0.9791–1.0186), or 0.9995 including the
UTF-8 check (0.9792–1.0188).

A [separate comparison on CPU 3](babel-mask-cpu3.csv) using the
original ports measured median cached ASDF requests of 450.0 ms
for EGCL and 150.0 ms for SBCL in five fresh processes each.
The single empty-cache requests took 10.99 s and 1.51 s.

[Five CPU 4 clean pairs](babel-mask-builds.csv) with fixed macro
order matched all 51 normalized payloads. The paired ratio was
0.985 (range 0.965–0.992). Times drifted down across trials for
both binaries, so the small difference warrants caution.

## Cached load after native shifts

Repeat the request probe above at f485c72 with CPU 6 and add
`--actions --initializers` to instrument.py. The [exclusive phase
times](babel-refresh-time.csv) and [collection records](babel-refresh-gc.csv)
cover a clean build and three cached processes. Each process verified
the UTF-8 conversion. All 51 cached files kept their timestamps.

| Cached request, exclusive group | Median ms |
|---|---:|
| Fourteen ASDF call sites listed above | 173.97 |
| GC inside and outside native LOAD | 101.34 |
| Materialize literal graphs | 64.12 |
| Check Core instructions | 56.19 |
| Decode metadata | 55.14 |
| EXECUTE including init and jpn subgroups | 32.50 |
| Install native code | 28.00 |
| Other action kinds (action_ prefix) | 22.06 |
| Preflight native code | 18.67 |
| Resolve links | 2.56 |
| Entire request including remaining phases | 587.94 |

Sum within each process before taking medians. The four subsequent
verification forms took 11.90 ms combined. CPU 6 with probes is slower
than the CPU 3 benchmark. These are attribution measurements and cannot
be subtracted directly from the 450 ms result. In particular, the
SBCL FOP stream described above does not rebuild a second compiler
representation for promotion. EGCL spends more time reconstructing
and validating graphs than resolving calls. Keep verification and
measure reducing intermediate work in the Core pass.

### Doubling nursery budgets

In a second archive change the compiler cons minimum in heap.rs from
4 to 8 MiB per semispace and COMPILER_NURSERY in heap/objects.rs from
8 to 16 MiB. Repeat the same [phase probe](babel-yprof-time.csv) and
[GC probe](babel-yprof-gc.csv). The original first three collections
followed cons exhaustion and the final four crossed the object threshold.
All occurred during LOAD-SYSTEM. Neither cached variant ran a major GC.

| Measurement | Original | Doubled |
|---|---:|---:|
| Cached collections | 7 | 3 |
| Median cached GC total | 101.34 ms | 86.42 ms |
| Median longest cached collection | 28.03 ms | 39.97 ms |
| Clean collections including majors | 127 | 62 |
| Clean request GC | 1.91 s | 1.87 s |
| Peak RSS, clean | 308676 KiB | 350444 KiB |
| Median peak RSS, cached | 143344 KiB | 155516 KiB |

[Peak RSS](babel-nursery-rss.csv) used GNU time -f %M around each
uninstrumented executable in babel.py on CPU 5. On CPU 3 the
[21 randomized pairs](babel-nursery-pairs.csv) gave a cached ratio
of 0.9787 (bootstrap 95% interval 0.9760–0.9903). Median readiness
rose from 93.13 to 98.25 ms. Including readiness and first use,
the median paired ratio was 0.9992. Keep the existing defaults given
the extra memory, longer cached pauses and negligible end-to-end gain.

## Walking Core operand edges directly

The loader now classifies operand roles once per distinct opcode
node. It validates simple operands in place. It still uses the
shared decoder for packet combinations, repeated destinations and
other roles requiring additional checks. All graphs are checked
before the first load action runs.

With the same [CPU 6 probe](babel-core-walk-time.csv), median time
in request.core for 779 actions fell from 56.19 to 39.33 ms across
three cached processes. The overall instrumented median rose from
587.94 to 593.60 ms with more time in GC. Use the separate
[21 randomized release pairs on CPU 3](babel-core-walk-pairs.csv)
against f485c72 to estimate the effect on the full request. Cached
medians were 452.25 and 442.21 ms, paired ratio 0.9725 (bootstrap
95% interval 0.9613–0.9898). Including first use gave 455.67 and
445.93 ms, ratio 0.9726 (0.9617–0.9900).

The original ports produced slightly different cache sizes. One
separate CPU 4 pair with the fixed macro order above gave identical
payloads for all 51 files after excluding the compiler fingerprint.
That pair alone cannot establish a change in compilation speed.

## Standard packages during symbol resolution

Each world keeps the identities of COMMON-LISP and KEYWORD for access
checks. The cross-compiler uses its own private CL package. The resident
compiler uses the image's CL package. Every action still resolves its
named packages and calls FIND-SYMBOL so a spelling can acquire a new
meaning after an earlier action.

Repeat the CPU 6 request probe at d31542e and with this change, using
the current instrument.py with `--literals` in addition to the previous
flags. The [three cached samples](babel-literals.csv) per executable
each cover 779 graphs and 19,947 calls to TARGET-SYMBOL. These are
exclusive timers. The lookup row includes timer overhead per interned
symbol, so compare like probes across builds.

| Median phase, ms | d31542e | Package identities |
|---|---:|---:|
| Symbol resolution | 29.67 | 23.13 |
| Remaining construction including tables and numeric values | 29.39 | 31.25 |
| Connect pairs and vectors | 13.76 | 13.83 |

[Five CPU 4 clean pairs](babel-packages-builds.csv) with fixed macro
order produced identical normalized payloads across all 51 files.
Median ASDF compile-and-load times fell from 11.86 to 10.28 s. The
paired median ratio was 0.880 (range 0.833–0.946). Other builds and
probes ran concurrently on separate CPUs.

On the original ports, [21 cached CPU 3 pairs](babel-packages-pairs.csv)
gave a median paired ratio of 0.9827 (bootstrap 95% interval
0.9646–1.0033), or 0.9805 including first use (0.9644–1.0021).
An [isolated repeat](babel-packages-repeat.csv) with the same order
seed gave cached medians of 423.65 and 414.04 ms, ratio 0.9749
(0.9688–0.9855). Including first use gave 427.07 and 417.10 ms,
ratio 0.9749 (0.9682–0.9849). Only the repeat excludes 1.0.

### Standard operators in the compiler

STANDARD-NAME can look up a known CL spelling directly in the current
world's CL package and check the external status. NIL is external and
must return one value. A missing name must never be interned. The
front end uses the same package for standard function identity tests.

Against e57c16f, [21 release pairs](babel-stdname-pairs.csv) on CPU 3
using the original ports gave cached medians of 444.92 and 441.32 ms.
The median paired ratio was 0.9836 (bootstrap 95% interval
0.9745–0.9984). Including the UTF-8 check gave 448.02 and 444.55 ms,
ratio 0.9830 (0.9745–0.9984).

A [separate CPU 3 run](babel-stdname-cpu3.csv) timed the original
ports in EGCL and SBCL. Cached medians across five fresh processes
each were 439.24 and 151.34 ms. The single empty-cache requests
took 9.57 and 1.54 s respectively. Both produced 51 files.

[Five CPU 4 clean pairs](babel-stdname-builds.csv) with fixed macro
order matched all 51 normalized payloads. The medians were 10.11
and 9.61 s, paired ratio 0.966 (range 0.934–0.980). Times drifted
down during the series. Other jobs ran on separate CPUs.

## Planning, file stamps and physical filenames

Repeat the CPU 6 request probe from 79c5764 and with the pathname
change, adding `--planning` to instrument.py. The [selected exclusive
phases](babel-planning.csv) cover three cached processes per build.
The cache read timer preserves both GETHASH values. The applicability
timer counts calls from %DISPATCH throughout LOAD-SYSTEM, including
calls outside planning. With almost 50,000 markers its overhead may
be substantial. Use release pairs for end-to-end comparisons.

| Median time, ms | Calls per request | Before | After |
|---|---:|---:|---:|
| Select applicable methods and check arguments | 49,225 | 36.99 | 38.12 |
| Output query inside NEEDED-IN-IMAGE-P | 441 | 21.96 | 23.73 |
| ASDF session cache reads including key hashing | 2,643 | 3.47 | 3.71 |
| ASDF session cache writes | 886 | 1.44 | 1.57 |
| Resolve symlinks for stamp keys | 237 | 23.25 | 13.41 |
| Make stamp paths absolute | 237 | 1.50 | 1.65 |
| Convert to namestring | 237 | 0.78 | 0.80 |
| SAFE-FILE-WRITE-DATE | 108 | 2.90 | 2.34 |

Summing the three normalization phases within each process gave
25.50 and 15.88 ms at the median. Ordinary Unix filenames now skip
the output stream for quoting, and absolute physical filenames can
use private pathname text directly. Public NAMESTRING still copies.
The kernel still resolves symlinks on every request.

For an independent workload check, use the SBCL environment from
babel.py on CPU 6. After requiring bundled ASDF 3.3.1, evaluate
the following, load tests/asdf/babel.lisp and call SB-PROFILE:REPORT.
Use an empty home and then three fresh processes reusing that home.

```lisp
(sb-profile:profile asdf/plan:needed-in-image-p
                    asdf/session:normalize-namestring
                    asdf/session:compute-file-stamp
                    asdf/session:consult-asdf-cache
                    asdf/session:get-file-stamp
                    asdf/action:output-files
                    uiop/filesystem:safe-file-write-date)
```

All three cached SBCL runs also reported 441 needed checks, 2,643
cache consultations, 237 normalizations and 108 date queries, with
51 unchanged files. SB-PROFILE reported 0.004 s for normalization
in each run. Profiler accounting and ASDF versions differ. In
particular CONSULT-ASDF-CACHE can run a thunk on a miss, so its
time cannot be compared directly to the GETHASH timer.

[21 randomized CPU 3 release pairs](babel-path-pairs.csv) gave
cached medians of 451.28 and 422.35 ms, median paired ratio 0.9389
(bootstrap 95% interval 0.9339–0.9475). Including first use gave
454.54 and 425.51 ms, ratio 0.9394 (0.9346–0.9475).
A [separate comparison](babel-path-cpu3.csv) on the original ports
gave cached medians of 406.49 ms for EGCL and 151.20 ms for SBCL
over five processes each. Single clean requests took 9.39 and 1.70 s.

[Five fixed-order clean pairs](babel-path-builds.csv) on CPU 4
matched all 51 payloads after fingerprint normalization. The medians
were 9.58 and 9.29 s, paired ratio 0.957 (range 0.929–0.991).
Both builds sped up over the series. Concurrent tests used other CPUs.

## Separating FASL loading from the surrounding request

Repeat the three-loader commands above on CPU 3. The [release runs](babel-load-three.csv)
use EGCL at d53cf4a (same runtime as 906d5df), SBCL 2.6.10 and the
same Evergreen 0.0.11 saved image identified above. All passed the UTF-8
check and reused 51 unchanged files. Each clean result is one observation.

| Implementation | Clean request | Median of five cached requests |
|---|---:|---:|
| EGCL | 9.10 s | 392.58 ms |
| SBCL | 1.46 s | 148.18 ms |
| Evergreen bytecode | 2.06 s | 965.33 ms |

Use separate instrumented runs to locate the difference. Both boundaries
start with an open stream and include initialization. EGCL has consumed
the first byte. SBCL's LOAD-AS-FASL runs LOAD-FASL-GROUP repeatedly until
EOF. The probe wraps the outermost call so nested loads count once in
elapsed time. SBCL's internal real-time clock ticks in roughly 1 ms
steps here, so use the sums across files.

| Cached request, median | [EGCL, three runs](babel-load-egcl.csv) | [SBCL, five runs](babel-load-sbcl.csv) |
|---|---:|---:|
| Inside the 51 binary loads including GC | 255.83 ms | 68 ms |
| Outside binary loads including GC | 143.02 ms | 83 ms |
| Collections inside / outside loads | 4 / 2 | 0 / 3 |

Sum phases within each process before taking medians. EGCL's request.load
excludes request.gc_load. The latter took 54.19 ms at the median. All
six [collections](babel-load-gc.csv) were minor. SBCL's after-GC hook
ran three times outside LOAD-AS-FASL, with 11.33 ms of GC CPU time over
the request. EGCL reports elapsed time. The clean requests had 126 and
15 collections respectively. The gap inside the binary loaders persists
even excluding EGCL's collector (201.64 ms versus 68 ms). The clean
request difference lies mostly outside the 51 loads.

The extended --layout report counts 1,056 distinct flat Core vectors
across 1,056 bodies. Their records take 1,460,068 bytes on disk.
727,294 narrow and 50 wide edges occupy 5,818,752 bytes in tagged
slots, excluding headers and anything they reference. This is payload
accounting, not a measured RSS reduction. None of these vectors are
reachable after disconnecting Core. Of 125,209 distinct edge targets
counted by action-local ID, 2,466 remain reachable, including 1,989
small integers, six symbol descriptions and 471 symbol dictionary
references. A deferred decoder must preserve the symbol identities
resolved at load time, even if package bindings change before promotion.

Run the probes in addition to the release comparison. The SBCL rows
come from BABEL-PROBE lines in order, starting with the clean request.
The EGCL load-only probe keeps polls and code installation in their
enclosing scopes. The collector timer starts after root enumeration.

```sh
taskset -c 3 python3 bench/fasl/babel.py --sbcl-profile sbcl 2>build/sbcl-load.log
grep '^BABEL-PROBE ' build/sbcl-load.log
lab=$(mktemp -d "$PWD/build/loadonly.XXXXXXXX")
git archive HEAD | tar -x -C "$lab"
python3 bench/fasl/instrument.py "$lab" --request --load-only --collections
(cd "$lab" && compiler/bootstrap/build-asdf-repl.sh)
taskset -c 3 python3 bench/fasl/profile.py "$lab" --babel --request \
  --collections "$lab/gc.csv" >"$lab/time.csv"
python3 bench/fasl/collections_report.py egcl="$lab/gc.csv"
```

## Compact Core operands in schema 3

Compare 933dddf and schema 3 using the original pinned ports. Use
loader_pair.py --babel on CPU 3, with a release ASDF image from each
clean archive, then loader_report.py. Every cached process reused 51
unchanged files and verified the UTF-8 round trip. Rebuild caches
when changing schemas. The primitive version also changed to 47.

| Measurement | Schema 2 | Schema 3 |
|---|---:|---:|
| Cache bytes | 14,394,938 | 14,134,070 |
| Core-only graph bytes | 1,991,123 | 1,730,841 |
| Instruction payload including dictionary slots | 5,818,752 B | 1,635,928 B |
| Median cached peak RSS | 146,764 KiB | 141,296 KiB |
| Median clean peak RSS | 305,484 KiB | 299,560 KiB |

The --layout probe found 727,344 packed words in all 1,056 bodies.
The instruction payload counts 1,454,688 octets and 181,240 bytes of
dictionary slots. It excludes object headers, the pair and referents.
The same 477 symbol entries remain reachable from outside Core.

[Five CPU 4 pairs](babel-core16-clean.csv) ran babel.trial under
/usr/bin/time -f %M in a new HOME per build and pair, using Python
Random(2026).sample on [before, after] for each pair. Sample 0 builds
and loads. Sample 1 reuses the same cache from a fresh process.
The clean medians were 9.57 and 9.43 s, paired ratio 0.984 (range
0.957–1.008). This measures the complete empty-cache request, with
no claim of byte equality across schemas. Other tests ran concurrently.

[21 release pairs](babel-core16-pairs.csv) gave cached medians of
397.26 and 400.13 ms, paired ratio 1.0001 (bootstrap 95% interval
0.9981–1.0090). The two clean requests overlapped another CPU 3 job
and are excluded. A [separate 21 pairs](babel-core16-repeat.csv)
gave 413.94 and 411.22 ms, ratio 0.9966 (0.9775–1.0035).
Including first use in that repeat gave 416.99 and 414.21 ms, ratio
0.9970 (0.9778–1.0034). Keep this change for the measured space
savings. Neither trial establishes faster cached loads.

The first prototype expanded tokens into a shared scratch vector for
validation and used a hash lookup per opcode. Its paired ratio was
1.0414 (1.0353–1.0471). Bounded byte copies and private keyword
caches alone still gave 1.0187 (1.0045–1.0368). Preflight now reads
tokens in place and uses addition for byte offsets. T1 currently
lowers multiplication to a general helper even for a factor of two.

A [fresh implementation comparison](babel-core16-cpu3.csv) gave cached
medians of 418.55 ms for EGCL and 152.86 ms for SBCL. The single clean
requests took 9.44 and 1.55 s. The loader still needs substantial work.

Repeating the [load-only probe](babel-core16-load.csv) above on CPU 3
still reported four collections in the loader and two outside it.
The [collection totals](babel-core16-gc.csv) include 42,040,736 bytes
of variable object allocation and 18,911,184 bytes of cons allocation
through the final collection of each cached process. These had been
46,286,288 and 18,097,088 bytes. Short-lived dictionary and validation
objects partly offset the smaller retained representation.

## Share validation contracts across actions

The schema 3 Babel cache contains 143,263 instructions in 1,056 bodies.
Count distinct opcodes per body and sum to get 13,186. Group by file
instead and the sum falls to 1,158. For each packed instruction, read
the token after the site ID, subtract 32768 and follow that dictionary
edge. Resolve tag 18 to the earlier symbol spelling in the file before
counting. COPY, CONS and SYMBOL account for 44,376, 27,468 and 18,566
instructions respectively.

The loader now caches the contract on each file-local keyword record.
An experimental EQ hash table on the same records gave an inconclusive
paired ratio of 0.9804 (bootstrap 95% interval 0.9705–1.0040).
Using the existing records also removes a temporary vector per body.
The wire format and symbol resolution order are unchanged.

Use loader_pair.py --babel and loader_report.py on CPU 3 with f47d795
as the baseline. Each comparison uses 21 randomized pairs, verifies
51 unchanged files per process and checks both UTF-8 directions.

| Cached load | Before, ms | After, ms | Median ratio and bootstrap 95% interval |
|---|---:|---:|---:|
| [Shared contracts](babel-opcode-pairs.csv) | 412.84 | 399.41 | 0.9686 (0.9651–0.9710) |
| [Repeat](babel-opcode-repeat.csv) | 422.16 | 412.46 | 0.9762 (0.9646–0.9931) |
| [Including adjustable input fix](babel-opcode-final.csv) | 438.74 | 427.42 | 0.9770 (0.9572–0.9874) |

The last comparison including first use gave 441.97 and 430.80 ms,
ratio 0.9769 (0.9580–0.9874). Trials ran alongside tests on other CPUs.
A [separate run](babel-opcode-cpu3.csv) with that build gave medians of
389.48 ms for EGCL and 149.33 ms for SBCL. Single empty-cache requests
took 9.35 and 1.49 s.

The [phase probe](babel-opcode-phases.csv) used instrument.py from
each revision with --request --collections --literals on CPU 6 before
the adjustable input fix. Median Core preflight fell from 53.01 to
35.13 ms. Decode rose from 47.98 to 51.22 ms. The new keyword timer
was previously included in lookup. Median collector time in the loader
rose from 91.75 to 112.80 ms in these instrumented processes. The
release pairs above measure the net effect without timer overhead.
[Five clean pairs](babel-opcode-builds.csv) using the fixed-order
mapping control on CPU 4 matched all 51 normalized payloads. Medians
were 10.14 and 10.01 s. The range of paired ratios (0.976–1.052)
does not establish a compilation speedup.

## Checked fixnum multiplication (primitive 48)

Compare release ASDF images from 61112b1 and the checked product on
Linux x86-64. Both use the addition-based offsets in Core preflight.
The public Lisp function still handles optional and rest arguments.

[Isolated loop](babel-mul-kernel.csv) on CPU 3, one process per image.
Define LEFT as below and RIGHT with the factors reversed. Warm both
with n=10000. Use alexandria.request for nine pairs per operand order,
LEFT then RIGHT, drawing build order from Random(2026).sample on
[before, after] for each pair. Check 999999000000 on every timed call.

```lisp
(defun left (factor n)
  (let ((sum 0))
    (dotimes (i n sum) (incf sum (* factor i)))))
(left 2 1000000)
```

| Median elapsed, ms | Before | After | Paired after/before range |
|---|---:|---:|---:|
| Factor on left | 399.54 | 48.64 | 0.117–0.128 |
| Factor on right | 139.20 | 47.56 | 0.335–0.366 |

The old loop visited bits of the right operand. The difference between
operand orders nearly disappears with hardware multiplication.

[21 cached pairs](babel-mul-pairs.csv) using loader_pair.py --babel on
CPU 3 gave 410.14 and 407.09 ms, paired median ratio 0.9843 (bootstrap
95% interval 0.9760–0.9964). Including the UTF-8 check gave 413.27 and
410.40 ms, ratio 0.9850 (0.9761–0.9962). [Five clean pairs](babel-mul-clean.csv)
using the schema 3 CPU 4 protocol gave 9.41 and 9.28 s, ratio 0.981
(range 0.965–1.011). These include loading. The clean results do not
establish a compilation speedup. Tests ran concurrently on other CPUs.

[Separate CPU 3 comparison](babel-mul-cpu3.csv) using babel.py gave
cached medians of 403.63 ms for EGCL and 151.38 ms for SBCL across
five fresh processes each. Single clean requests took 9.31 and 1.58 s.
All runs built or reused 51 FASLs and passed the UTF-8 checks.

## String literals without intermediate scalar vectors

Compare release ASDF images from 9d6d307 and the direct string codec
on Linux x86-64. One Babel build contained 746 tag 5 strings and
41,656 characters. Count tag 5 records from layout.records and sum
(record size minus five) divided by four. Direct decoding removes
333,248 bytes of temporary tagged vector payload on this input.
That calculation excludes headers and does not measure peak RSS.

[The string probe](text_pair.py) compiles a function returning 65,536
characters, verifies identical payloads, removes the sources and
times LOAD through first use in fresh processes. The last four
characters test Latin-1, Greek, a supplementary scalar and a return
to ASCII. Run on CPU 5 and pass the CSV to loader_report.py. The
check is inside the request. Each row below uses 21 randomized pairs
and a bootstrap 95% interval for the paired median ratio.

| Workload | Before, ms | After, ms | Ratio and interval |
|---|---:|---:|---:|
| [String probe](babel-text-first.csv) | 4.188 | 2.912 | 0.6990 (0.6767–0.7165) |
| [String probe repeat](babel-text-kernel.csv) | 3.960 | 2.790 | 0.7051 (0.6935–0.7213) |
| [Cached Babel](babel-text-pairs.csv) | 403.97 | 401.44 | 0.9921 (0.9786–1.0027) |
| [Cached Babel repeat](babel-text-repeat.csv) | 403.75 | 406.03 | 1.0028 (0.9834–1.0232) |

Babel uses loader_pair.py --babel on CPU 3. Adding the UTF-8 check
gave ratios of 0.9921 (0.9786–1.0032) and 1.0032 (0.9848–1.0222).
[Five clean pairs](babel-text-builds.csv) on CPU 4 with fixed mapping
order matched all 51 normalized payloads. Medians were 9.41 and
9.48 s, paired ratio 1.013 (range 0.973–1.022). Other tests ran
concurrently on separate CPUs. The large literal benefits directly.
Neither Babel workload establishes a speedup.

## Keep native code in octet vectors

Compare release ASDF images from 70b3707 and the unboxed writer on
Linux x86-64. INSTALL-COLD-HELPER used to copy every byte of a T1
object to a tagged word, including for temporary helpers. The resident
compiler can install a bounded slice of the original object directly.
The FASL writer can also retain the original object and copy it into
the final output in blocks of at most 4096 bytes. Adjustable metadata
buffers still need a fallback that respects the fill pointer.

[Five clean pairs](babel-unboxed-isolated.csv) with fixed mapping
order on CPU 3 gave medians of 9.37 and 9.20 s. All 51 normalized
payloads matched in every pair. The median paired ratio was 0.979
(range 0.955–0.986). Discard the earlier CPU 4 timing run because
the RSS probe shared its CPU halfway through. [Three RSS pairs](babel-unboxed-clean.csv)
using the original ports and the schema 3 GNU time protocol on CPU 4
gave median peak memory of 298,868 and 261,788 KiB for clean requests.
Use only the memory column in those samples.

[21 cached pairs](babel-unboxed-pairs.csv) on CPU 3 with loader_pair.py
--babel gave 404.59 and 407.02 ms, paired ratio 1.0023 (bootstrap 95%
interval 0.9930–1.0144). Including the UTF-8 checks gave 407.81 and
410.04 ms, ratio 1.0028 (0.9928–1.0142). Cached time is inconclusive.

## Compact native fixups and continuation records

Compare Linux x86-64 release ASDF images from fa5c474 and the
five-byte record writer. The original Babel ports produced 51
files totaling 14,129,401 and 11,873,840 bytes respectively. The
layout probe found 1,339,873 bytes of fixups and 1,081,399 bytes
of states, down from 2,561,520 and 2,115,600. Text remained
5,750,242 bytes and call words remained 133,204 bytes. The macro
mapping order can change graph size independently of native code.

Use loader_pair.py --babel on CPU 3 and loader_report.py on each
CSV. Each comparison uses 21 randomized pairs, checks all cache
timestamps and verifies both UTF-8 conversions. Intervals are
bootstrap 95% intervals for the paired median after/before ratio.

| Cached Babel | Before, ms | After, ms | Ratio and interval |
|---|---:|---:|---:|
| [Load](babel-records-pairs.csv) | 388.86 | 358.93 | 0.9212 (0.9163–0.9315) |
| Including first use | 391.81 | 361.74 | 0.9215 (0.9164–0.9320) |
| [Repeat](babel-records-repeat.csv) | 405.16 | 376.20 | 0.9285 (0.9185–0.9410) |
| Including first use | 408.28 | 379.33 | 0.9291 (0.9183–0.9411) |

[Five clean pairs](babel-records-control.csv) with fixed mapping
order on CPU 4 used build_pair.py --expand-records. The script
validates each length and checksum, expands the compact triples,
rebuilds section lengths and compares all 51 payloads including
text and metadata. Every pair matched. Clean medians were 9.28
and 9.08 s, paired ratio 0.983 (range 0.972–0.997). Other builds
and tests ran concurrently on separate CPUs.

A [separate CPU 3 comparison](babel-records-cpu3.csv) using babel.py
on the original ports gave five-process cached medians of 381.23 ms
for EGCL and 156.33 ms for SBCL. Single clean requests took 9.09 and
1.56 s. All timings exclude executable startup.

## T1 frame clearing

Compare 73847b5 with paired stores and bulk clearing on Linux x86-64.
The original cache contained 5,750,242 bytes of text. Across the 1,056
bodies, objdump showed 88,997 stores in the runs of MOV RAX to
RBP-relative homes following XOR EAX,EAX at entry. These seven-byte
stores occupied 622,979 bytes. Count each run by matching 31 C0
followed by consecutive 48 89 85 disp32 instructions in the EGC1 text.
The new cache contained 5,328,632 bytes of text. Both builds had
1,339,873 bytes of fixups and 1,081,399 bytes of states. The original
ports allow some graph variation with macro expansion order.

For example, in Babel's src/strings.fasl, CHECK-VECTOR-BOUNDS uses a
192-byte frame. T1 saves three arguments, clears one unpaired home,
then uses XORPS and ten MOVUPS stores. The whole body fell from 1,627
to 1,542 bytes. STRING-TO-OCTETS fell from 6,821 to 6,397 bytes.
For comparison, after ASDF loading the same ports, SBCL DISASSEMBLE
reported 206 and 3,351 bytes respectively. The former saves the
binding stack pointer and prepares a LENGTH call with no loop over
tagged homes. SBCL's published instruction ranges and EGCL's complete
entry and error paths have different boundaries. See the [entry
benchmark](../calls/README.md#t1-frame-initialization-on-linux-x86-64)
for timing isolated from file loading.

On CPU 3, loader_pair.py --babel checked all 51 cache timestamps and
both UTF-8 conversions. Each comparison uses 21 pairs. Intervals are
bootstrap 95% intervals of the paired median after/before ratio.

| Cached Babel | Before, ms | After, ms | Ratio and interval |
|---|---:|---:|---:|
| [Load](babel-frame-pairs.csv) | 361.24 | 353.52 | 0.9631 (0.9596–0.9746) |
| Through first use | 364.10 | 356.22 | 0.9630 (0.9595–0.9737) |
| [Repeat](babel-frame-repeat.csv) | 402.38 | 397.36 | 0.9889 (0.9678–0.9980) |
| Through first use | 405.49 | 400.36 | 0.9891 (0.9675–0.9987) |

[Five clean pairs](babel-frame-clean.csv) on CPU 4 with the original
ports and the schema 3 GNU time protocol gave median compile-and-load
times of 9.42 and 8.99 s, paired ratio 0.952 (range 0.927–0.954).
Peak clean RSS fell from 260,552 to 250,196 KiB. Other tests ran
concurrently on separate CPUs. A [separate CPU 3 run](babel-frame-cpu3.csv)
of babel.py gave five-process cached medians of 382.08 ms for EGCL
and 155.88 ms for SBCL. Single clean requests took 9.01 and 1.60 s.

Repeating the load-only probes sequentially on CPU 3 separates cached
LOAD-SYSTEM from the first UTF-8 check. In all three [EGCL processes](babel-frame-load.csv)
five collections occurred during the request and a sixth during first
use. All were [minor collections](babel-frame-gc.csv). Sum phases per
process before taking medians. The request spent 43.81 ms elapsed
in GC, including 34.39 ms inside the 51 binary loads. First use spent
another 22.52 ms in GC. The clean request collected 119 times,
including one major collection, taking 829 ms of request time.

In five [SBCL processes](babel-frame-sbcl.csv) the cached request
collected three times, all outside LOAD-AS-FASL, taking 10.74 ms
of GC CPU time at the median. The clean request collected 15 times
and used 243 ms of GC CPU time. The SBCL probe ends before first use.
Even excluding collection, EGCL spent 173 ms in the binary loader
versus 66 ms for SBCL. Use the release rows above for total times.

## Fixed operand shapes during Core validation

Compare 781aaa3 and the fixed role checks on Linux x86-64. The
file-local opcode cache classifies contracts with two homes, three
homes, or one destination and an immediate. These include COPY, CONS
and SYMBOL. Every token still passes dictionary validation, including
opaque immediates. No changes to IR storage or the wire format.

Using instrument.py --request and profile.py --babel --request on
CPU 5, the median time to check Core across 779 actions fell from
[27.77 ms](babel-roles-before.csv) to [18.05 ms](babel-roles-after.csv)
in three cached processes per build. Separate release runs on CPU 3
used loader_pair.py --babel with 21 pairs each on the original ports.
Each cached process reused 51 files and checked both UTF-8 conversions.
Intervals are bootstrap 95% intervals of the median paired ratio.

| Cached request | Before, ms | After, ms | Ratio and interval |
|---|---:|---:|---:|
| [Load](babel-roles-pairs.csv) | 371.39 | 358.92 | 0.9762 (0.9525–0.9835) |
| Through first use | 374.20 | 361.60 | 0.9765 (0.9527–0.9838) |
| [Repeat](babel-roles-repeat.csv) | 380.85 | 373.61 | 0.9902 (0.9604–1.0068) |
| Through first use | 383.82 | 376.53 | 0.9906 (0.9607–1.0071) |

The repeat is inconclusive for total time. [Five clean pairs](babel-roles-clean.csv)
on CPU 4 using build_pair.py with the fixed mapping order matched
all 51 normalized payloads in every pair. Clean medians were 8.39
and 8.42 seconds, paired ratio 0.995 (range 0.927–1.027). Other
builds and tests ran on separate CPUs. No compilation win established.

## Resolving repeated keyword literals

Compare Linux x86-64 release ASDF images against b1144fc. Replacing
DESTRUCTURING-BIND on trusted graph nodes with three field reads
gave [a paired ratio](babel-destructure-pairs.csv) of 1.0001
(0.9903–1.0056). Discard that change. Instead, look up keyword names
in the existing per-world registry. Reuse an entry only when the
symbol still belongs to that world's keyword package. Imports, misses
and detached entries take the ordinary target symbol path. Other
packages still require full lookup after earlier load actions.

Use loader_pair.py --babel on CPU 3 with the original ports. Each run
uses 21 randomized pairs with bootstrap 95% intervals for the paired
median ratio. Each process checks 51 timestamps and both UTF-8
conversions. Timed requests exclude startup and shutdown.

| Cached request | Before, ms | After, ms | Ratio and interval |
|---|---:|---:|---:|
| [Load](babel-keyword-pairs.csv) | 339.51 | 334.96 | 0.9910 (0.9828–0.9983) |
| Through first use | 342.22 | 337.80 | 0.9907 (0.9829–0.9986) |
| [Repeat](babel-keyword-repeat.csv) | 355.07 | 351.13 | 0.9844 (0.9727–1.0029) |
| Through first use | 357.76 | 354.07 | 0.9847 (0.9732–1.0039) |

The repeat includes parity. In a separate [babel.py comparison](babel-keyword-cpu3.csv)
on CPU 3, median cached requests over five processes took 355.96 ms
on EGCL and 160.21 ms on SBCL. Including first use gave 358.83 and
161.21 ms. Single clean requests took 8.55 and 1.61 seconds.

Run instrument.py --request --literals from each revision on an
isolated copy and use profile.py --babel --request on CPU 5. Median
time for 10,741 keyword resolutions in three cached requests fell
from [8.03 ms](babel-keyword-before.csv) to [5.03 ms](babel-keyword-after.csv).
[Five clean pairs](babel-keyword-clean.csv) with build_pair.py and fixed
mapping order on CPU 4 matched all 51 normalized files. Clean medians
were 8.43 and 8.62 seconds, paired median ratio 0.999 (range
0.979–1.054). Tests and builds ran concurrently on separate CPUs.
No clean speedup established.

## Reuse native object verification during installation

Compare 965571f to the bounded preflight queue on Linux x86-64. Both
run the complete EGC1 verifier on every native object before the first
action. A hit transfers the decoded records once, after comparing the
entire object with its saved bytes. This includes relocations, call
maps, state records and text. Linkage and pool checks still run with
the values available when the action executes.

The [first trial](babel-preflight-small.csv) kept a prefix of 256
objects or 1 MiB per arena and reused 639 bodies. [Increasing the
limits](babel-preflight-large.csv) to 512 and 4 MiB gave 722 hits.
A separate count of EGC1 payloads found at most 249 objects in a
file (strings.fasl) and at most 2,301,075 bytes (enc-unicode.fasl).
Load actions can install live compiler output between file objects.
A queue that consumes its head on every install loses the remaining
prefix on the first such mismatch. Checking offsets before consuming
and using limits of 256 and 3 MiB gave 1,056 hits out of 1,056 on
each clean and cached request. Larger files can still load.

Run instrument.py --request --literals in disposable copies of each
revision, adding --reuse on the new build. Use profile.py --babel
--request on CPU 5. The nested reuse timer counts hits and covers
their linking. Add it back into the exclusive install time, which
also includes 52 live installations. Sum within a process before
taking medians over three cached processes.

| Median ms | [Before](babel-keyword-after.csv) | [After](babel-preflight-phases.csv) |
|---|---:|---:|
| Native preflight | 14.63 | 17.33 |
| Installation including reused entries | 22.13 | 9.20 |
| Both phases | 36.82 | 26.87 |

Release runs used loader_pair.py --babel on CPU 3 with the original
ports. Each run checks 51 unchanged files and both UTF-8 conversions
in 21 randomized pairs. Intervals are bootstrap 95% intervals of the
median paired ratio.

| Cached request | Before, ms | After, ms | Ratio and interval |
|---|---:|---:|---:|
| [Load](babel-preflight-pairs.csv) | 348.78 | 339.01 | 0.9722 (0.9566–0.9789) |
| Through first use | 351.55 | 341.80 | 0.9723 (0.9574–0.9794) |
| [Repeat](babel-preflight-repeat.csv) | 346.75 | 338.21 | 0.9735 (0.9612–0.9880) |
| Through first use | 349.50 | 340.90 | 0.9743 (0.9614–0.9881) |

[Five pairs](babel-preflight-rss.csv) using babel_rss.py BEFORE AFTER
on CPU 4 ran each process under GNU time. Median peak RSS went from
128,640 to 129,372 KiB on cached loads and 261,228 to 261,240 KiB on
clean builds. The clean request took 8.42 and 8.46 s, paired median
ratio 0.981 (range 0.969–1.021). No clear compilation speedup. Other
tests ran on separate CPUs.

In a separate [babel.py comparison](babel-preflight-cpu3.csv) on
CPU 3 the five-process cached median was 330.95 ms for EGCL and
151.20 ms for SBCL. Through first use the medians were 333.66 and
152.10 ms. Single empty-cache requests took 8.27 and 1.50 s.

## T1 code buffer growth on x86-64 Linux

Compare e8e7825 with the Lisp emitter reserving space once per group.
Use build_pair.py BEFORE AFTER on CPU 4 with the fixed mapping order
described above. All [five randomized pairs](babel-codebuf-clean.csv)
matched across 51 files after removing the build fingerprint. Clean
ASDF request medians fell from 8610 to 8289 ms. The median paired
ratio was 0.947 (range 0.923–0.989). These are small samples with
other tests running on separate CPUs.

With the original ports, run loader_pair.py --babel BEFORE AFTER on
CPU 3 and loader_report.py on each CSV. The [first 21 cached pairs](babel-codebuf-pairs.csv)
gave 321.49 to 317.27 ms, paired median ratio 0.9873 (bootstrap 95%
interval 0.9762–0.9984). The [repeat](babel-codebuf-repeat.csv) gave
340.14 to 340.10 ms, ratio 1.0029 (0.9875–1.0173). No consistent
effect on cached loading.

Repeat the three babel.py commands above on CPU 3 in ASDF-ready
processes. Each [release run](babel-codebuf-cpu3.csv) checks both
UTF-8 conversions. The clean column includes compilation and loading.
The cached column is the median of five subsequent fresh processes.

| Implementation | Clean, one run | Cached | Bytes in 51 files |
|---|---:|---:|---:|
| EGCL | 8.42 s | 329.97 ms | 11,451,371 |
| SBCL | 1.53 s | 157.11 ms | 1,883,146 |
| Evergreen bytecode | 2.01 s | 994.89 ms | 2,633,824 |

Separate instrument.py --request --collections and profile.py --babel
--request --collections runs on CPU 5 show 1,639 clean emissions taking
[3.147 s](babel-codebuf-before.csv) and [2.968 s](babel-codebuf-final.csv).
GC elapsed time rose from 0.893 to 1.067 s in those single observations.
The final cached request had five collections, three inside binary
loads and two outside, taking 43.9 ms combined at the median of three
requests. Sum request.gc_load and request.gc_other per process. The
779 actions took 31.5 ms to decode and 32.4 ms to materialize literals
at the phase medians. Code installation took 9.2 ms across 1,108 bodies.

Run babel.py --sbcl-profile sbcl on CPU 3. The [SBCL probe](babel-codebuf-sbcl.csv)
counted 15 collections during the clean request and three in each
cached request, all outside LOAD-AS-FASL. Median cached GC CPU time
was 11.2 ms. EGCL measures elapsed time, so these timers cannot be
subtracted directly. SBCL spent 68 ms inside the 51 binary loads,
including initialization. Its direct code reads and shared FOP table
make the intermediate metadata and literal graphs in EGCL worth
investigating. File size alone does not predict load time here.

## Using decoded vectors directly

Compare the x86-64 Linux release image at 3a8f8b3 with a decoder
that stores general vectors, bit vectors and strings in the EMG1
node table directly. Count record[0] from layout.records on the
51 cached files. Tags 15, 6, 5 and 11 occur 9,230, 9, 764 and 0
times respectively in the measured cache. Avoiding a two-cons list
per record removes 20,006 cons allocations (320,096 bytes). The
wire format stays identical. One [controlled clean pair](babel-shells-clean.csv)
with build_pair.py --pairs 1 and the sorted mapping order above
matched all files after compiler fingerprint normalization.

Use loader_pair.py --babel BEFORE AFTER on CPU 3 and loader_report.py
on each CSV. Each run checks both UTF-8 directions and 51 unchanged
files in 21 randomized pairs. Exclude startup. Intervals are bootstrap
95% intervals for the median paired ratio. Other jobs ran on separate
CPUs and absolute times varied.

| Cached request | Before, ms | After, ms | Paired ratio and interval |
|---|---:|---:|---:|
| [Load](babel-shells-pairs.csv) | 319.50 | 317.82 | 0.9930 (0.9838–0.9999) |
| Through first use | 321.97 | 320.28 | 0.9928 (0.9841–1.0003) |
| [Repeat](babel-shells-repeat.csv) | 338.30 | 340.56 | 1.0048 (0.9939–1.0215) |
| Through first use | 340.94 | 343.46 | 1.0049 (0.9936–1.0207) |
| [Final source formatting](babel-shells-final.csv) | 319.72 | 317.70 | 0.9908 (0.9861–0.9978) |
| Through first use | 322.17 | 320.26 | 0.9909 (0.9862–0.9980) |

The compiler embeds source text. Rebuilding after reindentation
changes the image, so the last pair of rows repeats the comparison
with the final source. All other measurements precede reindentation.

[Five pairs](babel-shells-rss.csv) under babel_rss.py on CPU 5 gave
median cached peak RSS of 125,976 and 123,220 KiB. Clean medians
were 251,684 and 248,580 KiB, with request times of 8.46 and 8.38 s
(paired ratio 0.990, range 0.903–1.012). Keep the simpler representation
for its allocation savings. Neither timing improvement is established.
In a [separate babel.py comparison](babel-shells-cpu3.csv) on CPU 3
cached medians were 353.75 ms for EGCL and 150.15 ms for SBCL.
Single clean requests took 8.41 and 1.51 s.

### Two discarded integer table encodings

27 tables have 95,574 edges to small integers. In disposable builds
encode these as sorted pairs of unsigned 16-bit words after a test
byte and u32 entry count. Both variants check strict key order and
preserve graph references to the table. One builds the table during
validation. The other stores a checked byte span until the load action.
Both reduced the 11.45 MB cache to about 11.22 MB. Neither improved
paired cached times reliably. Both increased cached peak RSS and GC
time. Retain the original EGF format 3.

Sum decode and materialize per request before taking medians over three
cached requests. Sum gc_load and gc_other the same way. Use the CPU 5
instrument.py and profile.py probes with --request --collections as
above. The two table experiments used CPU 4 for babel_rss.py.

| Variant | Decode + materialize, ms | GC, ms | Cached peak KiB | CPU 3 paired load ratio |
|---|---:|---:|---:|---:|
| [Baseline](babel-codebuf-final.csv) | 63.95 | 43.87 | 125,976 | 1 |
| [Direct vectors](babel-shells-time.csv) | 62.91 | 43.10 | 123,220 | See repeats above |
| [Early table](babel-shells-shortmap-time.csv) | 59.77 | 49.92 | [133,664](babel-shells-shortmap-rss.csv) | [0.9983 (0.9896–1.0047)](babel-shells-shortmap-pairs.csv) |
| [Checked span](babel-shells-spanmap-time.csv) | 61.43 | 52.96 | [134,180](babel-shells-spanmap-rss.csv) | [1.0066 (0.9833–1.0268)](babel-shells-spanmap-pairs.csv) |

## Hash table entries and collection boundaries

Use the probes in this revision on disposable Linux x86-64 source trees
at 87762d0 and with the Lisp hash table change. Use the same pinned
ports and ASDF compiler as the release comparison. For each tree run

```sh
python3 bench/fasl/instrument.py "$lab" --request --collections --census
(cd "$lab" && compiler/bootstrap/build-asdf-repl.sh)
taskset -c 5 python3 bench/fasl/profile.py "$lab" --babel --request \
    --collections "$lab/gc.csv" --census "$lab/census.csv" >"$lab/time.csv"
```

The census records successful FASL opens and collections. The last file
is context, not proof that the file caused a collection. Differences
between adjacent opens include intervening ASDF work. Cumulative bytes
count variable object allocations through Objects::insert, excluding
conses, image mappings and collector copies. Young and promoted columns
count bytes once per evacuated object. Other includes structures,
closures, symbols and doubles. Survivor count and capacity describe the
collector's new address map, excluding promoted objects and conses.

The [previous implementation](babel-flat-before-census.csv) had five
collections per cached request. The last fell during EMG1 decoding in
enc-ksc-5601.fasl, 655,696 object bytes after open. With the discarded
[early table](babel-flat-shortmap-census.csv) and
[checked span](babel-flat-spanmap-census.csv) variants the last
collection still occurred in that file but more objects had survived.
The table below uses all three cached processes per variant. Both
discarded builds used the same probe on CPUs 6 and 8 respectively.
Compare counts across CPUs, not timings.

| Variant | Last collection phase | Surviving variable objects | Map capacity |
|---|---|---:|---:|
| Previous | Decode | 53,506 | 57,344 |
| Early table | Decode | 61,419 | 114,688 |
| Checked span | Materialize | 60,828 | 114,688 |

The two smaller formats crossed a map growth boundary, doubling capacity.
The probe cannot assign the entire observed peak RSS difference to this
resize. With [flat Lisp entries](babel-flat-after-census.csv), no
collection left more than 12,781 variable objects in survivor space.
The largest allocation increase was between opening enc-jpn and enc-gbk.
This interval grew from 4,342,112 to 6,174,528 bytes. Repeated growth
now copies the entry vectors. A sixth collection occurred in strings.fasl.

Median exclusive milliseconds for three cached processes on CPU 5
follow. Sum both request GC phases in each process before taking the
median. The probes add work inside the collector.

| Phase | [Previous](babel-flat-before-time.csv) | [Flat](babel-flat-after-time.csv) |
|---|---:|---:|
| Decode | 30.39 | 31.16 |
| Materialize | 30.51 | 27.43 |
| Load actions | 34.95 | 31.04 |
| Request GC | 42.99 | 36.59 |

In the single instrumented clean requests T1 emission took 2.819 and
2.818 s, metadata encoding 462 and 414 ms, output 25 and 25 ms and
request GC 855 and 833 ms. Both clean requests include dependency loads.

### Release comparison

Use loader_pair.py --babel BEFORE AFTER on CPU 3 and loader_report.py.
Both runs used 21 randomized pairs, fresh ASDF-ready processes, 51
unchanged cached files and both UTF-8 conversions. Intervals are
bootstrap 95% intervals of the median paired ratio.

| Cached request | Before, ms | After, ms | Ratio and interval |
|---|---:|---:|---:|
| [Load](babel-flat-pairs.csv) | 316.66 | 308.65 | 0.9692 (0.9579–0.9868) |
| Through first use | 319.15 | 311.15 | 0.9692 (0.9583–0.9865) |
| [Repeat](babel-flat-repeat.csv) | 332.83 | 320.42 | 0.9575 (0.9508–0.9824) |
| Through first use | 335.62 | 323.14 | 0.9576 (0.9513–0.9828) |

[Five pairs](babel-flat-rss.csv) with babel_rss.py on CPU 4 showed
higher median RSS, from 123,220 to 128,264 KiB cached and 248,712
to 260,268 KiB clean. Clean medians were 8.14 and 8.08 s. The paired
ratio was 0.993 (range 0.689–0.999), including one unusually slow
baseline build. Other tests ran concurrently on separate CPUs. One
[controlled build_pair.py pair](babel-flat-clean.csv) with the sorted
mapping order matched all 51 files after fingerprint normalization.

The separate [babel.py run](babel-flat-cpu3.csv) on CPU 3 gave cached
medians of 313.88 ms for EGCL and 158.05 ms for SBCL. Single clean
requests took 7.81 and 1.62 s respectively.

## Paged Lisp hash tables

Compare Linux x86-64 release ASDF images against df3ad24. The new
directories allocate bucket and entry pages on demand. Full entry
pages survive growth. A successful lookup returns the page with the
offset so neither reader nor writer needs to look up the page again.
Identical keys take the EQ fast path for all four supported tests.

Run hash_storage.py BEFORE AFTER on CPU 4. Each of five randomized
pairs starts fresh processes under GNU time. Setup includes evaluating
the form, creating the table and filling it. Each measured lookup loop
sums the results of 524,288 successful integer lookups after one warmup
loop. These [medians](babel-pages-hash.csv) include the loop and request
overhead. The [first prototype](babel-pages-first-hash.csv) fetched
the entry page again and used a block exit on a hit. On 64 keys it
took 38.94 ms against 28.27 ms. Discard that lookup implementation.

| Size hint | Keys | Setup ms before / after | Lookup ms before / after | Peak KiB before / after |
|---:|---:|---:|---:|---:|
| 8 | 64 | 1.10 / 1.05 | 28.71 / 26.17 | 96,192 / 96,176 |
| 8 | 65,536 | 23.45 / 22.54 | 33.66 / 30.19 | 96,184 / 96,188 |
| 1,048,576 | 64 | 47.45 / 1.22 | 26.97 / 24.71 | 168,856 / 96,260 |

Run loader_pair.py --babel BEFORE AFTER on CPU 3 and loader_report.py.
Each set of 21 randomized pairs verifies 51 unchanged cached files and
both UTF-8 conversions. Timings exclude startup and shutdown. Intervals
are bootstrap 95% intervals for the median paired ratio.

| Cached request | Before, ms | After, ms | Ratio and interval |
|---|---:|---:|---:|
| [Load](babel-pages-pairs.csv) | 324.34 | 312.50 | 0.9570 (0.9465–0.9798) |
| Through first use | 326.94 | 315.03 | 0.9573 (0.9477–0.9799) |
| [Repeat](babel-pages-repeat.csv) | 332.10 | 320.94 | 0.9648 (0.9558–0.9862) |
| Through first use | 334.71 | 323.67 | 0.9649 (0.9558–0.9863) |

[Five pairs](babel-pages-rss.csv) using babel_rss.py on CPU 5 gave
median peak RSS of 128,348 and 119,092 KiB cached, 260,404 and
254,260 KiB clean. Clean request medians were 8.13 and 7.98 s.
The paired ratio ranged from 0.962 to 1.020 with median 0.969.
Other tests ran on separate CPUs. The clean result is inconclusive.
The unmodified ports produced 11,451,371 and 11,458,204 bytes.
With mapping order fixed as above, [one build_pair.py pair](babel-pages-clean.csv)
matched all 51 files after compiler fingerprint normalization.

Repeat the collection and census probes above on CPU 6. Sum both
request GC phases before taking the median of three cached requests.
The collector samples exclude external root enumeration and include
probe overhead. Use the nearest rank for p95.

| Measurement | [Before](babel-pages-before-time.csv) | [After](babel-pages-after-time.csv) |
|---|---:|---:|
| Cached collections per process | 6 | 5 |
| Cached request GC, ms | 48.89 | 37.50 |
| Median cached collection, ms | 7.52 | 7.27 |
| Longest cached collection, ms | 10.60 | 8.92 |
| Clean collections | [123](babel-pages-before-gc.csv) | [120](babel-pages-after-gc.csv) |
| Clean collection p95, ms | 18.14 | 13.56 |
| Clean request GC, ms | 1136.97 | 911.45 |
| Clean emission, ms | 3797.96 | 3737.18 |
| Clean metadata encoding, ms | 553.48 | 548.32 |
| Clean output, ms | 32.42 | 32.15 |

The [separate babel.py comparison](babel-pages-cpu3.csv) on CPU 3
gave cached medians of 307.78 ms for EGCL and 148.97 ms for SBCL.
Single empty-cache requests including dependency loads took 7.87 s
and 1.50 s.

## Constant right shifts in shared Core

SBCL's x86-64 fast-ash-c/fixnum=>fixnum uses SAR and a tag mask for
small constant right shifts. EGCL can skip the ASH wrapper for literal
counts from -62 through -1. The existing checked Core operation still
takes a count operand. Hash table code can use ordinary ASH now.

Compare against a64846f on Linux x86-64 with unmodified ports. Other
builds and tests ran concurrently on separate CPUs. In [21 cached
pairs](babel-constant-ash-pairs.csv) with loader_pair.py --babel on CPU 3,
ASDF medians were 305.59 and 303.56 ms. The median paired ratio was
0.9953 (bootstrap 95% interval 0.9728–1.0006). Through first use the
ratio was 0.9952 (0.9739–1.0009). In [five babel_rss.py pairs](babel-constant-ash-rss.csv)
on CPU 4 clean medians were 7.71 and 7.59 seconds with a paired ratio
of 0.9815 (range 0.9551–1.0048). Neither establishes a speedup.

Repeat the CPU 6 request and collection probes above. Compare single
clean requests and medians of three cached requests. Sum GC phases
within each request. Differences in these individual samples include
system noise.

| Phase | [Before](babel-constant-ash-before-time.csv) | [After](babel-constant-ash-after-time.csv) |
|---|---:|---:|
| Clean emission, ms | 3899.21 | 3785.96 |
| Clean processing, ms | 1424.30 | 1352.51 |
| Clean encoding, ms | 587.02 | 561.09 |
| Clean GC, ms | 1065.44 | 979.95 |
| Clean collections | [120](babel-constant-ash-before-gc.csv) | [119](babel-constant-ash-after-gc.csv) |
| Cached GC, ms | 44.23 | 39.56 |
| Cached collections | 5 | 5 |

With mapping order fixed as above, compare build_pair.build outputs
after fingerprint normalization. Only numbers.fasl, strings.fasl and
enc-jpn.fasl changed. Two candidate builds matched across all 51 files.
The [separate CPU 3 comparison](babel-constant-ash-cpu3.csv) including
dependencies gave cached medians of 317.28 ms for EGCL and 156.38 ms
for SBCL. Single clean requests took 7.88 and 1.68 seconds respectively.

## Immediate comparisons in the binary reader

Compare two independent experiments against 75764a2 on Linux x86-64.
Use the original pinned ports, loader_pair.py --babel on CPU 3 and
babel_rss.py on CPU 4. Each 21-pair run checks 51 unchanged files and
both UTF-8 conversions. Intervals are bootstrap 95% intervals for the
median paired ratio from loader_report.py. Other jobs ran concurrently
on separate CPUs.

First, skip INTEGERP on both materialization passes and use a fixnum
test for compact cons headers. Only copy non-cons vectors when the
caller retains the graph. [Cached medians](babel-node-tags-pairs.csv)
were 313.96 and 314.77 ms, ratio 1.0037 (0.9917–1.0129).
[Five clean pairs](babel-node-tags-rss.csv) took 7.50 and 7.60 seconds
at the median. Discard this change. Keep the mixed integer and cyclic
pair regression test.

Second, lower EQL to EQ in shared Core when one operand is a literal
target fixnum or character. This covers tag comparisons in EMG1.
The generic numeric comparison still handles boxed values.

| Request | Before, ms | After, ms | Ratio and interval |
|---|---:|---:|---:|
| [Cached](babel-immediate-eql-pairs.csv) | 328.91 | 326.35 | 0.9894 (0.9675–0.9992) |
| Through first use | 331.47 | 329.19 | 0.9900 (0.9675–0.9984) |
| [Repeat](babel-immediate-eql-repeat.csv) | 311.78 | 307.76 | 0.9780 (0.9731–0.9880) |
| Through first use | 314.30 | 310.19 | 0.9781 (0.9736–0.9881) |

[Five clean pairs](babel-immediate-eql-rss.csv) took 7.88 and 7.80 s
at the median, ratio 0.9907 (range 0.9254–1.0117). Clean speed remains
inconclusive. Both cached peak RSS medians were 119,108 KiB.
In the original ports only strings.fasl changed after fingerprint
normalization. Two clean candidate builds matched on all 51 files.

Use the CPU 6 request, collections and census probes described above.
Compare single clean requests and medians of three cached requests.
Sum both GC phases per process. These samples include instrumentation
overhead and cannot isolate the effect of a single compiler change.

| Phase, ms | [Before](babel-immediate-eql-before.csv) | [After](babel-immediate-eql-after.csv) |
|---|---:|---:|
| Cached decode | 42.92 | 40.67 |
| Cached materialization | 40.13 | 41.13 |
| Cached GC | 40.31 | 42.03 |
| Clean processing | 1437.54 | 1404.55 |
| Clean emission | 3963.05 | 3834.31 |
| Clean encoding | 588.07 | 577.65 |
| Clean output | 33.79 | 32.97 |
| Clean GC | 1067.48 | 1045.34 |

A [separate babel.py comparison](babel-immediate-eql-cpu3.csv) on CPU 3
gave cached medians of 293.58 ms for EGCL and 149.28 ms for SBCL.
Single clean requests including dependencies took 7.47 and 1.52 s.

## Filling literal hash tables

The EMG1 decoder checks edge indices and allocates table shells before
resolving references. The EGCL loader checks strict fixnum key order
as it fills each table. This proves each key is new. The private Lisp
helper can append entries directly and link them into bucket chains.
It uses the same fixnum hash and traced stores as normal insertion.
Values can refer back to the table. Stage zero uses host hash tables.

Compare against a3d6430 on Linux x86-64. Run this revision's
instrument.py with --request --collections --census --literals on
both disposable trees and use profile.py as above on CPU 6. The new
table_fill timer runs once per table (27 per request), including
key checks and page allocation. Shell creation stays in materialize.
Sum exclusive phases within each process before taking the median of
three cached requests. Clean numbers are single observations. The
symbol and keyword timers add overhead on each lookup.

| Phase, ms | [Before](babel-table-fill-before.csv) | [After](babel-table-fill-after.csv) |
|---|---:|---:|
| Cached table fill | 11.14 | 6.10 |
| Symbol lookup | 9.59 | 9.42 |
| Keyword lookup | 6.99 | 6.94 |
| Final edge resolution | 7.37 | 7.15 |
| Other materialization | 10.02 | 9.76 |
| All materialization | 45.59 | 39.30 |
| Cached GC | 44.20 | 41.95 |
| Clean processing | 1475.55 | 1412.87 |
| Clean emission | 3805.20 | 3776.78 |
| Clean encoding | 584.71 | 591.56 |
| Clean output | 33.81 | 33.33 |
| Clean GC | 1064.85 | 1059.63 |

Use loader_pair.py --babel on CPU 3 with unmodified ports, 21 pairs
per run, fresh processes and both UTF-8 checks. Report bootstrap 95%
intervals for the median paired ratio. The first two runs overlapped
other builds and tests on separate CPUs. The third ran after those
jobs finished.

| Cached request | Before, ms | After, ms | Ratio and interval |
|---|---:|---:|---:|
| [Load](babel-table-fill-pairs.csv) | 308.80 | 306.14 | 0.9937 (0.9793–1.0017) |
| Through first use | 311.20 | 308.68 | 0.9935 (0.9795–1.0013) |
| [Repeat](babel-table-fill-repeat.csv) | 304.66 | 306.25 | 1.0069 (0.9965–1.0135) |
| Through first use | 307.10 | 308.73 | 1.0072 (0.9964–1.0138) |
| [After other jobs](babel-table-fill-quiet.csv) | 287.90 | 289.78 | 0.9956 (0.9869–1.0117) |
| Through first use | 290.29 | 292.15 | 0.9958 (0.9877–1.0118) |

The isolated table phase fell by about 45%. All three intervals for
the complete request include parity. [Five clean pairs](babel-table-fill-rss.csv)
with babel_rss.py on CPU 4 gave 7.70 and 7.66 s, median ratio 0.9953
(range 0.9760–1.0224). Cached peak RSS medians were 119,108 and
119,300 KiB. The [fixed mapping order comparison](babel-table-fill-clean.csv)
matched all 51 normalized files. In a separate [CPU 3 comparison](babel-table-fill-cpu3.csv)
EGCL and SBCL cached medians were 302.38 and 157.18 ms, with single
clean requests taking 7.72 and 1.62 s respectively.

## Checked little-endian word reads (primitive 49)

Compare 2f0d5f4 and the U16LE change on Linux x86-64. Both tiers
can read an unaligned word without two AREFs and a high-byte table
lookup. The Lisp decoder still handles general vectors and checks
metadata boundaries and reference ranges.

On CPU 6, the median across three instrumented cached requests for
Core validation plus metadata decoding fell from 72.48 to 67.16 ms
([before](babel-u16-before.csv), [after](babel-u16-after.csv)).
The corresponding single clean observations were 72.83 and 74.12 ms.
These are diagnostic runs. The following release runs use
loader_pair.py --babel on CPU 3 with fresh processes, random order
within pairs, unchanged FASL timestamps and both UTF-8 checks.
Intervals are bootstrap 95% intervals for the paired median ratio.

| Cached request | Before, ms | After, ms | Ratio and interval |
|---|---:|---:|---:|
| [21 pairs](babel-u16-pairs.csv) | 299.52 | 299.83 | 1.0034 (0.9804–1.0432) |
| [21 more pairs](babel-u16-repeat.csv) | 327.61 | 336.16 | 1.0011 (0.9731–1.0314) |
| [63 pairs](babel-u16-long.csv) | 294.02 | 290.66 | 0.9920 (0.9605–1.0051) |
| 63 pairs through first use | 296.97 | 293.16 | 0.9914 (0.9607–1.0076) |

All intervals include parity. The phase improvement has yet to
establish an end-to-end gain. [Five CPU 4 pairs](babel-u16-rss.csv)
gave clean medians of 8.09 and 8.05 seconds, paired median ratio
0.9949 (range 0.9494–1.0442). Cached peak RSS medians were 116,940
and 116,880 KiB. [Two independent new builds](babel-u16-clean.csv)
matched all 51 files after fingerprint normalization. The version
change requires rebuilding older caches.

In a [separate CPU 3 comparison](babel-u16-cpu3.csv), EGCL and SBCL
cached medians were 286.02 and 148.33 ms. Single clean requests
took 7.61 and 1.51 seconds. Of 11,460,239 EGCL bytes, layout.py
attributes 5,328,968 to native text, 1,731,263 to Core-only records,
1,769,313 to other graph records, 1,339,873 to fixups, 1,081,259 to
states and the remaining 209,560 to calls, headers and framing.

## Checking resume keys at preflight

Compare b561682 with dense phase masks in the Linux x86-64 object
verifier. The 51-file cache carries 176,272 state records across
1,056 bodies. Count each EGC1 state using the record width from the
fixup count high bit. Both compact and wide records occur. Of the
records with kind 0 through 2, 176,268 have an operation number at
most the body's state count. Four need the sparse fallback. Each
body uses one byte per state plus one for operation zero, with
separate bits for before, after-call and after-poll.

[Before](babel-u16-after.csv) and [after](babel-resume-keys-time.csv)
CPU 6 instrumented cached preflight medians were 23.47 and 14.95 ms
across three requests each. The [CPU 4 clean pair](babel-resume-keys-clean.csv)
matched all 51 files after fingerprint normalization. The single
clean times of 8.17 and 8.00 seconds include dependency loading.

On CPU 3, loader_pair.py --babel checked all timestamps and UTF-8
conversions in fresh processes. Intervals are paired median ratio
bootstrap 95% intervals.

| Cached request | Before, ms | After, ms | Ratio and interval |
|---|---:|---:|---:|
| [21 pairs](babel-resume-keys-pairs.csv) | 298.06 | 291.21 | 0.9845 (0.9629–1.0247) |
| Through first use | 300.65 | 293.56 | 0.9859 (0.9630–1.0243) |
| [21 more pairs](babel-resume-keys-repeat.csv) | 286.87 | 285.56 | 1.0134 (0.9639–1.0353) |
| Through first use | 289.23 | 287.92 | 1.0150 (0.9636–1.0343) |
| [63 pairs](babel-resume-keys-long.csv) | 300.70 | 291.44 | 0.9803 (0.9614–0.9879) |
| Through first use | 303.34 | 293.98 | 0.9809 (0.9612–0.9884) |

The short runs include parity. The longer run shows a small
improvement that persists through the first conversion.

## T1 branch label lookup

Compare 6493ed7 with a per-body EQL table on Linux x86-64. In a
disposable copy of the old compiler, count labels at FINISH-OBJECT
and sum n(n−1)/2 per body for the duplicate checks. Count each
pair visited during local fixup lookup through the first EQL match.
Read the counters before and after the empty-cache ASDF request in
the saved REPL. The interval includes the counter query overhead.
Across 104,289 marks, the duplicate checks accounted for 45,993,592
comparisons. Resolving 240,489 references took 46,568,651 more.
The largest body had 4,385 labels. The table preserves EQL lookup,
including distinct uninterned symbols. Fixup output still follows
emission order.

The [CPU 3 release run](babel-labels-pairs.csv) with the unmodified
ports took 8.36 and 6.68 seconds for the initial clean requests.
A separate build_pair.py comparison reported a strings.fasl mismatch.
Babel generates functions by iterating a hash table in that file.
Control the mapping order as described above for byte comparisons.
The 21 cached pairs with unchanged timestamps and UTF-8 checks gave
307.79 and 314.83 ms, paired median ratio 0.9985 (bootstrap 95%
interval 0.9670–1.0805). There is no clear cached-load effect.

Repeated the byte comparison on x86-64 using T1 images from the
prebuild experiment at 7c392bb with and without the label index.
With the controlled mapping order above, build_pair.py verified
all 51 native files after normalizing only the compiler fingerprint.
The two fresh loads took 9.61 and 7.18 seconds. This single pair
checks output equivalence and cannot establish a speedup on its own.

## Empty-cache compiler profile

On Linux x86-64, Intel Core Ultra 7 255H, CPU 3, revision `8f1186b1c`,
the [three timing rounds](babel-times-255h.csv) gave these median wall
times. Each round ran the default EGCL build first, then SBCL 2.6.10.
Each implementation used a private empty HOME and loaded the resulting
51 files in a second process. Both verified the UTF-8 round trip.

| ASDF request | EGCL | SBCL |
|---|---:|---:|
| Build dependencies and Babel, then load | 11,837 ms | 2,985 ms |
| Load cached files | 582 ms | 295 ms |

These observations on a shared host describe the whole request. Startup
and the conversion check are outside the timer. Reader conditionals differ
between systems. This is a small fixed-order comparison and cannot measure
the cost of template emission alone.

In [three separate empty-cache profiles](babel-cold-255h.csv), perf
recorded 182,470 user-cycle samples between ASDF readiness and the reply
to LOAD-SYSTEM. The profiler takes one sample per 500,003 user cycles.
The table groups by the sampled instruction, with no caller attribution.

| Exclusive sample group | Share |
|---|---:|
| All resident EGCL-HASH functions | 13.5% |
| Runtime code::packets helpers, including argument handling | 11.3% |
| Runtime control::control | 8.8% |
| Objects::write | 7.0% |
| Runtime poll and team::schedule | 6.0% |
| EGCL.ABI::EMIT-BASELINE itself | 0.9% |

The two hottest named Lisp functions were %FIND-ENTRY (4.2%) and
%EQUAL-HASH (3.3%). Both are included in the hash row. A separate
startup jitdump showed T1 bodies of 4,223 and 2,920 bytes respectively.
Time in callees, including helper functions used during emission, is
charged to those callees. The small exclusive share of EMIT-BASELINE
therefore does not contradict the inclusive emission timings above.
The poll samples include checks when no workers are active.

The profiler names only resident ranges present before the request.
Anonymous and newly loaded code may remain unidentified. Restricting
attribution this way avoids assigning earlier samples to later code.
Run after setting up the pinned ports from the introduction.

```sh
make
taskset -c 3 python3 bench/fasl/request_samples.py . --cold --samples 3 >build/cold.csv
taskset -c 3 python3 bench/fasl/babel.py --samples 1 target/release/egcl
taskset -c 3 python3 bench/fasl/babel.py --samples 1 sbcl
```

## Direct lexical exits

Compare the default release at 42ea82d9e with the same build using
[local jumps](../../docs/developer/compiler.md#local-go-and-return-from). The
[raw timings](babel-local-exits.csv) cover five randomized blocks on
Linux x86-64, Core Ultra 7 255H, CPU 3. Each block runs the two EGCL
binaries and SBCL 2.6.10 in the order selected by Python Random(690)
sampling all three without replacement. Each invocation of
`python3 bench/fasl/babel.py --samples 1 BINARY` uses a new home for
one empty-cache build and one fresh-process cached load. Both requests
verify Babel's UTF-8 round trip. All 51 files keep their sizes and
timestamps during the cached load.

| Median request | EGCL before | EGCL after | SBCL |
|---|---:|---:|---:|
| Build and load | 7,329 ms | 6,621 ms | 1,881 ms |
| Cached load | 349 ms | 314 ms | 181 ms |

Within each block the build time fell 8.9–10.3% (median 9.5%) and
cached load time fell 8.7–11.9% (median 11.3%). The sample is small.
The earlier empty-cache profile ran under different machine conditions.
Use only these paired runs to estimate the change.

Separate diagnostic builds at 6037c585f with and without the compiler
change counted calls to the Rust control dispatcher by ABI operation
in a thread-local array. For each version, subtract a process that
only checks `(find-package :babel)` from one that also requests
`(asdf:load-system :babel)` with an empty cache. Counters were disabled
in the timing runs. These counts measure runtime transfers and record
management, not the number of source-level exits.

| Runtime operation | Before | After |
|---|---:|---:|
| Establish lexical target | 59,585,695 | 21,714 |
| Pop target or catch | 37,953,999 | 2,190 |
| Unwind | 33,785,525 | 10,961 |
| GO | 19,007,751 | 0 |
| RETURN-FROM | 14,776,203 | 9,712 |
| All control operations including special bindings | 168,780,519 | 3,712,945 |

### Literal EQL and conditional EQ

CASE quotes its keys. Compare literal symbols, characters and target
fixnums by identity, and branch directly for conditional EQ. This
avoids building a boolean only to branch on it. Expanding the literals
alone required 1,118 homes in one compiler function. The combined
change builds with the existing 1,024 limit.

[Seven paired runs](babel-case.csv) compare f9ae6f7d3 with this change
on the same shared Linux x86-64 machine and CPU 3 as the local exit
experiment. Use the same procedure with only before and after in the
random permutation, seed 690. Each clean build produced 51 files.
The cached request left their sizes and timestamps unchanged. Both
requests checked the UTF-8 round trip.

| Request | Before median | After median | Median paired reduction |
|---|---:|---:|---:|
| Build and load | 6,455 ms | 6,268 ms | 3.48% |
| Cached load | 305 ms | 301 ms | 2.75% |

Build times fell in all seven pairs (0.27–4.09%). One cached load
regressed by 1.14%. Treat these as small local effects. Separate
profiles from two fresh requests per binary using
`request_samples.py . --cold --samples 2` put T1 EGCL-HASH::%EQL at
1,778/115,100 samples before and 712/111,483 after (1.54% to 0.64%).
Rust control::eql fell from 0.85% to 0.35%. These are exclusive
user-cycle shares, not invocation counts.

### Heap write lookup order

A diagnostic build counted writes by generation in Objects::write.
Subtract a fresh process evaluating only `(find-package :babel)` from
one evaluating `(asdf:load-system :babel)` with an empty cache. Of
37,603,002 writes, 33,782,096 (89.84%) targeted fresh objects,
2,341,396 targeted survivors and 1,479,510 targeted old objects.
424,932 old writes met the remembered-set condition. The release
binaries below contain no diagnostic counters.

Compare 1a1c28ede with a per-heap hint that tries the previous
generation first, treating survivors as young. Only a successful old
lookup can trigger the write barrier. Alternate the order of two
release builds on CPU 3 for four pairs of
`bench/fasl/request_samples.py TREE --cold --samples 1` runs with the
same pinned ports and default user-cycle event.

| Pair | First | Total before | Total after | Objects::write before | Objects::write after |
|---|---|---:|---:|---:|---:|
| 1 | Before | 55,714 | 54,523 | 4,486 | 3,284 |
| 2 | After | 57,681 | 55,966 | 4,606 | 3,410 |
| 3 | Before | 57,602 | 56,764 | 4,623 | 3,308 |
| 4 | After | 57,261 | 55,156 | 4,468 | 3,288 |

Across the four requests per binary, total samples fell 2.56% and
exclusive write samples fell 26.91%. This measures the compiler
workload. Repeated mutation of old objects can still cost more.
A separate Rust loop wrote ten million immediate values to 4,096
promoted eight-element vectors, with an additional 4,096 fresh vectors
in the heap. Store i used vector (2111 × i) mod 4096 and slot i mod 8.
Three runs per variant gave approximate medians of 7.62 ns originally
and 8.00 ns with the hint. Always checking fresh objects first took
9.77 ns in a separate pilot, so we rejected that version.

[Seven unprofiled pairs](babel-write-order.csv) followed the literal
EQL experiment's protocol. The clean build medians were 6,289 and
6,202 ms. Five pairs improved, but the median paired reduction was
only 0.35%. Cached medians were 302 and 294 ms with a 2.96% median
paired reduction. Two baseline cached requests were outliers.
These shared-host timings do not establish a clean build speedup.

### Armed idle polls

The compiler keeps the allocation callback armed. On be4aea3a5 the
release x86-64 poll pushed six registers and subtracted 536 from RSP
before checking for work. Its scheduler pushed another six and
subtracted 296 before testing the worker count. Inspect the ranges
from `nm -CS target/release/egcl` with `objdump -d`. With separate
service and busy-worker functions the 140-byte poll has no pushes,
stack adjustment or calls. It jumps to the relevant helper or returns
zero. The poll locations and root maps are unchanged.

Repeat the preceding CPU 3 experiment on the same shared Linux
machine. Count samples in code::poll and team::schedule before,
and code::poll, code::service_poll and team::schedule_busy after.
These are exclusive samples in those symbols, including any actual
service they perform. They exclude work in separate callees.

| Pair | First | Total before | Total after | Polls before | Polls after |
|---|---|---:|---:|---:|---:|
| 1 | Before | 56,078 | 53,439 | 3,664 | 1,704 |
| 2 | After | 56,316 | 53,939 | 3,698 | 1,768 |
| 3 | Before | 56,708 | 53,407 | 3,685 | 1,702 |
| 4 | After | 57,726 | 53,163 | 3,649 | 1,740 |

The four fresh requests per build used 52.95% fewer samples in
these functions and 5.68% fewer user-cycle samples overall. This
measures single-threaded compilation with no active worker. It
does not measure scheduling throughput under contention.

[Seven unprofiled pairs](babel-idle-poll.csv) repeated the literal
EQL timing procedure. All seven clean requests improved, with a
5.44% median paired reduction (range 2.88–9.44%). The build medians
were 6,850 and 6,394 ms. Compare only within this experiment since
even the unchanged binary varied substantially across experiments.
Cached time in this run ranged from a 41% improvement to a 69%
regression, so we repeated that measurement separately.

[The cached rerun](babel-idle-poll-cached.csv) used CPU 3 and
`loader_pair.py --babel BEFORE AFTER` with 21 fresh-process pairs
after priming separate caches. All requests verified 51 FASLs and
the UTF-8 round trip. No cached file timestamp changed.
`loader_report.py` produced a median paired load ratio of 0.9442
(95% bootstrap interval 0.9142–0.9665), with medians of 311.845
and 291.102 ms. Including first use gave 0.9443 (0.9143–0.9667).

### Forward results through local exits

Compare 81462d9c4 with the backward scan in `forward-local-results`.
In separate diagnostic binaries, record the caller PC from the top
of the stack at the x86-64 capture helper entry and count calls by
PC and incoming RCX value count. Resolve callers with EGCL_PERF_MAP.
Count each entire process including startup and one successful
`(asdf:load-system :babel)` using a fresh home. These counts include
packets used for arguments. They exclude results that never reached
the helper. Hash iteration order can vary across fresh builds.

| Values in packet | Before | After |
|---|---:|---:|
| 0 | 2,844,831 | 2,843,475 |
| 1 | 64,393,859 | 23,212,607 |
| 2 | 13,325,906 | 8,678,525 |
| 3 | 9,884,634 | 9,886,817 |
| 4 or more | 47,081 | 47,081 |
| Total | 90,496,311 | 44,668,505 |

The single-value path in EGCL-NUMBERS::%PLUSP accounted for
20,454,032 captures before and zero after. The early exit for
general numbers and the normal fixnum result both return directly.
A three-value call from %GETHASH still needs a consumer, accounting
for about 8.1 million captures in each run.

[Seven uninstrumented pairs](babel-forward-results.csv) followed the
literal EQL timing procedure on CPU 3. Clean build medians were 6,214
and 5,876 ms. Every pair improved (4.55–8.58%, median 6.36%).
The cached loads were noisier, with changes ranging from an 18.89%
regression to a 35.65% improvement.

[A separate 21-pair cached comparison](babel-forward-results-cached.csv)
with the same loader_pair.py and loader_report.py procedure as the
idle poll test gave medians of 282.426 and 268.957 ms. The median
paired ratio was 0.9555 (95% bootstrap interval 0.9526–0.9677).
Including the UTF-8 check gave 0.9557 (0.9531–0.9676).

### Bind adjacent x86-64 T1 call results directly

Compare 967caf40c with [direct binding](../../docs/developer/abi.md#adjacent-result-binding-on-linux-x86-64).
The compiler still emits a packet consumer for recovery after a T2 call.
The normal T1 call skips the packet helpers, reads the registers and
uses scratch only for additional values.

Repeat the preceding capture diagnostic with the same pinned ports.
The %GETHASH caller went from 8,097,690 three-value captures to none.
Single-value captures include argument handling outside the scope of
this optimization.

| Values in packet | Before | After |
|---|---:|---:|
| 0 | 2,843,475 | 2,843,133 |
| 1 | 23,212,607 | 23,205,322 |
| 2 | 8,678,525 | 334,077 |
| 3 | 9,886,817 | 1,625 |
| 4 or more | 47,081 | 380 |
| Total | 44,668,505 | 26,384,537 |

[Seven clean pairs](babel-direct-bind.csv) followed the same timing
procedure on CPU 3 without counters. Six improved. Build medians
were 6,291 and 5,996 ms with a median paired reduction of 2.63%.
The range went from a 12.39% regression to a 13.51% improvement.
[A separate cached comparison](babel-direct-bind-cached.csv) with
21 pairs gave a load ratio of 0.9819 (95% bootstrap interval
0.7765–1.0030) and 0.9813 (0.7780–1.0029) including the UTF-8
round trip. These timings do not establish a cached-load improvement.

Four alternating CPU profile pairs used the idle poll procedure,
grouping symbols containing `::packets::`. Packet samples fell 20.91%
in aggregate while total user-cycle samples fell only 0.74%.

| Pair | First | Total before | Total after | Packets before | Packets after |
|---|---|---:|---:|---:|---:|
| 1 | Before | 49,939 | 50,225 | 4,042 | 3,191 |
| 2 | After | 48,978 | 48,872 | 4,049 | 3,196 |
| 3 | Before | 48,706 | 47,897 | 4,017 | 3,239 |
| 4 | After | 49,551 | 48,724 | 4,052 | 3,155 |

### Bind known values directly in shared Core

Compare 6d8196937 with the adjacent SAVE-VALUES rewrite on Linux
x86-64. The earlier direct-bind diagnostic showed 7,335,847 captures
at T1 %ASSOC+0x86d. Its jitdump showed a NIL load, packet reservation,
capture and immediate restore. With the rewrite, %ASSOC fell from
2,914 to 2,758 bytes and from three static capture calls to one.

Using the same instrumented bootstrap executable for both cold images,
count capture calls for a fresh process through a successful empty-cache
Babel load as in the local forwarding experiment. There is one diagnostic
run per version. The counter also includes argument packets.

| Values | Before | After |
|---|---:|---:|
| 0 | 2,843,399 | 2,841,929 |
| 1 | 23,204,613 | 9,313,290 |
| 2 | 333,997 | 332,869 |
| 3 | 1,625 | 1,625 |
| 4 or more | 380 | 380 |
| Total | 26,384,014 | 12,490,093 |

[Seven clean pairs](babel-known-values.csv) used uninstrumented
release builds and the direct-bind procedure on CPU 3. Four improved.
Build medians were 6,093 and 5,916 ms. The paired median reduction
was 0.90%, with changes from a 4.68% improvement to a 7.93% slowdown.
These timings do not establish a clean build win.

[Separate cached runs](babel-known-values-cached.csv) used
`loader_pair.py --babel` on the same CPU with 21 pairs. All 51
files retained their timestamps. The median load ratio was 0.9778
(95% bootstrap interval 0.7330–0.9982). Including the UTF-8 check,
the ratio was 0.9773 (0.7343–0.9978). The wide intervals warrant
caution about the size of the effect.

### Simple-vector hash table pages

The hash table library allocates its own directories and pages as
simple vectors of T. Use SVREF for these, retaining AREF on external
literal data and EQUALP keys. Return from %FIND-ENTRY on a match,
preserving the previous offset used by REMHASH. In a Linux x86-64 T1
jitdump the hit path returns three values directly in registers.
Compared with 6f999e769, the EGCL-HASH package shrank from 71,179 to
55,385 bytes of native code. %FIND-ENTRY fell from 4,160 to 2,671
bytes and %GROW from 13,002 to 8,706.

Run `taskset -c 3 python3 bench/fasl/hash_lookup.py BEFORE AFTER`
with the two release binaries. Each fresh process populates an EQL
table with 4,096 fixnum keys. Timed requests sum 1,048,576 hits or
misses. Each includes one REPL call and the loop overhead. Check
both sums, alternating which request runs first and randomizing the
order of binaries within each of 21 pairs. Intervals are 95% paired
bootstrap intervals for median after/before, with 10,000 resamples
using Python Random(2026) separately per column.

| Experiment | Hit median ms | Hit ratio | Miss median ms | Miss ratio |
|---|---:|---:|---:|---:|
| [Simple vectors and direct hit return](hash-lookup.csv) | 42.95 → 41.13 | 0.9576 (0.9511–0.9618) | 42.41 → 42.36 | 0.9965 (0.9930–1.0009) |
| [Also return early on empty bucket](hash-empty-check.csv) | 42.78 → 41.43 | 0.9715 (0.9617–0.9751) | 42.32 → 42.41 | 1.0000 (0.9947–1.0039) |

The second experiment skipped the entry directory lookup when the
bucket was empty. It increased %FIND-ENTRY to 2,898 bytes without
a measurable miss improvement, so we kept the first variant.

[Seven clean Babel pairs](babel-hash-pages.csv) followed the known
values procedure on CPU 3. Build medians were 5,171 and 5,226 ms.
The paired ratio was 1.0106 (0.9987–1.0184), so a small slowdown is
possible. [21 separate cached pairs](babel-hash-pages-cached.csv)
using `loader_pair.py --babel` gave a load ratio of 0.9944
(0.9904–0.9971) and 0.9937 (0.9905–0.9967) including first use.
All 51 files retained their timestamps. The observed load improvement
was about one millisecond.

## Sharing compiler setup across definitions

SBCL's [top-level compiler](https://github.com/sbcl/sbcl/blob/20b0efd74/src/compiler/main.lisp#L1438-L1472)
can merge pending top-level initialization lambdas into one component.
It flushes when the pending count exceeds 20, on an explicit flush or
after a package environment change. This inspired a narrower question
for EGCL. How much setup do we repeat for each ordinary definition?

[One diagnostic build of Babel](babel-compiler-phases.csv) on 5c90a8516
took 6,178 ms of process CPU. The timers separate nested phases. The
1,096 calls from helper installation into LOWER-SEED took 1,960 ms.
T1 emission took 1,178 ms plus 128 ms finishing objects. GC outside
loading took 891 ms. Building 779 metadata graphs took 199 ms, encoding
took 212 ms and packing Core took 74 ms. The graph walk alone was 3.2%
of CPU. We therefore kept individual actions and their order intact.
Instead, the compiler shares lists of standard and private operator
symbols across bodies in a file. Lexical environments, macro expansion,
literal pools and relocation indices remain specific to each body.

To reproduce the profile, run the updated instrument.py on a disposable
archive of the baseline with `--cpu --request --compiler`, then run
`make` there. With PYTHONPATH=bench/fasl, call
`phases.trial(parent, empty_home, "egcl", archive_name, True)` with
absolute Path arguments for the directories and the archive directory
name relative to parent. The probe now times the source walk separately
from the process CPU total and accounts for the install event hook.
Use uninstrumented release binaries for comparisons.

[COMPILE-FILE samples](compiler-cost.csv) on Linux x86-64, CPU 3, used
the following binary order. Each sample starts fresh processes in
random order, warms each compiler, then visits the same randomized
file sizes. The timed request includes writing the output and one REPL
round trip per batch of 10 small or 3 larger files. Functions add a
different integer constant to one argument. SBCL used default policy.

```sh
taskset -c 3 python3 bench/fasl/compiler_cost.py BEFORE AFTER sbcl
```

| Functions | Before ms | After ms | SBCL ms | Paired after/before (95% interval) |
|---:|---:|---:|---:|---:|
| 0 | 0.494 | 0.502 | 0.032 | 1.011 (0.998–1.018) |
| 1 | 0.852 | 0.866 | 0.305 | 1.028 (0.973–1.432) |
| 20 | 8.561 | 8.228 | 3.474 | 0.950 (0.766–0.974) |
| 100 | 33.964 | 32.212 | 17.932 | 0.937 (0.906–0.953) |

Times are medians. Ratios are medians of 21 within-pair ratios with
10,000 bootstrap resamples using Python Random(2026) per row, sorted
indices 249 and 9749. Small files show no clear benefit. At 100 functions
EGCL still takes about 1.8 times as long as SBCL.

In the unmodified ports, only Babel's strings.fasl differed in a
build_pair.py comparison after excluding the compiler ID. In a separate
copy we changed the default ENCODINGS of INSTANTIATE-CONCRETE-MAPPINGS
in src/encodings.lisp to
`(sort (hash-table-keys *abstract-mappings*) #'string< :key #'symbol-name)`.
This fixes the order in which that macro emits encoders and decoders.
All 51 payloads then matched byte for byte. Timing runs used the original
ports throughout.

[Seven fresh Babel pairs](babel-operator-builds.csv) used the direct
binding procedure on CPU 3 with a new temporary HOME per binary and
pair. Five improved. Median ASDF time went from 5,543 to 5,370 ms.
The paired ratio of 0.969 (0.915–1.028) leaves the effect uncertain.
The last pair took 5.28 and 10.07 seconds. Its cached requests both
took about 505 ms versus roughly 265 ms normally. We retained the
outlier. The workstation was shared.

[21 cached pairs](babel-operator-cached.csv) with
`loader_pair.py --babel` retained all 51 timestamps and passed the
UTF-8 check. Load and load plus first use had paired ratios of 0.9997
(0.9915–1.0102) and 0.9995 (0.9903–1.0110). Individual times shifted
between two ranges during the run, so comparing unpaired medians alone
would substantially overstate the effect.

## Macro validation in the compiler

SBCL's [IR1 conversion](https://github.com/sbcl/sbcl/blob/20b0efd7435de7768f3463786617cd56062ebf6c/src/compiler/ir1tran.lisp#L619-L635)
separates atoms from calls. Its
[call conversion](https://github.com/sbcl/sbcl/blob/20b0efd7435de7768f3463786617cd56062ebf6c/src/compiler/ir1tran.lisp#L807-L833)
can revisit expanded syntax directly. EGCL also has to prevent foreign
objects from crossing between bootstrap worlds. For every changed
expansion, EGCL built the same graph it would use to serialize a literal,
then discarded it. That overhead is easy to miss on simple arithmetic.

Use a disposable archive of 8a2815f35 and a second one of this revision.
From the updated checkout run the following once per archive with the
pinned Babel ports in the checkout. TREE names an unpacked archive.

```sh
python3 bench/fasl/instrument.py "$TREE" --cpu --request --compiler --lower --allocations
make -C "$TREE"
taskset -c 3 python3 bench/fasl/lower_cost.py "$TREE/target/release/egcl"
```

Each file size runs in a fresh process with ten timed COMPILE-FILE calls
and a subsequent load. The Babel row group measures a single empty-cache
ASDF request in another process, with the UTF-8 check outside the timers.
The REPL compiles the timed command itself, so 1,000 synthetic definitions
give 1,001 calls into lowering. Timers count thread CPU in nanoseconds
including callees except where a nested timer takes over. The per-call
markers affect short operations. Cons bytes count published batches
attributed to the active Lisp marker and exclude vectors and other heap
objects. Use uninstrumented pairs to judge end-to-end time.

The [baseline probe](lower-before.csv) saw no validation in the
100-definition request. In Babel it measured 123,939 expansion calls at
15 lowering sites. The 4,782 checks under those calls consumed 434 ms
and 30.8 MB of conses. A further 361 checks elsewhere consumed 126 ms
and 10.1 MB. Expansion excluding validation took 368 ms. The eight
function slot lookup sites took 109 ms, three lexical association
lookups took 76 ms, and pushing instructions onto the Core list took
97 ms. These figures cover the indicated sites only.

The validator now walks ordinary syntax once per distinct pair, testing
symbol ownership as it goes. Shared tails and cycles use an EQ table.
An unusual literal such as a vector selects the original encoder on the
whole form, preserving checks on references back into the syntax.
Actual serialization still uses the complete graph.

[After the change](lower-after.csv), the same 4,782 validation calls
used 299 ms and 2.37 MB of conses. The other 361 used 112 ms and
1.27 MB. Combining both groups gives 40.91 MB before and 3.64 MB
after, a 91% reduction attributable to validation. Collections outside
loading went from 121 to 111. CPU rows prefixed with `inside_` separate
work done while loading a FASL. Cons counts combine both contexts under
the unprefixed name. Neither validation group ran inside a load.

On Linux x86-64 (Core Ultra 7 255H), uninstrumented releases used the
same direct binding timing procedure as above. Each pair starts two
new temporary homes, one per binary. For each home use babel.trial
first with an empty cache and again in another process, verifying the
51 files retain sizes and timestamps. Keep both UTF-8 checks outside
the timed requests. The seven-pair run uses Python Random(690) and the
independent 21-pair run uses Random(713), sampling both names from
[before, after] without replacement each pair. Report the median of
the after/before ratios and a 95% bootstrap interval as for COMPILE-FILE.
No timings use the modified encoding order. The separate controlled
comparison with the preceding section's sorted macro produced 51
identical payloads after excluding compiler IDs.

[Seven initial pairs](babel-validation.csv) gave a clean ratio of
0.9180 (0.9021–1.0144). [Separate cached pairs](babel-validation-cached.csv)
using loader_pair.py --babel gave 0.9861 (0.8289–1.0045) for load and
0.9865 (0.8356–1.0044) including first use. Neither result establishes
a cached speedup.

[The independent 21-pair run](babel-validation-confirm.csv) improved
18 clean requests. Clean medians were 5,311 ms before and 5,163 ms
after, with paired ratio 0.9710 (0.9571–0.9806). Cached requests in
these same homes gave 1.0003 (0.9769–1.0104). This is a clean build
improvement on this workstation. The validation allocation saving
is a fraction of total request consing, which decreased from 476.89
to 439.64 MB in the diagnostic builds.

## Reading source in blocks

SBCL's [compiler](https://github.com/sbcl/sbcl/blob/20b0efd7435de7768f3463786617cd56062ebf6c/src/compiler/main.lisp#L875-L936)
opens a form-tracking character stream and reads one form at a time.
Its [UTF-8 input routine](https://github.com/sbcl/sbcl/blob/20b0efd7435de7768f3463786617cd56062ebf6c/src/code/external-formats/enc-basic.lisp#L838-L881)
fills a character buffer and tracks byte widths. Unicode builds on
supported 64-bit little-endian targets have a SIMD path for ASCII runs.
The [semicolon reader](https://github.com/sbcl/sbcl/blob/20b0efd7435de7768f3463786617cd56062ebf6c/src/code/reader.lisp#L809-L827)
scans to a newline without building a line string on ANSI streams.

EGCL reads and validates the complete UTF-8 source before processing
the first form. This prevents a malformed suffix from leaving earlier
compile-time effects. The previous path ran READ-BYTE and WRITE-CHAR
for every ASCII byte. Each WRITE-CHAR made a one-character string and
linked it onto the output stream. Disk reads were already buffered.
The new Lisp decoder uses READ-SEQUENCE into a reusable 16 KiB octet
vector and writes directly into strings, one per block. Only unfinished
UTF-8 state carries into the next block. The reader still consumes a
whole string and READ-LINE still copies semicolon comments.

[21 randomized triples](source-comments.csv) used Linux x86-64, CPU 3,
the release build of b2207e241, the same tree with the source change
and SBCL 2.6.10-1.fc44 with its default optimization policy.

```sh
taskset -c 3 python3 bench/fasl/compiler_cost.py --source BEFORE AFTER sbcl
```

Both 64 KiB inputs consist of 1,024 semicolon comment lines. The mixed
file has fewer characters for the same byte count. These medians include
COMPILE-FILE setup, comment skipping, output and the amortized driver
round trip. They measure the source path without generating function
bodies. See the COMPILE-FILE procedure above for the paired bootstrap.

| Input | Before ms | After ms | SBCL ms | Paired after/before (95% interval) |
|---|---:|---:|---:|---:|
| Empty | 0.549 | 0.514 | 0.024 | 0.967 (0.925–0.985) |
| ASCII | 34.512 | 3.321 | 0.238 | 0.096 (0.094–0.100) |
| Mixed UTF-8 | 24.772 | 8.479 | 0.231 | 0.345 (0.330–0.354) |

[Eleven randomized triples on the pinned Babel ports](babel-source-blocks.csv)
used the same binaries. Each binary in each block gets a fresh temporary
home followed by one fresh process with the same cache. All 51 files
retained their sizes and timestamps and every UTF-8 check passed.
The ASDF request includes loading dependencies. The implementations
have different ASDF builds and reader features. SBCL emitted style
warnings about the ported sources, including HANDLE-ERROR. This is
an application benchmark with the two implementations' normal policies.

```sh
taskset -c 3 python3 bench/fasl/babel_compare.py BEFORE AFTER
```

| ASDF request | Before ms | After ms | SBCL ms | Paired after/before (95% interval) |
|---|---:|---:|---:|---:|
| Clean | 5,304 | 4,546 | 1,943 | 0.839 (0.823–0.891) |
| Cached | 263 | 258 | 180 | 0.975 (0.964–0.998) |

All eleven clean requests improved. The cache still goes through ASDF,
and the source decoder does not decode native FASLs. We cannot attribute
the small cached difference to source decoding. The separate controlled
comparison using a sorted encoding list as above matched all payloads
after excluding compiler IDs. With unmodified ports build_pair.py
reported a difference in strings.fasl.

The [before](source-before.csv) and [after](source-after.csv)
disposable probes used the preceding macro validation procedure.
SOURCE-TEXT took 364 ms and 25 ms of thread CPU respectively over
51 files. Cons allocation there fell from 101,398,144 to 11,152 bytes.
These counts exclude string and vector storage. Whole-request
consing fell from 439.66 to 337.35 MB, and collections outside loading
fell from 111 to 87. Treat these as single diagnostic observations.

## Private x86-64 T1 labels

An x86-64 branch can refer to a label before its address is known.
The emitter keys its table by identity and later writes the bound
offset into the fixup. Previously each private label ran GENSYM,
including FORMAT to print a counter value which the emitter never
read. FRESH-LABEL now makes a new uninterned symbol with the same
short spelling on each call. The regression test binds two such
labels across table growth and checks that the counter stays put.

[COMPILE-FILE timings](label-compile.csv) compare b05ccd101, the same
tree with the label change, and SBCL 2.6.10-1.fc44 on Linux x86-64.
Use the 21-triple compiler_cost.py procedure above on CPU 3. Times
are medians per file. Each paired ratio is the median across pairs
with a 95% bootstrap interval using 10,000 resamples, Random(2026)
per row. Independent medians and paired ratios can diverge on this
shared workstation.

| Functions | Before ms | After ms | SBCL ms | Paired after/before (95% interval) |
|---:|---:|---:|---:|---:|
| 0 | 0.502 | 0.509 | 0.030 | 1.001 (0.991–1.035) |
| 1 | 0.869 | 0.802 | 0.279 | 0.923 (0.916–0.953) |
| 20 | 6.526 | 6.126 | 3.360 | 0.831 (0.657–1.038) |
| 100 | 31.156 | 24.261 | 17.496 | 0.779 (0.765–0.822) |

An earlier experiment stored fixups and resume records in pages of
32 triples. All 51 controlled FASL payloads matched, but the
100-function ratio was 1.017 (1.008–1.031) and the 11-pair clean
Babel ratio was 1.016 (0.994–1.028). That change was discarded before
the label comparisons. The emitter still uses ordinary lists for
these records.

[Eleven randomized triples](babel-labels.csv) used babel_compare.py
as in the preceding source comparison. All eleven clean requests
improved. The cached interval includes 1. SBCL used the same ports
with its normal reader features and emitted style warnings. Compare
the binaries within each run since load on the workstation varied.

| ASDF request | Before ms | After ms | SBCL ms | Paired after/before (95% interval) |
|---|---:|---:|---:|---:|
| Clean | 4,896 | 4,161 | 2,068 | 0.859 (0.824–0.889) |
| Cached | 285 | 259 | 183 | 0.967 (0.722–1.008) |

For the [before](label-before.csv) and [after](label-after.csv)
diagnostics use the macro validation procedure with
`--emitter --widths` added to instrument.py. All 74 x86-64 label
sites are marked. These markers and the argument length walks affect
CPU times, so use the uninstrumented triples above for elapsed time.

Outside FASL loading there were 103,468 private labels, plus 489
during loading. List allocation charged to their combined marker
fell from 59,879,232 bytes to zero. The symbols themselves and their
names still need storage. Total request consing went from 337.35
to 277.45 MB and collections outside loading went from 87 to 71.
Fixup and resume insertion accounted for 17.60 and 14.28 MB of
conses in both probes. Multiplying argument counts by 16 bytes per
cons gives 4.53 MB of local EMIT and 5.37 MB of global OCTETS rest
lists outside loading. These are estimates because the markers run
after rest argument binding and allocations are published in batches.

Compiler-private labels no longer advance *GENSYM-COUNTER*. As a
result, later source expansions can pick different generated names.
The strict build_pair.py comparison reported a mismatch even after
sorting Babel's encoding iteration as above. For all 51 controlled
files, compare the 779 raw action graphs in order and compare each
action's native section including its count and lengths. All 1,056
EGC1 bodies matched byte for byte. In the 464 differing graphs,
compare layout.records at the same node indices. All 8,928 differing
nodes were uninterned symbols with the same encoding tag and the same
name prefix after removing trailing decimal digits. All references
and all other records matched. The ordinary comparison still rejects
these changes.

### Binary LOGIOR and numeric equality

Compare a5bf915e9 with the two compiler macros on Linux x86-64, pinned
to CPU 3 alongside other builds. SBCL was 2.6.10-1.fc44. Use the same
[compiler_cost.py](compiler_cost.py) and [babel_compare.py](babel_compare.py)
triples as for private labels. Timings are independent medians. Ratios
are medians of paired after/before times with percentile intervals from
10,000 resamples of whole pairs (Random(2026), indices 250 and 9750).

| Request | Before ms | After ms | SBCL ms | Ratio (95% interval) |
|---|---:|---:|---:|---:|
| [100 definitions, 21 triples](binary-compile.csv) | 24.854 | 24.521 | 17.834 | 0.997 (0.985–1.013) |
| [Clean Babel, 11 triples](babel-binary.csv) | 4069 | 4086 | 2113 | 1.036 (0.952–1.076) |
| [Cached Babel, 11 triples](babel-binary.csv) | 260 | 256 | 180 | 0.996 (0.809–1.006) |

A separate instrumented clean request built 51 FASLs on each side.
With instrument.py --cpu --request --compiler --lower --allocations,
count the length of nonempty numeric rest lists at function entry
within EMIT (including FINISH) during lower_cost.py's Babel request.
Before, 368,256 binary LOGIOR calls needed two cells each and 573,113
binary equality calls needed one each. Neither reached the variadic
entry after the change. All 91 three-argument equality calls remained.
At 16 bytes per cell this removes 20,954,000 bytes of rest lists.
Total measured request consing fell from 277.45 to 255.14 MB and
collections outside loading from 71 to 63. These are single diagnostic
runs. The uninstrumented timings do not establish a speedup.

### GENSYM decimal suffixes

The baseline is cd8460cb8 with the corrected dynamic counter. Use
the CPU, workload, SBCL version and paired resampling procedure from
the binary numeric comparison above. Compare within this run only.

| Request | Before ms | After ms | SBCL ms | Ratio (95% interval) |
|---|---:|---:|---:|---:|
| [100 definitions, 21 triples](gensym-compile.csv) | 24.354 | 23.387 | 17.732 | 0.965 (0.932–0.984) |
| [Clean Babel, 11 triples](babel-gensym.csv) | 4170 | 4026 | 2115 | 0.967 (0.863–1.006) |
| [Cached Babel, 11 triples](babel-gensym.csv) | 260 | 271 | 181 | 0.983 (0.820–1.160) |

The 100-definition compile improved. Both Babel intervals include 1.
The clean build used pinned ports and checked conversion after loading
all 51 FASLs. The cached medians and paired ratio differ on this shared
machine.

In a separate disposable tree for each revision use the updated
instrument.py with --cpu --request --compiler --lower --allocations
--gensym, then make and run lower_cost.py. The marker covers the name
and symbol construction after the counter update. On the clean Babel
request outside loading, 19,385 calls on each side took 157.24 ms
and 20.34 ms of instrumented CPU respectively. List allocation charged
to that marker fell from 11,251,584 bytes to zero. Each symbol and its
name still require storage. Timings above exclude the probes.

### Standard symbols in the resident compiler

Compare 00195799f (including bignums) with that same revision plus
the resident STANDARD-NAME transform. This experiment predates the
independent GENSYM bignum fix. Use the same CPU 3, compiler_cost.py,
babel_compare.py, SBCL 2.6.10-1.fc44 and paired percentile procedure
as for binary numeric calls above. Other jobs shared this x86-64 Linux
host. Each block used a random order and fresh processes.

| Request | Before ms | After ms | SBCL ms | Ratio (95% interval) |
|---|---:|---:|---:|---:|
| [100 definitions, 21 triples](standard-compile.csv) | 25.131 | 23.568 | 17.831 | 0.952 (0.930–0.987) |
| [Clean Babel, 11 triples](babel-standard.csv) | 4094 | 3850 | 2074 | 0.952 (0.902–0.960) |
| [Cached Babel, 11 triples](babel-standard.csv) | 282 | 272 | 182 | 1.007 (0.768–1.071) |

The clean build and the larger synthetic compile improved. Cached
loading is inconclusive. A separate verification used the sorted
Babel encoding order described above. All 51 payloads after the 52-byte
file header matched byte for byte, covering 779 actions and 1,056 native
bodies. The timing runs use the ordinary pinned sources.

For a separate count, instrument both disposable builds with --cpu
--request --compiler --lower --allocations. Insert a dedicated marker
at entry to STANDARD-NAME in compiler/bootstrap/expand.lisp. Increment
one counter per innermost active phase in the request stage before
normal timer dispatch, then return without changing the timer stack.
On lower_cost.py's clean Babel request, total calls fell from 3,522,818
to 962,967. Lowering went from 2,784,795 to 942,555 and expansion from
680,073 to 15,816. These counts exclude startup. This probe measures
lookup frequency only and was absent from the timing comparisons.

### Control operator membership

LOWER-SEED used to search ten names on each control form test. Reuse
the target symbols in the session's lowering groups. The previous
entry's count probe on the isolated change dropped from 962,967 to
38,907 STANDARD-NAME calls on a clean request, including 942,555 to
18,035 in lowering.

Both comparisons below use Linux x86-64, SBCL 2.6.10-1.fc44 and the
paired resampling procedure from the binary comparison. The first
isolates control membership on 9661a5ed0, before the independent
GENSYM bignum fix. The second compares 827785b75 with both resident
name resolution and control membership on that same bignum baseline.
Use compiler_cost.py for 21 triples and babel_compare.py for the
indicated number of triples, pinned to CPU 4 and CPU 3 respectively
for the two experiments.

| Experiment and request | Before ms | After ms | SBCL ms | Ratio (95% interval) |
|---|---:|---:|---:|---:|
| Control [100 definitions](control-compile.csv) | 24.005 | 22.879 | 17.918 | 0.930 (0.796–0.986) |
| Control [clean Babel, 11 triples](babel-control.csv) | 3908 | 3684 | 2062 | 0.948 (0.856–1.002) |
| Control [cached Babel](babel-control.csv) | 266 | 264 | 181 | 1.006 (0.910–1.084) |
| Combined [100 definitions](combined-compile.csv) | 23.301 | 21.606 | 17.288 | 0.945 (0.923–0.954) |
| Combined [clean Babel, 15 triples](babel-combined.csv) | 4175 | 3316 | 2125 | 0.801 (0.765–0.809) |
| Combined [cached Babel](babel-combined.csv) | 261 | 258 | 177 | 0.973 (0.964–0.992) |

The isolated 100-definition compile improved. Both isolated Babel
intervals include 1. The combined clean improvement is larger than the
individual results suggest. The runs differ in placement and machine
load, so the combined result cannot assign a percentage to either
change. Cached effects were small and inconsistent across experiments.

The ordinary combined builds produced 11,138,518 and 11,142,932 bytes
across 51 FASLs. For each comparison separately, rerun the sorted
encoding control described above. All payloads after the 52-byte
header matched, including 779 metadata graphs and 1,056 native bodies.

### File compilation environment snapshots

On Linux x86-64 (Core Ultra 7 255H), compare 0c7d3775a with the same
build copying hash table storage. COMPILE-FILE inherits seven tables
by value. A new session in the saved ASDF binary already has 1,274
helper entries. Copying occupied pages preserves slot offsets, holes
and cached hashes while keeping writes local to each compilation.
The function table still needs its own pass to reset :LOADED state.

[COMPILE-FILE samples](table-copy-compile.csv) from
`taskset -c 3 python3 bench/fasl/compiler_cost.py BEFORE AFTER sbcl`.
Binary IDs 0, 1 and 2 follow command line order. Each function adds
a literal to its argument. Times include writing the FASL. Medians
and paired after/before ratios use 21 randomized triples, with the
same 10,000-resample percentile intervals as the earlier experiments.

| Definitions | Before ms | After ms | SBCL ms | Paired ratio (95% interval) |
|---|---:|---:|---:|---:|
| 0 | 0.522 | 0.209 | 0.029 | 0.403 (0.378–0.414) |
| 1 | 0.793 | 0.456 | 0.293 | 0.589 (0.557–0.595) |
| 20 | 6.891 | 6.632 | 3.384 | 0.934 (0.718–0.955) |
| 100 | 23.331 | 21.518 | 17.392 | 0.958 (0.931–0.986) |

[Separate probes](table-copy-parts.csv) on CPU 4 used two persistent
REPLs, one per EGCL binary. In EGCL.XC, define one function per case
with body `(let ((s (resident-session))) (dotimes (i n t) BODY))`.
Warm each once, then use alexandria.py's request timer with n=100,
dividing elapsed time by 100. Shuffle cases then binary order per case
with Python Random(2026). Medians over 15 blocks, in microseconds:

| Case | Body | Before | After |
|---|---|---:|---:|
| 0 | `(fasl-table (session-helpers s))` | 335 | 82 |
| 1 | PROGN of the same call for helpers, macros, compiler-macros, constants, types, place-expanders and layouts | 398 | 102 |
| 2 | `(write-native-file "test.fasl" #())` | 35 | 36 |
| 3 | `(compile-file "test.lisp" :output-file "test.fasl" :verbose nil :print nil)` on an empty file | 508 | 199 |

These probes overlap. The seven copies account for most of the change
on empty input. Larger files still pay for lowering and emitting each
function. Timing varied with concurrent builds on the shared machine.

### Reusing the numeric primitive list

LOWER-SEED assembled a list of 16 symbol/operation pairs on every
definition with the number library present. Use the same read-only
operator group as other private symbols. The file session owns the
list. A body retains its own lexical environment, package-sensitive
source expansion and link indices.

To measure allocation on e33644a9e and the change, repeat the macro
validation experiment above with instrument.py and lower_cost.py.
Compare the sum of cons_bytes over all phases for each source, since
the first construction shifts from lowering into action building.
The [allocation counts](numops-cons.csv) are single diagnostic runs.
For ten compilations of a one-definition file, both versions allocated
321,040 bytes of conses. For ten compilations of 100 definitions, the
total fell from 24,968,704 to 24,240,064 bytes. That saves 736 bytes
for each of the 990 subsequent definitions. Babel's clean request
fell from 222,382,848 to 221,275,648 bytes of conses.

Uninstrumented x86-64 Linux releases on CPU 3, Core Ultra 7 255H,
SBCL 2.6.10-1.fc44. Same paired bootstrap procedure as above.
The [compiler_cost.py run](numops-compile.csv) used 21 randomized
triples. Absolute values are separate medians. Ratios and intervals
use paired samples, which matters under variable machine load.
The [babel_compare.py run](babel-numops.csv) used 11 triples.

| Workload | Before ms | After ms | SBCL ms | Paired ratio (95% interval) |
|---|---:|---:|---:|---:|
| Empty | 0.206 | 0.208 | 0.031 | 1.019 (1.010–1.036) |
| 1 definition | 0.849 | 0.479 | 0.293 | 1.012 (0.988–1.026) |
| 20 definitions | 6.100 | 6.137 | 3.457 | 0.987 (0.970–1.011) |
| 100 definitions | 22.306 | 22.274 | 17.994 | 0.994 (0.943–1.020) |
| Clean Babel | 3439 | 3494 | 2031 | 0.985 (0.972–1.095) |
| Cached Babel | 260 | 258 | 180 | 0.992 (0.794–1.034) |

The empty-file case was slightly slower in this run, even though it
builds no group. Other paired intervals include 1. This change saves
allocation. The timing data do not establish a speedup.

### Reusing nursery closure storage

Compare 7e5c356b4 and the runtime change with the same Lisp closure
representation. On evacuation, the collector still copies live objects
and updates roots, cards and identity hashes. The nursery keeps the
fixed-size allocations and address index for the next batch of closures.
Only the active prefix is visible. The next collection releases the pool
if fewer than half its slots were used.

On Linux x86-64 (Core Ultra 7 255H), run from the checkout:

```sh
taskset -c 3 python3 bench/fasl/closures.py BEFORE AFTER
taskset -c 3 python3 bench/fasl/closures.py BEFORE AFTER --record --pairs 11
taskset -c 4 python3 bench/fasl/compiler_cost.py BEFORE AFTER sbcl
taskset -c 3 python3 bench/fasl/babel_compare.py BEFORE AFTER
```

Each pair uses two fresh processes in randomized order. Each process
defines a function returning a closure over its argument, then creates
and immediately calls a fresh closure on every iteration of a loop.
After 1,000 warmup calls the three requests below run in order. Timings
include the REPL request and check the last result. Use the paired
percentile bootstrap described above, resampling whole process pairs
separately for each row.

| [Unrecorded requests, 21 pairs](closures.csv) | Before ms | After ms | Paired ratio (95% interval) |
|---|---:|---:|---:|
| First 100,000 | 14.98 | 17.32 | 1.165 (1.136–1.189) |
| First million | 112.02 | 64.29 | 0.575 (0.569–0.585) |
| Second million | 101.76 | 54.69 | 0.536 (0.529–0.541) |

The initial burst pays to populate a separate index. In [11 recorded
pairs](closures-events.csv), median collection counts were 1, 8 and 7
in both builds. Summed gc-moved duration in the second million fell
from a median 17.58 ms to 2.11 ms. This event excludes the outer stack
walk. The separate timing runs cannot be subtracted for attribution.

Replaying the same definitions and four loop calls via stdin under
`/usr/bin/time -f %M` on CPU 4 gave median peak RSS of 94,528 KiB
before and 100,648 KiB after over nine fresh processes each. This
workload trades initial cost and memory for sustained throughput.

The short compiler cases regressed slightly. The first run overlapped
other tests on the host. The second used `--pairs 41` on the same CPU.
The 11 Babel triples include fresh caches and separate cached requests,
checking 51 files and a UTF-8 round trip each time. SBCL 2.6.10-1.fc44
provides context for these comparisons. Neither Babel interval excludes 1.

| Workload | Before ms | After ms | SBCL ms | Paired ratio (95% interval) |
|---|---:|---:|---:|---:|
| [100 definitions, 21 triples](closures-compile.csv) | 22.96 | 23.50 | 18.43 | 1.022 (1.002–1.224) |
| [100 definitions, 41 triples](closures-repeat.csv) | 22.30 | 23.28 | 18.06 | 1.014 (1.006–1.034) |
| [Clean Babel](babel-closures.csv) | 3204 | 3376 | 1997 | 1.005 (0.935–1.041) |
| [Cached Babel](babel-closures.csv) | 263 | 267 | 184 | 1.023 (0.990–1.124) |

### Nursery pages for closures

Compare 824ee8078c with 1,024 closures per page on Linux x86-64
(Core Ultra 7 255H). Index one address per page and validate the pinned
function using its header. A page holds 48 KiB of closures. Live objects
still move independently. Use the same request protocol and paired
median ratios with 10,000 bootstrap resamples as above. Some builds
and tests ran concurrently on this machine.

Run [closures.py](closures.py) with BEFORE AFTER on CPU 3. Each call
creates a closure capturing one integer and immediately invokes it.
[21 timing pairs](closure-pages.csv) and [11 separate pairs with
--record](closure-pages-events.csv) gave the following medians.

| Calls | Before ms | After ms | Paired ratio (95% interval) | Collections both | GC event ms before → after |
|---|---:|---:|---:|---:|---:|
| First 100k after warmup | 17.46 | 10.72 | 0.617 (0.604–0.639) | 1 | 4.29 → 4.12 |
| First million | 62.37 | 47.97 | 0.801 (0.783–0.822) | 8 | 3.49 → 4.14 |
| Second million | 51.83 | 43.56 | 0.837 (0.809–0.880) | 7 | 2.18 → 1.94 |

The first million improved despite higher recorded GC time in the
separate event runs. Median peak RSS on CPU 3 fell from 100,696 to
91,948 KiB over nine fresh processes each using the same stdin replay
and /usr/bin/time procedure as above.

Run [closures.py sbcl AFTER](closure-pages-sbcl.csv) on CPU 4, 21 pairs.
Here the before column is SBCL 2.6.10-1.fc44. Medians for the second
million were 10.69 ms (SBCL) and 43.83 ms (EGCL), paired ratio 4.100
(3.991–4.250). SBCL disassembly of PROBE retains both calls. In MAKER
the allocation fast path advances the thread's free pointer inline.

```asm
mov rdx, [r13+112]    ; next free address
lea rax, [rdx+32]     ; reserve space including the captured value
cmp rax, [r13+120]    ; past the end of the allocation region?
ja  slow
mov [r13+112], rax
```

See SBCL 20b0efd74 src/compiler/x86-64/alloc.lisp, MAKE-CLOSURE and
EMIT-ALLOCATION. EGCL calls the instance helper to allocate a 48-byte
record with an environment word and a pinned body reference. The test
includes creation, dispatch, loop overhead and GC. It does not isolate
the cost of the helper.

[COMPILE-FILE](closure-pages-compile.csv) used compiler_cost.py BEFORE
AFTER sbcl --pairs 31 on CPU 4, with binary IDs in command line order.
[Babel](babel-closure-pages.csv) used babel_compare.py BEFORE AFTER
on CPU 3 for 11 triples with 51 files and a UTF-8 check.

| Request | Before ms | After ms | SBCL ms | Paired after/before ratio (95% interval) |
|---|---:|---:|---:|---:|
| Empty file | 0.220 | 0.211 | 0.031 | 0.974 (0.949–0.988) |
| 1 definition | 0.495 | 0.472 | 0.316 | 0.980 (0.956–0.992) |
| 20 definitions | 6.935 | 6.402 | 3.499 | 0.957 (0.941–0.984) |
| 100 definitions | 23.533 | 22.386 | 18.052 | 0.969 (0.951–0.971) |
| Clean Babel | 3621 | 3441 | 2089 | 0.956 (0.842–1.083) |
| Cached Babel | 275 | 286 | 181 | 0.972 (0.935–1.292) |

The 100-definition compile improved modestly. Both Babel intervals
include 1. Clean requests include ASDF planning and loading the new
files, so they cannot measure compiler throughput in isolation.

### Direct iteration over metadata records

Compare d2b49d040 with indexed traversal of simple vectors, indexed
emission of their edges and packed octets, and synchronous use of the
octets during FASL encoding. The writer still assigns graph IDs before
visiting the children. The same reader, validation, Core records and
native code apply. The 100-definition file matched byte for byte except
for the build fingerprint at offsets 12–43. So did all 51 Babel files
under build_pair.py --pairs 1 using the sorted mapping control above.

Use compiler_cost.py BEFORE AFTER sbcl on Linux x86-64 with binary
IDs in command line order and SBCL 2.6.10-1.fc44. CPU 4 ran [21
triples](record-compile.csv) and CPU 3 ran [31](record-repeat.csv).
The first run overlapped bootstrap tests. Times are medians. Ratios
are medians of paired after/before times and use percentile intervals
from 10,000 resamples with seed 2026. A ratio of medians can differ
considerably from a median of ratios, especially for 20 definitions.

| Request | Before ms | After ms | SBCL ms | Paired ratio (95% interval) |
|---|---:|---:|---:|---:|
| CPU 4, 100 definitions | 21.32 | 20.01 | 17.37 | 0.939 (0.906–0.951) |
| CPU 3, empty file | 0.204 | 0.199 | 0.029 | 0.982 (0.968–1.005) |
| CPU 3, 1 definition | 0.455 | 0.440 | 0.300 | 0.973 (0.961–0.987) |
| CPU 3, 20 definitions | 6.18 | 3.86 | 3.42 | 0.933 (0.919–0.951) |
| CPU 3, 100 definitions | 21.34 | 18.47 | 17.53 | 0.934 (0.912–0.948) |

[Phase control](record-phases.csv) on CPU 4 used five fresh processes
each, candidate (pr-record) then baseline (pr-indexpool) in each pair.
Use instrument.py --cpu --request --compiler --lower --allocations
--collections --census in disposable trees. For sample_text(100)
from compiler_cost.py, send MEASURE as the first form, (measure-file 20)
as the second and four integers as the remaining forms. The exclusive
request timers cover 2,000 definitions per process. Median graph time
fell from 57.44 to 46.70 ms and encoding from 47.34 to 35.95 ms. Cons
bytes attributed to these two phases fell from 7,168,000 to 3,168,000.
This excludes other heap objects. Use the uninstrumented comparisons
above for end-to-end performance.

The [Babel comparison](babel-record.csv) used the original ports,
babel_compare.py BEFORE AFTER on CPU 3, 11 randomized triples with
a UTF-8 round trip and unchanged caches on reload. Other builds and
tests ran concurrently.

| Request | Before ms | After ms | SBCL ms | Paired ratio (95% interval) |
|---|---:|---:|---:|---:|
| Clean Babel | 3475 | 3211 | 2156 | 0.955 (0.946–0.957) |
| Cached Babel | 256 | 272 | 264 | 1.121 (0.996–1.335) |

The cached ratio was noisy. An isolated repeat using loader_pair.py
--babel --pairs 31 on CPU 3 and loader_report.py gave [250.86 to
249.07 ms](record-cached.csv), ratio 0.998 (0.948–1.093). Neither
experiment established a cached change. The clean improvement includes
compilation, planning and loading.

### Single-source sequence operations

Compare f6d14d351 with a direct FUNCALL for one input sequence.
The multi-input case still uses APPLY. On Linux x86-64 CPU 3,
run [mapping.py](mapping.py) BEFORE AFTER. It also invokes SBCL
2.6.10-1.fc44. The [21 randomized triples](mapping.csv) use fresh
processes. A shared probe takes the operator and predicate at runtime.
Each operation warms up with two traversals, then runs 50 traversals
of a 10,000-element vector. EVERY succeeds throughout and SOME never
finds a match, so each case visits 500,000 elements. DISCARD calls
MAP with a NIL result type. Times include one REPL request. Ratios
use paired medians with 10,000 bootstrap resamples and seed 2026.

| Operation | Before ms | After ms | SBCL ms | Paired ratio (95% interval) |
|---|---:|---:|---:|---:|
| MAP NIL | 24.74 | 5.40 | 1.19 | 0.227 (0.218–0.319) |
| EVERY | 17.43 | 5.76 | 2.30 | 0.332 (0.327–0.336) |
| SOME | 17.04 | 5.47 | 2.36 | 0.324 (0.317–0.334) |

[compiler_cost.py BEFORE AFTER sbcl](mapping-compile.csv) on CPU 4
used 21 triples with IDs in command line order. For 100 definitions
the medians were 19.10, 20.37 and 17.56 ms. The paired ratio was
0.989 (0.970–0.998). The direction differs between the paired
comparison and the separate medians. The effect is small.

[babel_compare.py BEFORE AFTER](babel-mapping.csv) on CPU 3 used
11 randomized triples with the 51-file cache and UTF-8 checks.
Some runs overlapped local tests.

| Request | Before ms | After ms | SBCL ms | Paired ratio (95% interval) |
|---|---:|---:|---:|---:|
| Clean Babel | 3487 | 3431 | 2132 | 1.000 (0.926–1.027) |
| Cached Babel | 257 | 256 | 181 | 0.980 (0.889–1.009) |

Both Babel intervals include 1. The large speedups apply to the
sequence workloads above.

### Integer constants in file compilation

An integer already represents its target value. Against 0e087203f,
skip building and calling a helper for each integer DEFCONSTANT
initializer. The value still passes literal validation and the
constant redefinition check. Computed forms keep their existing
evaluation path.

[Resident compiler timings](integer-constants.csv) use Linux x86-64,
CPU 4, compiler_cost.py --constants BEFORE AFTER sbcl. Binary IDs
follow command line order. The 21 randomized triples used fresh
processes, the existing file warmup, and 0, 1, 20 or 100 integer
definitions per file. Times include writing the FASL. Medians and
paired ratios use the same 10,000-resample percentile intervals as
above. Concurrent tests contributed noise. The empty-file control
slowed slightly and its interval was particularly wide.

| Definitions | Before ms | After ms | SBCL ms | Paired ratio (95% interval) |
|---|---:|---:|---:|---:|
| 0 | 0.217 | 0.228 | 0.031 | 1.029 (1.011–1.871) |
| 1 | 0.387 | 0.281 | 0.128 | 0.710 (0.689–0.765) |
| 20 | 4.878 | 1.182 | 0.770 | 0.336 (0.221–0.432) |
| 100 | 16.288 | 6.415 | 2.658 | 0.383 (0.326–0.445) |

[A repeat](integer-constants-repeat.csv) with --pairs 31 on CPU 5
gave 16.97 to 6.41 ms for 100 definitions, paired ratio 0.392
(0.324–0.423). The empty file took 0.217 and 0.234 ms, ratio 1.056
(0.989–1.867). Neither workload estimates the change on ordinary DEFUNs.

The [bootstrap comparison](integer-constants-bootstrap.csv) uses a
different driver. As in tests/selfhost/run.sh, concatenate generated
abi.lisp and tests/selfhost/bits.lisp. Run egcl-bootstrap --tier TIER
--script FILE on CPU 3 in fresh processes, checking each result against
SBCL. The ABI prefix alone contains 188 integer constants. Three pairs
in each tier with randomized order (seed 2026) gave median wall times
of 19.09 to 8.10 seconds in T1 and 21.50 to 9.79 seconds in allocated
T2. These include starting SBCL and compiling the libraries.

### Local macros returning a quoted form

Extended LOOP introduces a separate LOOP-FINISH binding with a private
exit tag. When a local macro takes no arguments and its entire body is
one quoted form, its expander can capture that form and check arity.
Each binding keeps its own literal. Other macros still use the compiler.

On Linux x86-64 compare a3e9025c1 and the direct expander using
[compiler_cost.py --loops BEFORE AFTER sbcl](loop-macro-compile.csv)
on CPU 4. Each definition sums the integers below a supplied limit.
Binary IDs follow the command line. The table shows medians from 21
randomized triples, with 10,000 percentile bootstrap resamples of
paired ratios (seed 2026). Builds and tests overlapped these runs.

| Functions | Before ms | After ms | SBCL ms | Paired ratio (95% interval) |
|---|---:|---:|---:|---:|
| 0 | 0.222 | 0.225 | 0.032 | 1.020 (1.001–1.049) |
| 1 | 1.311 | 0.993 | 0.576 | 0.787 (0.576–0.811) |
| 20 | 20.81 | 16.06 | 8.06 | 0.756 (0.744–0.786) |
| 100 | 98.98 | 72.58 | 37.08 | 0.733 (0.720–0.883) |

In a separate 100-function compile, every native object matched byte
for byte. The metadata differed. Skipping expander compilation changes
generated symbol names. Removing numeric suffixes and the corresponding
name lengths from uninterned symbol records eliminated the differences.
Fresh processes loaded the files and returned (0 3 4950) from PROBE-0,
PROBE-45 and PROBE-99 with arguments 0, 3 and 100 respectively.

[Five bootstrap pairs per tier](loop-macro-bootstrap.csv) on CPU 3
used the same generated ABI prefix and bits.lisp procedure as above.
Median elapsed time fell from 7.49 to 2.58 seconds in T1 and 9.74 to
4.71 in allocated T2. In a separate SBCL cross-driver probe, log each
host COMPILE-HELPER call to stderr while compiling that input for T1.
Calls fell from 83 to 1. The full 4,614,897-byte native stream matched.

[Babel](babel-loop-macro.csv) used babel_compare.py BEFORE AFTER with
11 randomized triples on CPU 5 and the original ports. Each request
checked a UTF-8 round trip and each cached request reused all 51 files.

| Request | Before ms | After ms | SBCL ms | Paired ratio (95% interval) |
|---|---:|---:|---:|---:|
| Clean Babel | 3309 | 3488 | 2126 | 1.003 (0.943–1.130) |
| Cached Babel | 261 | 257 | 181 | 1.002 (0.723–1.021) |

Neither interval establishes a change in Babel time. The effect on
extended LOOP compilation is much clearer than on these requests.

### What SBCL compiles for LOOP

On Linux x86-64 with SBCL 2.6.10-1.fc44, compare
[LOOP expansion](https://github.com/sbcl/sbcl/blob/sbcl-2.6.10/src/code/loop.lisp)
and [top-level compilation](https://github.com/sbcl/sbcl/blob/sbcl-2.6.10/src/compiler/main.lisp#L1485-L1518).
For `(loop for i below n sum i)`, SBCL tests the bound, adds to
the sum, increments I and jumps back. EGCL at 7c2d9db55 also buffers
the next I, checks a first-pass flag and binds an unused accumulator
helper. Moving the first arithmetic step to the end of the body
removes all three for this case. A preceding body operation can
change the order of effects, and AND drivers must step in parallel.
Both keep the original stepping scheme.

[Resident COMPILE-FILE](loop-step.csv) ran compiler_cost.py BEFORE
AFTER sbcl --loops --pairs 21 on CPU 3. Times are medians in ms.
Ratios are medians of paired after/before times with 95% percentile
intervals from 10,000 bootstrap resamples (seed 2026). Separate medians
can order differently from paired measurements. Tests ran concurrently.

| Functions | Before | After | SBCL | Paired ratio (95% interval) |
|---|---:|---:|---:|---:|
| 0 | 0.222 | 0.222 | 0.033 | 0.984 (0.957–1.042) |
| 1 | 0.982 | 1.050 | 0.828 | 0.925 (0.889–0.942) |
| 20 | 15.98 | 13.84 | 8.04 | 0.857 (0.836–0.885) |
| 100 | 70.31 | 60.70 | 36.13 | 0.863 (0.840–0.876) |

The 100-function FASL shrank from 277,683 to 232,183 bytes. SBCL
wrote 48,783 bytes. EGCL includes Core for subsequent optimization.

In a separate untimed SBCL run, TRACE on SB-C::COMPILE-COMPONENT
and SB-REGALLOC:PACK showed 105 calls each for 100 loop functions.
Five components were top-level forms. Setting SB-C::TOP-LEVEL-LAMBDA-MAX
to zero increased those counts to 200 and 100 respectively. The
default threshold of 20 flushes when the pending list exceeds 20.
The function bodies still go through optimization and register allocation.

[SBCL control](sbcl-batch.csv) ran sbcl_batch.py on CPU 5 with 11
randomized pairs per case, 100 definitions, the same timing harness
and interval method, and tracing off. Some runs overlapped Babel.

| Source | Threshold 0 ms | Default ms | Default / zero (95% interval) |
|---|---:|---:|---:|
| Simple functions | 22.43 | 18.35 | 0.818 (0.759–0.840) |
| LOOP functions | 40.73 | 36.30 | 0.900 (0.623–0.912) |
| Integer constants | 5.18 | 2.63 | 0.517 (0.508–0.522) |

EGCL's FASL-ACTION already describes these definitions with load
operations and encodes each action's metadata separately. The SBCL
ratios measure the cost of its own initializer compilation strategy.

[Babel](babel-loop-step.csv) ran babel_compare.py BEFORE AFTER on
CPU 3 with 11 randomized triples and the original ports. Clean
medians were 3357, 3246 and 2039 ms for before, after and SBCL.
Cached medians were 247, 250 and 177 ms. The paired intervals
include 1 for both clean (0.949, 0.907–1.014) and cached (0.996,
0.672–1.038) requests. All cached loads reused 51 files and the
UTF-8 checks passed. A Babel speedup remains unproven.

### Copying adjustable FASL sections in blocks

The earlier SBCL comparison motivated a trial sharing the literal
graph walker and its EQ table across file actions. Clearing the table
between actions preserved independent graph IDs. In 11 exploratory
pairs of 100 simple definitions, the median time ratio was 0.990
(95% interval 0.979–1.181). We dropped that change.

Instead, PACK-FASL-SECTIONS can copy the owned backing store of an
adjustable octet vector in blocks of at most 4096 bytes. Each section
still contributes exactly LENGTH bytes, even with spare capacity.
Displaced views retain the element-wise fallback. On Linux x86-64,
build_pair.py BEFORE AFTER --pairs 1 with the controlled mapping order
above matched all 51 files outside the compiler fingerprint.

[packing.py BEFORE AFTER](packing.csv) on CPU 5 compared 342cf6780
and the new writer. Each process first packed 200 simple test files
to move the first large allocation burst outside the timed region.
Each case warmed five times and then packed 200 files of 100 sections
each. The same 512-byte payload was repeated in every section, with
128 extra bytes of capacity in the adjustable case. This measures
packing in memory, including allocation and result checks. It excludes
graph construction, encoding, checksum and disk writes.

| Section type | Before µs/file | After µs/file | Paired ratio (95% interval) |
|---|---:|---:|---:|
| Simple | 44 | 45 | 1.003 (0.978–1.019) |
| Adjustable | 233 | 45 | 0.191 (0.184–0.193) |

Use compiler_cost.py BEFORE AFTER sbcl for [simple functions](packing-compile.csv)
on CPU 3 and add --loops for [extended LOOP](packing-loops.csv)
on CPU 4. These runs and packing.py used 21 randomized blocks.
Babel used babel_compare.py BEFORE AFTER on CPU 3 and the original
ports in 11 randomized blocks. Some benchmarks and tests overlapped.
Times are medians in ms. Intervals use 10,000 percentile bootstrap
resamples of paired after/before ratios with seed 2026.

| Request | Before | After | SBCL 2.6.10 | Paired ratio (95% interval) |
|---|---:|---:|---:|---:|
| 100 simple definitions | 20.18 | 18.23 | 17.26 | 0.967 (0.866–1.002) |
| 100 LOOP definitions | 61.36 | 60.83 | 36.37 | 0.998 (0.968–1.053) |
| [Clean Babel](babel-packing.csv) | 3450 | 3287 | 2091 | 0.977 (0.891–1.037) |
| Cached Babel | 255 | 256 | 180 | 1.005 (0.805–1.129) |

The large local gain only affects a small part of compilation. None
of the four end-to-end intervals above resolves a change in time.

### Emitting packed octets into EMG1

Revision 01a7c74d7 packs finished sections in bulk. Earlier in the
pipeline, ENCODE-METADATA pushes each byte of a packed literal or
serialized Core vector individually. The resident writer now reserves
room and copies payloads of 16 bytes or more in chunks up to 4096.
SBCL still emits one octet at a time when hosting the cross-compiler.
An exploratory unconditional bulk copy slowed 8-byte graphs by 4.4%
in 21 pairs, motivating the cutoff.

[encoding.py BEFORE AFTER](encoding.csv) on CPU 4 used 21 randomized
pairs on Linux x86-64. Each graph has one octet vector, a fresh symbol
dictionary and 13 bytes of framing. The timer includes graph creation
from the vector, encoding and checks of the length and last byte.
The vector is allocated once per batch of 1000 graphs (100 for 8193
bytes). Medians below use microseconds per graph. Intervals here and
below use the median paired after/before ratio and 10,000 percentile
bootstrap resamples with seed 2026. Some tests and builds overlapped.

| Payload bytes | Before µs | After µs | Paired ratio (95% interval) |
|---|---:|---:|---:|
| 8 | 3.95 | 3.91 | 1.006 (0.989–1.029) |
| 16 | 4.08 | 3.95 | 0.991 (0.939–1.021) |
| 64 | 5.77 | 3.99 | 0.680 (0.672–0.703) |
| 512 | 18.61 | 4.12 | 0.218 (0.184–0.225) |
| 8193 | 275.01 | 8.23 | 0.034 (0.028–0.037) |

With mapping order controlled as above, build_pair.build produced
identical normalized bytes for every one of 51 Babel files. Scanning
the 779 EMG1 sections by node tag found 1,841 tag-12 records with
1,435,156 payload bytes. The 1,064 records meeting the cutoff account
for 1,432,309 of those bytes. The complete graphs occupy 3,239,117
bytes. The wire format and action order are unchanged.

Use compiler_cost.py BEFORE AFTER sbcl on CPU 4 for [simple functions](encoding-compile.csv)
and add --loops for [extended LOOP](encoding-loops.csv), 21 triples
each. [Babel](babel-encoding.csv) used babel_compare.py BEFORE AFTER
on CPU 3, 11 triples with the original ports. Medians are in ms.

| Request | Before | After | SBCL 2.6.10 | Paired ratio (95% interval) |
|---|---:|---:|---:|---:|
| 100 simple definitions | 18.88 | 19.44 | 17.57 | 1.009 (0.996–1.014) |
| 100 LOOP definitions | 60.50 | 60.08 | 36.66 | 0.992 (0.928–1.111) |
| Clean Babel | 3238 | 3180 | 2175 | 0.978 (0.902–1.133) |
| Cached Babel | 252 | 254 | 180 | 0.996 (0.979–1.308) |

All cached runs reused 51 files and the UTF-8 checks passed. All four
end-to-end intervals include 1. [Three separate clean Babel CPU
profiles](encoding-phases.csv) explain the limited scope of the win.
Use the disposable instrument.py --cpu --request --compiler procedure
above on the updated tree, CPU 5, with an empty home for every sample.
Median process CPU was 3251 ms. The exclusive encoding timer covered
102 ms across 779 sections, including the records written by other
branches of the encoder. Building the graphs took another 165 ms.
The largest measured phase was LOWER-SEED at 1039 ms, followed by
the rest of PROCESS-SOURCE at 552 ms and T1 emission at 518 ms plus
108 ms finishing objects. These diagnostic runs include timer overhead.

### Checking expanded syntax before Core lowering

SBCL [dispatches variable references and combinations separately](https://github.com/sbcl/sbcl/blob/sbcl-2.6.10/src/compiler/ir1tran.lisp#L630-L645).
EGCL additionally validates each changed expansion against the target
environment. At 01ef62175, even a small expansion created a hash
table and registered every pair. The revised checker spends its first
128 pair visits without hashing. All branches share this counter, so
a cycle or a tree with shared branches can cause at most 128 visits
before the ordinary EQ check starts. Unusual literals still take the
full graph path from the root.

During validation, a registered home package suffices. Otherwise
SYMBOL-HOME still checks individual exceptions such as shared host
syntax. Each visit uses the current package mapping. Serialization
continues to resolve individual spelling overrides first.

The prefix-only experiment kept the old symbol branch. On CPU 3
[11 triples](expansion-prefix.csv) with babel_compare.py BEFORE PREFIX
gave a clean ratio of 1.068 (1.030–1.113) during concurrent builds.
[A repeat](expansion-prefix-repeat.csv) without competing builds used
21 pairs in Python Random(2026) order, sampling before and after
without replacement for each pair. It gave 0.998 (0.925–1.030) clean
and 1.018 (1.0002–1.295) cached. The prefix alone did not establish
a Babel improvement.

For the combined change, [five diagnostic pairs](expansion-phases.csv)
used the disposable instrument.py --cpu --request --compiler --lower
procedure on CPU 5 with Random(2026) ordering and a fresh home per
request. Median exclusive CPU for 4,824 validations under expansion
fell from 289 to 200 ms. Another 361 checks fell from 120 to 89 ms.
GC outside loading increased from 49 to 50 collections in every pair
and from 269 to 307 ms at the median. The cause remains open in
eg2-7zbt. Instrumentation changes code layout and timing.

For uninstrumented releases, run compiler_cost.py BEFORE AFTER sbcl
--loops on CPU 4 with 21 randomized triples. [LOOP compilation](expansion-checks.csv)
includes writing the file. [Replacing BEFORE with PREFIX](expansion-packages.csv)
gave a 100-definition paired ratio of 0.995 (0.928–1.008), so this
workload alone cannot distinguish the incremental package check.
The compilation and diagnostic runs overlapped other tests.

[Babel](babel-expansion-checks.csv) used babel_compare.py BEFORE AFTER
--samples 21 on CPU 3 after the other builds finished. Original ports,
Linux x86-64, medians in ms. All intervals in this section use 10,000
percentile bootstrap resamples of paired ratios with seed 2026.

| Request | Before | After | SBCL 2.6.10 | Paired ratio (95% interval) |
|---|---:|---:|---:|---:|
| 20 LOOP definitions | 13.50 | 12.64 | 8.00 | 0.923 (0.894–0.943) |
| 100 LOOP definitions | 60.52 | 54.78 | 36.04 | 0.917 (0.894–0.934) |
| Clean Babel | 3148 | 3217 | 2149 | 1.000 (0.973–1.063) |
| Cached Babel | 247 | 246 | 176 | 1.005 (0.970–1.029) |

The paired ratios show a reduction for LOOP compilation. Both Babel
intervals include 1. All cached requests reused 51 files and the UTF-8
checks passed. A separate controlled build with sorted mappings matched
all 51 files outside the build fingerprint.

### Copy-on-write compiler snapshots

On Linux x86-64, compare 5f2995431, snapshots and SBCL 2.6.10 in that
order. Each COMPILE-FILE inherits seven tables. Sharing both directories
until a write still copied the largest table for every file because
INSTALL-CONSTANT-QUERY replaces CONSTANTP. The first replacement now
copies the entry directory and the affected page. Other pages and all
bucket chains stay shared. A second write copies the remaining state
along with the private page. Adding or removing a key requires private
chains. Clearing a shared table starts with fresh directories.

[Compilation samples](compiler-snapshots.csv) use compiler_cost.py
BEFORE AFTER sbcl --pairs 31 on CPU 4. Each definition adds a constant
to its argument. Times include writing the file. [Babel samples](babel-snapshots.csv)
use babel_compare.py BEFORE AFTER --samples 15 on CPU 3 with the
original ports. A separate GC stress test ran concurrently and the
first compilation samples overlapped a hash table test. Times are
medians in ms. Ratios use paired after/before medians with 10,000
percentile bootstrap resamples per row using seed 2026.

| Request | Before | After | SBCL | Paired ratio (95% interval) |
|---|---:|---:|---:|---:|
| Empty file | 0.223 | 0.135 | 0.033 | 0.597 (0.576–0.613) |
| 1 definition | 0.468 | 0.374 | 0.318 | 0.789 (0.774–0.814) |
| 20 definitions | 6.248 | 5.984 | 3.503 | 0.952 (0.940–0.969) |
| 100 definitions | 20.892 | 20.765 | 17.954 | 0.980 (0.970–0.992) |
| Clean Babel | 3234 | 3277 | 2049 | 1.017 (0.966–1.072) |
| Cached Babel | 251 | 250 | 178 | 1.004 (0.883–1.305) |

The reduction is clearest for small files. Both Babel intervals include
1. All requests passed the UTF-8 check. In a separate build_pair.py
comparison with the sorted mapping control above, all 51 FASLs matched
apart from the compiler fingerprint.

## Idle safepoint checks (eg2-gzik)

On Linux x86-64, the runtime keeps an allocation callback installed even
when there is no work. In a release build of dd4de18a2, the poll routine
accounted for 6.8% of user cycle samples in a fresh build and 7.1% over
five cached loads. Ordinary polls now check the request byte before
saving registers or calling the runtime. Cons exhaustion still checks
the callback. A follow-up fresh build had no samples in the poll routine.

Six paired runs on a Core Ultra 7 255H, pinned to CPUs 6 and 7, used
the default collector and the pinned ports with both release builds.
Alternate which executable runs first. For each executable and pair,
use a new home and run the Babel driver once from source, then twice
in fresh processes with the same cache. Time ASDF after REPL readiness,
check UTF-8 and require unchanged timestamps on all 51 cached files.
The cached observation is the mean of its two requests. Intervals are
percentile bootstrap estimates for the median paired ratio with 10,000
resamples and seed 2026. These are local timings on one CPU placement.

| Request | Before median | After median | Paired after/before (95% interval) |
|---|---:|---:|---:|
| Source build and load | 3500 ms | 3190 ms | 0.914 (0.894–0.945) |
| Cached load | 316 ms | 285 ms | 0.902 (0.894–0.913) |

[Raw paired timings](babel-idle-polls.csv) include cache sizes. The
longer instruction encoding added 3,924 bytes across the 51 files.

A separate [six-pair comparison with SBCL](babel-idle-sbcl.csv)
(`egcl=0` denotes SBCL 2.6.10-1.fc44) used the same procedure.
SBCL ran without user or site initialization, with its bundled ASDF
and the ported sources' own optimization settings. Each implementation
used its own reader conditionals. SBCL emitted style warnings. Cache
sizes were 1,883,146 bytes for SBCL and 11,346,574 bytes for EGCL.

| Request | SBCL median | EGCL median | Paired EGCL/SBCL (95% interval) |
|---|---:|---:|---:|
| Source build and load | 2538 ms | 3195 ms | 1.266 (1.219–1.295) |
| Cached load | 240 ms | 285 ms | 1.193 (1.162–1.203) |

## Hash lookups during macro expansion (eg2-ahi0)

A Linux perf call graph on 527c930ef attributed 1,169 of 3,233 samples
in %FIND-ENTRY to the validation walker, including 265 via SYMBOL-PACKAGE.
The walker looks up cons identities to detect sharing and cycles, symbol
identities to find packages, and package identities to check membership.
MARK-LABEL accounted for another 332 samples. On a cached request,
36 of 163 samples involved FIND-SYMBOL looking up names, with none under
the validation walker. These diagnostic counts include startup. They
come from separate fresh and cached processes with EGCL_PERF_MAP enabled
and perf record -e cycles:u -g --user-callchains -c 150001 on CPUs 6,7.

A long flat list uses a loop for its CDRs. Budget 32,768 pair visits
across the entire expansion and at most 128 nested CAR traversals
before tracking each cons by identity. Hitting either limit enables
tracking for all remaining branches. Large flat literals such as Babel's
GBK mapping can now pass validation without hashing every pair.
The follow-up profile attributed 396 of 2,494 %FIND-ENTRY samples to
validation, including 251 via SYMBOL-PACKAGE. Cached loads saw three
validation samples out of 195. The general hash table and GC are unchanged.

[Six release pairs](babel-validation-hash.csv) used the same machine,
affinity and timing procedure as the idle safepoint experiment. The
original ports generated a different strings.fasl in each comparison.
The other 50 files matched after fingerprint normalization. For a
separate control, sort the mapping keys in INSTANTIATE-CONCRETE-MAPPINGS
as described above and run build_pair.py --pairs 6. All 51 normalized
files must match in each control pair. Only the original ports contribute
cached timings.

| Request | Before median | After median | Paired after/before (95% interval) |
|---|---:|---:|---:|
| Source build and load | 3191 ms | 2998 ms | 0.936 (0.914–0.954) |
| Cached load | 289 ms | 286 ms | 0.994 (0.983–1.023) |
| Sorted source build and load | 3171 ms | 2994 ms | 0.942 (0.930–0.959) |

All six sorted pairs matched. The source improvement survived the order
control. The cached interval includes 1, so no cached win is established.

## Native FASL planning and stamp paths (eg2-wnoi)

Compared f1336896 and the pathname changes on Linux x86-64, Core
Ultra 7 255H, CPU 3, default `make build`, pinned Babel ports, shared
host. The [15 pairs](babel-stamp-pairs.csv) use the uninstrumented
`babel.trial` driver, fresh ASDF-ready processes and separate homes.
Each binary built its own 51-file cache once. File timestamps stayed
fixed through the randomized trials (seed 2026). Median warm load
was 619.35 and 618.80 ms, UTF-8 check 10.18 and 10.35 ms, and the sum
629.99 and 626.76 ms. For the sum, the median paired ratio was
0.9949 with a 95% bootstrap interval of
[0.9908, 1.0044] (10,000 resamples, seed 2026). This does not establish
an end-to-end speedup.

Separate diagnostic images counted calls and read CPU microseconds
with CLOCK 1 around the named forms. Each column gives the median
of five cached requests in milliseconds. Timers include nested work,
so rows overlap. In particular the general method-selection timer
covers the %CACHED-APPLICABLE call in %DISPATCH throughout the
request, including cache hits and argument checks. It excludes
specialized routes that bypass that call. Clock overhead matters for
short operations.

| Operation | Calls | Before | After |
|---|---:|---:|---:|
| Load ASD | 3 | 20.000 | 20.050 |
| NEEDED-IN-IMAGE-P | 441 | 16.909 | 15.992 |
| Output query within NEEDED-IN-IMAGE-P | 441 | 16.252 | 15.299 |
| Output query during status computation | 327 | 2.349 | 2.391 |
| SAFE-FILE-WRITE-DATE | 108 | 1.121 | 0.943 |
| Render stamp key | 237 | 0.343 | 0.458 |
| Resolve stamp path including absolutization | 237 | 14.084 | 10.289 |
| Make stamp path absolute | 237 | 0.956 | 0.916 |
| Load compiled files | 51 | 477.461 | 475.125 |
| Select applicable methods from %DISPATCH | 20,499 | 40.182 | 38.527 |

A separate perf sample of the baseline cached request found 112
of 4,136 stacks in %CACHED-APPLICABLE, 51 in %MAKE-PATHNAME and 33
in %WRITE-PART (inclusive user cycles, period 250,003, frame pointers).
ASDF physicalizes the stamp key before querying FILE-WRITE-DATE.
Ordinary absolute names now skip logical-host lookup and repeated
component scans. Canonical paths use the private string from the
filesystem. Each query still resolves symlinks and reads timestamps
according to the existing ASDF session policy. Total allocation in
the diagnostic load fell from 59,895,632 to 59,473,040 bytes.
