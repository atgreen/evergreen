# Precompile the linked image with T2

Use a disposable Linux x86-64 archive. The opt-in builder makes the same
SSA compiler available in the build process as in the saved REPL.
Prepare the pinned Babel ports as in [babel.md](babel.md). From the root
of a checkout containing these scripts, run the following commands.

```sh
set -e
lab=$(mktemp -d "$PWD/build/prebuilt.XXXXXXXX")
git archive 09caf00 | tar -x -C "$lab"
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
