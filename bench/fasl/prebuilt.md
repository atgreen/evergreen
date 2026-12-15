# Precompile the linked image with T2

## Supported x86-64 release build

Use `make` and `make release` in separate clean checkouts of the same
revision, after `cargo fetch --locked`. The release cold compiler includes
the resident optimizer sources. Every linked definition goes through
the assigned x86-64 T2 backend without profile assumptions. The builder
publishes only after checking the restored ASDF, compiler, library and a
new REPL definition. Later user code and FASLs keep the ordinary policy.
The archived experiments below use an older build script and source patch.

The two builds on Linux x86-64 produced 7,622 linked definitions with
identical ordered names and entry index. The T1 executable took 40,848,752
bytes and the T2 executable took 40,447,968. The T2 image changed 6,720
native objects, including 762 of 805 names in packages starting with
ASDF or UIOP. Identical object bytes are possible across tiers.
`python3 tests/asdf/diagnostics.py --release` also checked 7,622 T2
perf labels followed by dynamically compiled code.

Run from a checkout with the pinned ports, using absolute executable paths
in T1 and T2. SBCL was 2.6.10. The default cache is private to each trial.

```sh
taskset -c 4 python3 bench/fasl/compiler_cost.py "$T1" "$T2" sbcl --pairs 21 --loops
taskset -c 3 python3 bench/fasl/babel_compare.py "$T1" "$T2" --samples 21
```

[LOOP compilation](release-loops.csv) uses binary IDs in argument order.
[Babel](release-babel.csv) uses before for T1 and after for T2. Times
are medians in ms. The last column gives median paired T2/T1 ratios
with 95% percentile intervals from 10,000 bootstrap resamples per row
using Python Random(2026).

| Request | T1 | T2 | SBCL | Paired ratio (95% interval) |
|---|---:|---:|---:|---:|
| Empty file | 0.126 | 0.119 | 0.031 | 0.944 (0.930–0.960) |
| 1 LOOP | 0.740 | 0.674 | 0.569 | 0.918 (0.909–0.946) |
| 20 LOOPs | 12.006 | 11.109 | 7.952 | 0.912 (0.897–0.929) |
| 100 LOOPs | 52.233 | 47.209 | 36.042 | 0.892 (0.887–0.907) |
| Clean Babel | 2617.7 | 2404.9 | 1810.7 | 0.918 (0.916–0.923) |
| Cached Babel | 246.7 | 228.0 | 176.8 | 0.915 (0.909–0.931) |

All cached runs reused 51 files and every UTF-8 check passed. Both
Babel intervals favor T2. SBCL remains faster on both requests.

## Historical profile selection experiment

Use a disposable Linux x86-64 archive. The opt-in builder makes the same
SSA compiler available in the build process as in the saved REPL.
Prepare the pinned Babel ports as in [babel.md](babel.md). From the root
of a checkout containing these scripts, run the following commands.

```sh
set -e
lab=$(mktemp -d "$PWD/build/prebuilt.XXXXXXXX")
git archive be7d4d7 | tar -x -C "$lab"
python3 -B bench/fasl/prebuild.py --prepare "$lab" t1 train hot all
taskset -c 3 python3 -B bench/fasl/prebuilt_babel.py "$lab" >"$lab/results.csv"
python3 -B bench/fasl/prebuilt_report.py "$lab/results.csv"
"$lab/build/hot/egcl-asdf"
```

Each executable lives at `$lab/build/POLICY/egcl-asdf`. The ordinary
build and application format stay unchanged. Rebuild all policies from
the same sources in a new directory when the compiler changes.

* **t1** uses ordinary T1 objects.
* **train** enables T1 heat counters without adding the linked Core
  archive or changing definition numbers. A clean run populates an
  isolated cache. A second process records heat on LOAD-SYSTEM and
  the UTF-8 check, then exits. Only this second run selects definitions.
* **hot** chooses a definition if any entry reaches 1,024 or any one
  backedge reaches 16,384 hits. The mask indexes the exact linked unit,
  including local functions and compiler helpers. Keep it with the unit.
* **all** selects every linked definition, including ASDF, UIOP, Lisp
  libraries and the resident compiler. None of the policies recompile
  the later Babel FASLs into T2.

The compiler emits the seed first for normal forwarding and home packing.
For each selected body it runs the non-speculative T2 pipeline and saves
only the resulting object in that slot. The regular verifier and linker
handle the unit before dump and again on restore. There are no speculative
guards, extra T1 fallback copies, training counters or startup promotions
in the measured images. An unsupported compilation fails the build.
This is profile selection only. No call targets or types are speculated.

The audit compares compiler fingerprints, entry, pools and ordered names,
normalizing only the embedded source path. Every hot-image object must
match its T1 or all-T2 counterpart byte for byte. A fresh process checks
that a saved ASDF function keeps its original behavior across redefinition.
The measurement driver shuffles the three variants within each round,
starts a fresh process per observation and checks both UTF-8 directions.
Three rounds use empty caches. The last clean cache per variant supplies
21 cached rounds, checking sizes and timestamps of all 51 files each time.
Startup includes the first package query. The check includes REPL costs.

## Indexed register allocation at be7d4d7

The current builder explicitly requests only the cold compiler image
and runs `egcl-bootstrap --cold-file`. This avoids building an unrelated
default REPL before the experiment. The benchmark patch also accepts
the older `egcl` bootstrap binary and training counter forms. Use
`09caf00` in the archive command for the earlier stack-only experiment.

Linux x86-64, Intel Core Ultra 7 255H. The timed application builds
start after bootstrapping and exclude training. All three images have
7,250 definitions, the same pools after pathname normalization, and
the same entry and names. The all-T2 image passed the saved REPL suite
after marking a private copy with the CLI footer.

| Policy | Build seconds | Executable bytes | Objects differing from T1 | ASDF/UIOP differences |
|---|---:|---:|---:|---:|
| T1 | 17.30 | 38,650,480 | 0 | 0 |
| Hot T2 | 22.64 | 38,642,656 | 275 | 32 |
| All T2 | 191.58 | 38,309,584 | 6,160 | 765 |

Training chose 375 definitions. The 275 changed objects account for
10,366,701 of 14,887,394 training entries and 7,827,192 of 8,003,421
backedges. The audit checked each selected object against the full
T2 build and each unselected object against T1.

[Raw results](prebuilt-indexed.csv) on logical CPU 3. Medians are in
milliseconds. The clean rows include compilation. Cached ratios use
the median of 21 within-round ratios to T1. Brackets give 95% paired
bootstrap intervals from `prebuilt_report.py`.

| Mode | Clean load, 3 rounds | Cached load | Cached ratio to T1 | Cached startup + load + UTF-8 |
|---|---:|---:|---:|---:|
| T1 | 9,082.7 | 334.2 | 1.0000 | 411.2 |
| All T2 | 8,666.2 | 313.5 | 0.9401 [0.9204, 0.9563] | 388.7 |
| Hot T2 | 8,885.6 | 316.3 | 0.9441 [0.9246, 0.9571] | 390.6 |

Both T2 variants reduced cached load time on this host. The hot build
obtained a similar benefit for about five seconds of extra build time
over T1. These runs compare saved code policies with the same allocator.
They cannot attribute the load improvement to fragment indexing or
establish how much any individual compiler pass contributed.

## Stack allocation at 09caf00

[Raw results](prebuilt-stack.csv) from CPU 3 on an Intel Core Ultra 7
255H. The machine was busy. Compare within-round ratios rather than
absolute times across experiments. Intervals are 95% bootstrap intervals
of median paired ratios. Clean measurements include dependency loads
and have just three observations per policy.

| Median | T1 | All T2 | Hot T2 |
|---|---:|---:|---:|
| Linked bodies sent to T2 | 0 | 5,700 | 344 |
| Objects differing from T1 | 0 | 179 | 37 |
| Differing ASDF/UIOP objects | 0 | 16 | 1 |
| Executable bytes | 30,771,920 | 30,743,008 | 30,765,360 |
| Startup, ms | 98.32 | 93.70 | 99.59 |
| Clean request, s | 7.65 | 7.64 | 8.09 |
| Cached request, ms | 355.40 | 353.60 | 350.54 |
| First conversion check, ms | 2.65 | 2.70 | 2.67 |

Cached wall ratios were 0.9940 [0.9172, 1.0264] for all and 0.9827
[0.9587, 1.0160] for hot. Cached process CPU ratios were 0.9890
[0.9830, 0.9966] and 0.9900 [0.9822, 1.0067]. Neither wall result
establishes a speedup. The selector used stack homes and the same
templates as T1 for most operations. Of 23 ASDF and nine UIOP hot
definitions, only ASDF/PLAN::MAKE-ACTION-STATUS changed bytes.

In one build, generating the images from an existing compiler took
21.0 s for T1, 63.8 s for all T2 and 17.1 s for hot T2. T1 and all
ran concurrently. The hot time excludes its 24.1 s training image
and the training workload. These are observations with different
contention, unsuitable for ranking build speed. Both T2 images passed
the complete tests/asdf/repl.py suite.

A [second stack build on CPU 4](prebuilt-stack-repeat.csv) selected the
same number of definitions and changed the same number of objects. Its
cached wall ratios were 1.0119 [0.9357, 1.1197] and 1.0094 [0.9288,
1.1365]. Process CPU ratios were 1.0046 [0.9912, 1.0125] and 1.0000
[0.9899, 1.0089]. Host load varied during both runs. The small process
CPU improvement in the first all-T2 series did not repeat.

The audit also groups training counts by whether the entire linked
object differs from its T1 counterpart. In the first stack build, the
hot policy changed bodies covering 1,128,292 of 13,509,496 entries
and 4,867,629 of 7,577,947 backedges. Counts describe frequency only.
A different object may still execute the same instructions on a given
path, and a single backedge can represent substantial work.

## Supplemental register allocation probe

A separate local snapshot added the in-progress resident register
allocator to both control and test images. This was an exploratory
measurement outside the committed stack build. Do not compare absolute
times between snapshots. The allocator sources were still being edited.
The snapshot used Git blobs 84868c4 for assign.lisp, 41b700a for
assigned-x64.lisp, a77890a for regalloc.lisp and 326596a for select.lisp.
It included the bootstrap REMOVE fix from 21ba63e. These working-tree
blobs may be unavailable in a fresh clone. Once the resident compiler
includes assigned-x64, the same builder detects it from build-cold.sh.

The training run selected 344 of 6,388 definitions. The hot image
changed 234 objects covering 7,361,140 of 13,508,528 entries and
7,376,702 of 7,578,886 backedges. The T1 and hot executable sizes
were 32,580,048 and 32,580,368 bytes. Building the latter took 44.8 s
after training. It passed tests/asdf/repl.py.

[21 paired cached loads](prebuilt-assigned-hot.csv) using loader_pair.py
--babel on CPU 4 took 310.13 ms for T1 and 309.63 ms for hot T2. The
paired wall ratio was 0.9947 [0.9916, 1.0066]. Including the UTF-8
check gave 0.9945 [0.9918, 1.0068]. Even with broader coverage this
does not establish a load-time win.

The supplemental all-assigned build exceeded 14 minutes. Two short
perf samples during compilation showed 47–49% of user cycles in
control dispatch. Mapping anonymous code pages back to compiler.cold
showed FRAGMENT-AT, fragment accessors and numeric comparisons in
both samples. These observations concern building the executable,
not loading Babel. Track the repeated linear searches in eg2-gfib.
