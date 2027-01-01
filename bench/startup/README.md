# Mapped REPL startup on Linux x86-64

## Read the saved executable through private mappings

Run `python3 bench/startup/saved.py 6 BEFORE AFTER` with 8efcb84
and the mapped build of `target/release/egcl-asdf`. For the original
Evergreen comparison use `/usr/local/bin/egcl` as BEFORE and append
`--evergreen`. Each binary reports ASDF 3.3.7 on its warmup run.
The measurement starts a fresh process with warm filesystem cache,
pipes in `(+ 3 4)` and waits through exit. Both experiments alternate
launch order, check every answer and include all 16 pairs.

| Before | Before ms | Mapped ms | Median paired ratio | Mapped wins |
|---|---:|---:|---:|---:|
| [8efcb84](saved-map-total-x64.csv) | 99.06 | 76.01 | 0.770 | 15/16 |
| [Evergreen 0.0.11](saved-map-evergreen-x64.csv) | 85.10 | 75.72 | 0.890 | 16/16 |

The mapped build reduced median minor faults from 17,996 to 10,700
against 8efcb84. It hashes the runtime prefix and checks the embedded
unit without copying either into a temporary vector. The code still
gets relocated and copied into the execution window. The installed
musl Evergreen binary has different build settings and prints a banner
and prompts. This comparison measures the actual CLI configurations.

## Reuse heap storage on restore

Run `python3 bench/startup/saved.py 6 BEFORE AFTER` with fresh ASDF
executables built by `compiler/bootstrap/build-asdf-repl.sh`. The base
is 3269c41. The reuse-only build changes runtime/src/heap/image.rs
and runtime/src/code/image.rs. The final build also requests zeroed
semispaces from the allocator in runtime/src/heap.rs. This lets Linux
defer backing untouched pages. Both retain the 1 GiB minimum reservation.

Each row is a separate 16-pair experiment with alternating launch order.
Times and minor page faults are medians per process. Fault counts come
from the change in child resource usage around one invocation. Ratios
are medians of the within-pair elapsed time ratios.

| Comparison | Before ms | After ms | Ratio | Minor faults before / after |
|---|---:|---:|---:|---:|
| [Base to reuse](saved-heap-reuse-x64.csv) | 105.73 | 102.69 | 0.963 | 21,828 / 19,850 |
| [Reuse to final](saved-heap-zero-x64.csv) | 104.16 | 95.18 | 0.917 | 19,850 / 17,978 |
| [Base to final](saved-heap-total-x64.csv) | 106.83 | 96.09 | 0.907 | 21,828 / 17,977 |
| [Evergreen to final](saved-heap-evergreen-x64.csv) | 85.45 | 96.14 | 1.120 | 13,627 / 17,977 |

The final build won 13 of 16 pairs against the base and one against
the installed Evergreen CLI. The last row uses `--evergreen` with
the same installed musl executable as the ordered-map comparison.

## Checking saved code with ordered stack maps

The [saved launch comparison](saved-verify-x64.csv) uses the driver
below with a clean 0f76a15 build and the ordered-map verifier. The
median fell from 123.81 to 102.85 ms through exit. The median paired
ratio was 0.822 and the new build was faster in all 16 pairs.

For context, [another 16 pairs](saved-evergreen-x64.csv) used
`python3 bench/startup/saved.py 6 /usr/local/bin/egcl AFTER --evergreen`.
Both reported ASDF 3.3.7. Installed Evergreen 0.0.11 (musl, --no-init,
banner and prompts) took 87.35 ms against 104.78 ms for EGCL. EGCL
won three pairs. This is a comparison of two existing CLI configurations,
with different runtimes and build options.

An isolated probe repeatedly passed all 5,992 function blobs from the
same packed ASDF image through object::verify on CPU 6. After one warmup
the median of eleven passes, retaining results until the end of each
pass, was 25.56 ms. Checking tagged stack slots in strictly descending
offset order took that to 14.76 ms. The maps phase alone fell from
11.55 to 0.44 ms. Reserving space from validated record counts, capped
at 4,096 elements per vector, brought the full pass to 11.98 ms.
These measurements exclude decoding the container, cold allocation
effects and freeing the returned objects. They are separate from the
single-launch phase measurements below.

## Saved ASDF executable with packed compiler code

Build `compiler/bootstrap/build-asdf-repl.sh` in clean trees at b828243
and with the packed linker. Pass the two resulting
`target/release/egcl-asdf` paths to `python3 bench/startup/saved.py 6 BEFORE AFTER`.
Choose an available CPU. The driver checks ASDF 3.3.7 once per binary
then alternates order over 16 pairs. Each process reads `(+ 3 4)` from
a pipe in an empty directory with no host Lisp on PATH. Time includes
process creation, reading the answer and shutdown. [Raw samples](saved-packed-x64.csv)
give 144.43 ms versus 120.22 ms median wall time, with a median paired
ratio of 0.830 and a decrease in every pair. This measures warm file cache
startup on one machine.

Separate instrumented builds timed five launches each. Median elapsed
milliseconds inside the saved unit loader were as follows.

| Phase | Separate pages | Packed |
|---|---:|---:|
| Decode names, strings and literal graph | 2.55 | 2.31 |
| Read and verify function records | 45.63 | 44.26 |
| Link including window allocation | 35.33 | 23.87 |
| Of which installation and binding | 26.43 | 13.34 |
| Set up symbols and helpers | 0.73 | 0.73 |
| Restore application window | 20.01 | 20.74 |

The probe excludes reading the outer container, input and shutdown.
The two experiments used separate builds. The phase medians cannot
account for all of the wall time difference.

The 5,992 bodies contain 8,162,302 instruction bytes. Linking the
unpublished compiler unit at 16-byte boundaries reduces the window
prefix through the last code page from 28,700,672 to 8,388,608 bytes.
The linker patches relative references with the new offsets and seals
the complete span RX before returning the window. The next independent
install starts on a fresh page. Units with profiling data retain separate
writable counter pages. The saved file format is unchanged. Startup
still verifies and relocates code in memory on every launch.

Run from the repository root after `compiler/bootstrap/build-cold.sh`.
Select an available logical CPU or omit the affinity setting.

```sh
EGCL_BENCH_CPU=4 bench/startup/run.sh 20 >build/startup.csv
```

The driver builds four release binaries in disposable copies of HEAD,
substituting the verifier from 4103cf8 or the working tree. Each has
an ordinary build and a build with exclusive wall timers. The probes
use checked source anchors and never enter the shipping runtime.
Each binary dumps its own matching core from the same cold image.
Build and dump time are excluded.

One warm-up per binary primes the file cache. Each subsequent block
runs each variant once, rotating the order. Every observation launches
a fresh process with PATH set to /nonexistent and an explicit core,
pipes in `(+ 2 3)` followed by EOF, and requires exactly `5` and a
successful exit. The parent measures from immediately before Popen
through receipt of the result line and through wait. The difference
includes pipe scheduling and OS teardown. These are warm-file startup
results, with no inference about disk-cold launches.

The CSV contains nanoseconds. In probe builds, `startup` runs from
entry into the CLI to the REPL input loop, `input` through reading EOF
after the first result, and `shutdown` through dropping both windows
and returning from the CLI. The timers pause the enclosing phase on
entry to a nested phase. `outside` is parent wall time less the three
internal intervals, including process creation, printing the timing
report and final process teardown. Use ordinary builds for latency.
Probe output goes to stderr only after teardown.

Allocation covers explicit window and heap construction, including
the W^X window reservations, helper arena, initial pools and old-space
capacity. Allocations internal to other operations, such as a verifier
hash set, stay charged to that operation. Relocation includes rebuilding
object indexes and updating pointers. Publication includes copying text,
initializing profile storage and changing page protections.

## Results for 4103cf8 and shared stack-map validation

Intel Core Ultra 7 255H, Linux x86-64, logical CPU 4, rustc 1.94.1,
20 blocks. The cold image SHA-256 was
`782dba6e45e57be5e93aa572f864f89df668224643e2d0ab5fb3c27d650e34c6`.
See [raw samples](linux-x64.csv). The earlier 235 ms observation came
from a separate series. The matched baseline here is 208.87 ms.

| Parent timing in ms, ordinary builds | Before | After |
|---|---:|---:|
| Median through first result | 205.81 | 79.45 |
| Median from result to exit | 3.08 | 3.00 |
| Median through exit | 208.87 | 82.52 |
| p95 through exit, nearest rank | 216.74 | 86.02 |

Median paired speedup was 2.52×. All 20 blocks improved. The
instrumented builds took 206.72 and 84.15 ms through exit, respectively.
Timer costs and between-run variation matter for small differences.

| Exclusive phase in ms, probe medians | Before | After |
|---|---:|---:|
| Read and decode cold image and library batch | 5.03 | 4.96 |
| Executable fingerprint | 6.58 | 6.65 |
| Verify stack maps | 124.91 | 4.11 |
| Other verification including checkpoints | 11.86 | 11.29 |
| Allocate windows, pools, helper arena and replacement heaps | 21.14 | 21.07 |
| Link, patch and install literal graph | 2.56 | 2.44 |
| Publish native code | 5.77 | 5.71 |
| Map core and check integrity | 0.52 | 0.52 |
| Relocate heap objects and rebuild indexes | 3.14 | 3.19 |
| Other restore and startup work | 1.79 | 1.78 |
| **Total to input loop** | **183.77** | **61.77** |
| First input including compilation, execution and output | 18.86 | 18.79 |
| Shutdown in runtime | 1.82 | 1.76 |
| Outside CLI timer | 1.83 | 1.81 |

Grouped rows sum the relevant counters per sample before taking the
median. Medians need not add up. The first expression spent 17.58 ms
in the compiler and 0.99 ms copying its unit after the change.

T1 supplies the same immutable live-location slice at every safepoint
in a body. The old verifier allocated a hash set and inserted every
location again at each PC. The verifier now remembers the last validated
slice separately for polls and returns within a single frame check.
Pointer and length must both match. PC order, bounds and site agreement
are still checked at every entry. This preserves the stricter register
rules at return sites.

The helper arena setup and replacement heap construction each cost
about 9.5 ms. Both reserve old space for the compiler. Reusing that
storage requires preserving the original heap until restore succeeds
(eg2-xa3i). The measured linking and publication times give little
reason to change executable storage for this workload.

## Current compiler image at a771928

The original 235 ms run had no phase timers. To isolate verification,
we reran the same four variants on CPU 4 of the same host and toolchain,
with 20 blocks and cold image SHA-256
`776c995d0e4c0f068467cd8930a0831d0a95e9f4fc3160f22fb78c247784e3e8`.
The runtime sources are identical at 286b91f and a771928. Both columns
use the new compiler image. Before substitutes the 4103cf8 verifier.

[Raw samples](linux-x64-a771928.csv) include all 80 timed launches.
Reproduce the table with
`python3 bench/startup/report.py <bench/startup/linux-x64-a771928.csv`.
The report checks that exclusive startup counters sum to startup and
that all stages plus the parent residual sum to elapsed time for every
probe. Times are medians except for nearest-rank p95. Result runs
through receipt of 5, tail from there through exit, and wall covers both.

| Time in ms | Before | After |
|---|---:|---:|
| result | 205.16 | 82.72 |
| tail | 3.22 | 3.05 |
| wall | 208.40 | 85.81 |
| p95 wall | 230.02 | 91.38 |
| Read and decode (probe) | 5.08 | 5.06 |
| Executable fingerprint (probe) | 6.60 | 6.63 |
| Stack-map verification (probe) | 127.96 | 4.16 |
| Other verification (probe) | 12.06 | 11.52 |
| Allocation (probe) | 20.90 | 20.90 |
| Link and install (probe) | 2.64 | 2.52 |
| Publish native code (probe) | 5.73 | 5.72 |
| Map and check core (probe) | 0.55 | 0.55 |
| Relocate and index (probe) | 3.36 | 3.35 |
| Other startup (probe) | 1.86 | 1.85 |
| startup (probe) | 187.20 | 62.28 |
| input (probe) | 20.34 | 20.28 |
| shutdown (probe) | 1.82 | 1.80 |
| outside (probe) | 1.84 | 1.81 |
| wall (probe) | 210.89 | 86.38 |

The 123.80 ms reduction in stack-map verification explains the
122.59 ms improvement in ordinary median process time within the
variation between builds. Of the 20.28 ms for the first input,
18.94 ms went to compilation and 1.10 ms to copying the generated unit.
Shutdown is the in-process part of the tail.

The largest remaining startup category is allocation. Helper setup
took 9.45 ms and replacement heaps took 9.32 ms. Deferring the first
old-space reservation would require checking fallback on incompatible
cores and preserving card indexes (eg2-xa3i). Leave that separate from
this measurement. No further loader changes were made in this run.

## Standalone application startup on Linux

Run these commands from the repository root with Python 3.11 or later.
Use separate release builds and keep profiles, compilation and other
heavy jobs off the machine while timing.

```sh
python3 bench/startup/apps.py --ocicl /usr/bin/ocicl ~/git/ocicl/ocicl version >build/reference.csv
python3 bench/startup/apps.py BEFORE/ocicl AFTER/ocicl version >build/version.csv
python3 bench/startup/apps.py BEFORE/egcl AFTER/egcl --no-init --eval '(+ 3 4)' >build/compiler.csv
```

The driver hashes the binaries, warms up both programs and alternates
launch order over 21 pairs. Use `--pairs 3` for a quick trial. Each process
inherits the same working directory and a temporary home. The parent
reads the first byte from an unbuffered pipe and waits through process
exit. Each row includes both elapsed times, the interval from first byte
through exit (`tail_ns`), user and system CPU times
in nanoseconds, peak resident KiB and minor and major page faults.
Standard error receives the hashes, sizes, medians and paired ratios
(after divided by before). The distribution-free interval for the
median ratio uses binomial order statistics assuming independent pairs.
A ratio below one favors the second executable.

Both programs must exit successfully, print something on stdout and
produce no diagnostics. Inspect the warmup answers independently for
correctness. All measured output must match the warmup byte for byte.
The two warmups must also agree unless `--ocicl` is used for different
runtime or revision strings. In that mode the driver checks the four
version fields and prints both reports for review.

### Rebuild OCICL and a second saved app

From the Evergreen root, set `src` to an OCICL checkout with its vendored
`systems` and pinned `egcl-systems` forks already present. Use the same
snapshot for every variant, including local edits. For each revision run
`make release` in Evergreen, then use a fresh output directory. The
following uses the build forms from OCICL's setup script without
installing anything into the user's home.

```bash
set -euo pipefail
src=$HOME/git/ocicl
out=$PWD/build/startup/before
mkdir -p "$out/home" "$out/tmp"
mkdir "$out/ocicl-src"
cp -f target/release/egcl "$out/egcl"
tar -C "$src" --exclude=.git --exclude='*.fasl' -cf - \
    runtime src lint systems systems.csv egcl-systems egcl-forks.txt \
    ocicl.asd setup.lisp templates LICENSE README.md |
    tar -C "$out/ocicl-src" -xf -
(
    export HOME=$out/home XDG_CACHE_HOME=$out/home/.cache TMPDIR=$out/tmp
    export GIT_CEILING_DIRECTORIES=$out
    cd "$out/ocicl-src"
    "$out/egcl" --no-init --eval '(asdf:initialize-source-registry
      (list :source-registry (list :directory (uiop:getcwd))
            (list :tree (uiop:subpathname (uiop:getcwd) "egcl-systems/"))
            (list :tree (uiop:subpathname (uiop:getcwd) "systems/"))
            :ignore-inherited-configuration))' \
      --eval '(progn (asdf:make :ocicl) (uiop:quit))'
    cp -f ocicl "$out/ocicl"
)
"$out/egcl" --no-init --load bench/startup/squares.lisp \
    --eval "(egcl-ext:save-lisp-and-die \"$out/squares\" :executable t :application t :toplevel #'show-squares)"
"$out/squares"
"$out/ocicl" lint bench/startup/squares.lisp
```

Expect `338350` from the saved app and one file with zero issues from
the linter. Compare both tasks with the same driver, from the same cwd.

```sh
python3 bench/startup/apps.py BEFORE/squares AFTER/squares >build/squares.csv
python3 bench/startup/apps.py BEFORE/ocicl AFTER/ocicl lint bench/startup/squares.lisp >build/ocicl-lint.csv
```

### Linux x86-64 application shutdown

Release compiler 351e90369003 built OCICL 2.21.0 from a snapshot of
60a7873f0a2a plus local changes, including its EGCL dependency forks.
In 21 alternating pairs with the uncompressed system SBCL build, the
baseline took 797.26 versus 26.37 ms to first byte and 905.21 versus
30.48 ms through exit. The system package uses different dependencies.
The following separate experiment used the same snapshot and dependencies
for both EGCL builds. Compare within each row because machine load varies.

Each row gives medians in ms across 21 pairs. Tail measures the interval
from stdout's first byte through exit, including any remaining output.
Intervals are for the paired ratio of total elapsed times.

| Task | First byte before → after | Tail before → after | Total before → after | Total ratio (95% interval) |
|---|---:|---:|---:|---:|
| OCICL version | 951.29 → 943.64 | 113.00 → 85.46 | 1047.33 → 1027.85 | 0.954 (0.901–1.004) |
| OCICL lint | 803.44 → 801.93 | 110.18 → 81.80 | 904.29 → 881.67 | 0.969 (0.936–0.986) |
| Squares | 138.40 → 140.34 | 25.67 → 11.90 | 166.09 → 152.44 | 0.907 (0.871–0.976) |
| Compiler eval | 150.47 → 151.29 | 21.34 → 21.65 | 168.50 → 171.66 | 1.027 (0.923–1.141) |

The CLI now lets Linux reclaim the final application's object descriptor,
body and profile tables. Normal window shutdown still handles resources
such as files and collector threads. The version tail improved in 20 of
21 pairs (ratio 0.754, 95% interval 0.686–0.856). The total version time
remains inconclusive. Peak RSS stayed near 774 MiB. The application
executable grew by 64 bytes. The compiler control uses normal shutdown.

OCICL SHA-256 values for these local builds follow.

- Before `d307f1969f05562ac11249511236523658e1bcc3c62ed05b032b763295b1265f`
- After `681e06e27047365c5ceea959c19a9879ec532b15f5dde3af9b1dd7a36731f9e8`

### 🟩 Linux x86-64 mapped object lookup

Using the same OCICL source snapshot and commands above, compare the
release runtime from 229c05101 with this change. Both builds use the
original compressed helper format. The file format is unchanged.
There were 21 alternating pairs per command with a warm file cache.
Intervals estimate the median within-pair ratio, after divided by before.
First byte and total time through exit are measured separately.

| Task | First byte (ms) | First ratio (95% interval) | Exit (ms) | Exit ratio (95% interval) | Peak MiB |
|---|---:|---:|---:|---:|---:|
| OCICL version | 742.50 → 652.84 | 0.874 (0.825–0.899) | 824.56 → 725.82 | 0.877 (0.826–0.899) | 774.2 → 738.9 |
| OCICL lint | 804.59 → 685.88 | 0.859 (0.838–0.883) | 873.55 → 770.02 | 0.866 (0.840–0.891) | 774.6 → 739.1 |
| Squares | 134.89 → 134.04 | 0.993 (0.939–1.044) | 146.85 → 141.71 | 0.962 (0.896–1.019) | 140.7 → 139.8 |
| Compiler eval | 148.68 → 151.41 | 1.003 (0.931–1.125) | 173.08 → 175.55 | 1.024 (0.927–1.102) | 141.1 → 140.5 |

The loader reads each object header once and fills the collector's final
descriptor array in file order. A bit marks each start in groups of 64
blocks. Counting earlier bits gives the position in the group's list.
That entry also checks the tag and whether the collector has freed the
object. When the collector compacts the array it updates the descriptor
number while the start bits stay in place. A full index rebuild falls
back to the normal table for the remaining objects.

For OCICL version, median user time fell from 997 to 935 ms and system
time from 638 to 594 ms. These times sum work across threads. Minor
faults fell from 210,537 to 194,746 with zero major faults in either
build. Executable size grew from 272,028,896 to 272,096,080 bytes.

- Before SHA-256 `681e06e27047365c5ceea959c19a9879ec532b15f5dde3af9b1dd7a36731f9e8`
- After SHA-256 `6c9f890e34897ec3289e73ca58f20c06d1ae9df30c0a714f93a7b561848acbaf`

🟥 **Discarded trials.** Building the descriptor array directly while
keeping the original address hash table saved 27 MiB, but its paired
total ratio on version was 1.031 (1.003–1.077). Verifying all compressed
helpers concurrently before linking needed another 161 MiB at peak.
Starting new workers for each 2,048-body batch reduced the extra memory,
but took longer in a five-pair exploratory run. Neither approach shipped
as a standalone change.

### 🟩 Linux x86-64 prelinked helper text

Compare the release build at 1e7aa4440 with this change, using the same
OCICL snapshot and 21 alternating warm-cache pairs per command as above.
Each fresh process verified the saved instructions and checked their
displacements against the actual slot and counter destinations. Linked
text stayed in the executable file. The two verifier workers on this
machine fed bounded batches to a single publisher in file order.

| Task | First byte (ms) | First ratio (95% interval) | Exit (ms) | Exit ratio (95% interval) | Peak MiB |
|---|---:|---:|---:|---:|---:|
| OCICL version | 733.28 → 534.84 | 0.688 (0.669–0.724) | 836.02 → 593.05 | 0.701 (0.674–0.732) | 739.0 → 717.3 |
| OCICL lint | 741.60 → 522.91 | 0.700 (0.677–0.758) | 823.41 → 588.48 | 0.709 (0.688–0.760) | 739.0 → 716.6 |
| Squares | 145.02 → 145.71 | 1.011 (0.941–1.069) | 152.30 → 155.72 | 1.003 (0.982–1.089) | 139.8 → 139.9 |
| Compiler eval | 154.05 → 159.33 | 1.035 (0.952–1.100) | 181.50 → 189.34 | 1.027 (0.992–1.111) | 140.7 → 140.7 |

For version, median user CPU time fell from 1,100 to 802 ms and system
CPU time from 741 to 583 ms. Minor faults fell from 194,753 to 124,066,
with zero major faults. Checking the larger file is included. On one
separate diagnostic run, 1,276 KiB of the 90,640 KiB executable helper
mapping was resident at first output. The verifier also reads those
bytes through the data mapping, so this understates total pages touched.

🟥 **Costs.** The OCICL file grew from 272,096,080 to 388,909,008 bytes.
Squares took 9.55 → 12.81 ms after first output (paired ratio 1.521,
95% interval 1.167–1.956). Its total time and the compiler control were
inconclusive. Cold-cache performance was not measured.

In another 21 pairs against the system SBCL package on the same machine,
EGCL took 521.31 vs 23.17 ms to first byte and 580.10 vs 25.36 ms through
exit. Paired ratios were 22.53 (21.36–23.92) and 22.98 (22.21–24.23).
Both reported OCICL 2.21.0, with different TLS library versions.

- Before SHA-256 `6c9f890e34897ec3289e73ca58f20c06d1ae9df30c0a714f93a7b561848acbaf`
- After SHA-256 `c5b168b59a5e36b486ebcfe9274462d6ffaf37c865a8f70cab055d61c41f5ad0`

**Format.** Snapshots already require a matching runtime fingerprint.
The new helper section uses an eight-byte EGLINK01 marker in place of
the compressed chunk count, followed by the text and metadata lengths.
Text starts at the next file page. Verification records, slot plans and
function cells follow. The same loader still handles compressed sections.
Other targets and images with no helpers keep writing compressed sections.
A later save reconstructs the original unlinked fields from verified
text before computing the new layout. Standalone executables carry
their own runtime, so previously saved applications stay self-contained.

### 🟩 Prepare heap indexes alongside helper code

Compare the previous release build at 488f8a543 with this change, using
the same OCICL snapshot and 21 alternating warm-cache pairs per command.
While the loader verifies helpers, one worker reads the separate object
area and constructs its index. Both must finish before pointer repair.
The format is unchanged. A single CPU or fewer than 65,536 objects and
pairs keeps the sequential path. Other builds were running on the host.

| Task | First byte (ms) | First ratio (95% interval) | Exit (ms) | Exit ratio (95% interval) | Peak MiB |
|---|---:|---:|---:|---:|---:|
| OCICL version | 509.40 → 436.21 | 0.837 (0.799–0.897) | 577.11 → 509.85 | 0.898 (0.821–0.924) | 720.2 → 721.3 |
| OCICL lint | 532.53 → 445.50 | 0.875 (0.788–0.924) | 594.38 → 530.71 | 0.902 (0.829–0.954) | 720.6 → 718.9 |
| Squares | 133.61 → 137.95 | 1.029 (0.945–1.084) | 155.30 → 148.70 | 0.974 (0.920–1.093) | 140.0 → 139.8 |
| Compiler eval | 155.30 → 159.14 | 1.016 (0.931–1.041) | 174.83 → 181.52 | 1.013 (0.953–1.081) | 140.5 → 140.2 |

For version, user CPU was 786 → 751 ms and system CPU 537 → 518 ms.
Minor faults were 125,147 → 125,381 with zero major faults. Peak memory
was almost unchanged. Lint's time after first output rose from 62.84 to
71.96 ms (paired ratio 1.200, interval 1.047–1.298). Its total time
improved. Neither control had a clear change.

In 21 separate pairs against system SBCL, first byte took 408.48 vs
23.27 ms and exit took 481.82 vs 25.82 ms. Paired ratios were 17.43
(15.83–20.55) and 18.68 (17.02–22.36). First output was below 500 ms
in both comparisons. Exit straddled that threshold. No cold-cache runs.

- Before 388,909,008 bytes, SHA-256 `c5b168b59a5e36b486ebcfe9274462d6ffaf37c865a8f70cab055d61c41f5ad0`
- After 388,923,200 bytes, SHA-256 `219f67eb4cb92684c1ebd8e18295d202bfd5fc78f53542807009d8e52b54fd78`

### 🟦 Why the SBCL gap persists

The [SBCL internals manual](https://github.com/sbcl/sbcl/blob/master/doc/internals/objects-in-memory.texinfo)
describes how compiled functions live in heap objects. The Linux
[space loader](https://github.com/sbcl/sbcl/blob/master/src/runtime/os-common.c)
can map uncompressed regions directly from the executable. In
[coreparse.c](https://github.com/sbcl/sbcl/blob/master/src/runtime/coreparse.c),
`gc_load_corefile_ptes` reads saved collector records. When no regions
moved, `relocate_heap` can return after linkage work without a general
heap walk. These source references explain the approach. The installed
binaries and the upstream source may differ.

For a fresh SBCL control, repeat the isolated snapshot recipe above
with a new output directory. Replace the EGCL invocation inside the
temporary OCICL copy with the following commands. Only change the
compression flag in that private copy. Keep SBCL's regular dependency
tree. This snapshot used pure-tls 1.15.3 on SBCL and 1.15.1 on EGCL.

```sh
sed -i 's/:compression t/:compression nil/' ocicl.asd
sbcl --dynamic-space-size 3072 --no-userinit --no-sysinit --non-interactive \
  --eval '(load "runtime/asdf.lisp")' \
  --eval '(asdf:initialize-source-registry
    (list :source-registry (list :directory (uiop:getcwd))
          (list :tree (uiop:subpathname (uiop:getcwd) "systems/"))
          :ignore-inherited-configuration))' \
  --eval '(asdf:make :ocicl)'
```

From Evergreen run `python3 bench/startup/apps.py --ocicl SBCL/ocicl EGCL/ocicl version >build/plain.csv`.
In 21 alternating warm-cache pairs, SBCL 2.6.11-2.fc44 and EGCL
c7cf0a8cb both reported OCICL 2.21.0 and ASDF 3.3.7.

| Median per launch | Uncompressed SBCL | EGCL |
|---|---:|---:|
| First output | 27.27 ms | 412.29 ms |
| Through exit | 31.62 ms | 490.19 ms |
| User / system CPU | 12.13 / 18.56 ms | 734.70 / 497.23 ms |
| Minor / major faults | 2,713 / 0 | 124,739 / 0 |
| Peak RSS | 49.3 MiB | 717.4 MiB |
| File size | 101,792,424 bytes | 388,923,200 bytes |

Paired EGCL/SBCL ratios were 15.16 (95% interval 13.62–18.79) and
15.41 (14.16–18.80). SBCL SHA-256
`f2afb06e50a1365de31bc8acf19512746acb509dc366ee007686538328bb8991`.
The EGCL hash is in the preceding section.

A separate Linux diagnostic stopped each child just after the first
byte on stdout, read `Private_Dirty` in `/proc/PID/smaps_rollup` and
resumed it. SBCL had 6,992 KiB and EGCL 414,988 KiB. Of the latter,
102,608 KiB belonged to the writable file mapping. The rest includes
runtime allocations. Layout alone cannot explain the gap.

EGCL reads a 41.5 MB compiler unit, a 157.4 MB helper section including
64.6 MB of metadata, a 15.7 MB root and identity table and 164.9 MB of
heap objects. Even a successful preferred-address experiment that
reduced dirty image pages to 21,784 KiB still walked 2,814,840 pairs
and rebuilt 1,247,775 object descriptors. Its first-byte ratio against
488f8a543 was 0.935 (0.855–1.007), exit 0.955 (0.876–1.021), and
post-output time 1.054 (1.003–1.164). That experiment stayed local.

### 🟩 Mapped identity hashes and shared object index

A saved identity hash now stays in the private mapping. A bit per
16-byte block tells the collector where a saved hash exists. Counting
the set bits before a block gives its record number within the group.
New hashes still go to the ordinary address tables. The collector
clears a dead object's saved hash before reusing its address.

The EGHEAP03 format keeps pinned hash keys as ordinals. Other hash keys
are tagged offsets from a conceptual base one block per pin before the
first pair. The loader validates the keys against object starts in file
order. A previous EGHEAP02 optional REPL cache can be regenerated.
Explicit images require the matching build. Older standalone programs
continue to use the runtime they carry.

Fixed-size pairs need just a base address and a stride. Other addresses
are already in order in the collector's index. Reusing it avoids a
temporary table of 4,062,615 addresses for this OCICL build. The loader
still checks tags and bounds before installing the heap.

**Measurements.** Compare c7cf0a8cb with the two changes together,
using the release recipe above. These trials precede factoring the
shared bitmap operations into one type and extending the tests. In 31
alternating warm-cache pairs, first output took 444.17 → 389.25 ms
(0.868, 95% interval 0.836–0.908) and exit 521.90 → 478.58 ms
(0.908, 0.886–0.952). Median peak RSS fell from 717.0 to 660.4 MiB.
User CPU fell from 795 to 744 ms, system CPU from 556 to 544 ms,
minor faults from 124,811 to 109,784. There were zero major faults.
The mapped identity change alone improved first output but had an
inconclusive exit ratio of 0.979 (0.943–1.038) in 31 pairs.

A separate 21-pair repeat with other builds running gave these results.

| Task | First byte (ms) | First ratio (95% interval) | Exit (ms) | Exit ratio (95% interval) | Peak MiB |
|---|---:|---:|---:|---:|---:|
| OCICL version | 426.89 → 377.04 | 0.888 (0.851–0.950) | 507.75 → 480.81 | 0.943 (0.868–1.000) | 718.3 → 661.4 |
| OCICL lint | 426.28 → 377.76 | 0.905 (0.838–0.962) | 505.03 → 457.84 | 0.948 (0.896–1.023) | 717.7 → 663.5 |
| Squares | 139.79 → 137.13 | 0.979 (0.924–1.093) | 150.40 → 152.45 | 0.976 (0.930–1.069) | 139.9 → 139.9 |
| Compiler eval | 149.95 → 150.49 | 0.949 (0.830–1.095) | 171.91 → 167.93 | 0.977 (0.818–1.066) | 140.4 → 140.2 |

🟥 **Post-output cost.** The 21-pair repeat showed a longer tail for
version (79.38 → 96.78 ms, ratio 1.309, 1.058–1.333) and lint
(67.68 → 86.33 ms, 1.285, 1.007–1.414). Exit timing was less conclusive
than in the 31-pair run. The isolated address-list change had slowed
Squares exit against the identity-only build (144.86 → 158.11 ms,
1.082, 1.015–1.189). The combined comparison with the previous release
did not resolve a difference for Squares. No cold-cache measurements.

- Before 388,923,200 bytes, SHA-256 `219f67eb4cb92684c1ebd8e18295d202bfd5fc78f53542807009d8e52b54fd78`
- After 388,913,024 bytes, SHA-256 `37beaf36e55e7ba6a6d03a38865d5b8099e68346954ea986053cd39533fc6a23`

### 🟩 Keep internal references at their saved addresses

Linux x86-64 uses EGHEAP04 for 65,536 or more reachable non-pinned
objects including pairs. The writer computes internal addresses for a
preferred file mapping at 0x300000000000. Ordinary mmap uses a hint and
leaves existing mappings alone. Each image has a private NIL at the
start of its data. Objects pointing to other external values are grouped
together because those values still need patching. Tables retain ordinals.
A temporary byte per block checks tags and object boundaries even when
the hint succeeds. On conflict the loader translates the internal
references as well. Smaller images and other platforms keep EGHEAP03.

Use the release recipe above against 46cd3bf64. In 21 alternating warm
pairs with other builds active, mapped private dirty memory at first
output fell from 102,608 to 21,784 KiB in separate samples. Version
user CPU fell from 719 to 675 ms, system CPU from 465 to 302 ms,
minor faults from 108,875 to 91,329. No major faults. Peak RSS rose
4.3 MiB. The earlier prototype showed 389 → 354 ms for first output
(0.908, 95% interval 0.878–0.964). Its lint gain was inconclusive on
the repeat below. A separate 21-pair run against /usr/bin/ocicl gave
15.42 vs 295.87 ms to first output and 18.05 vs 349.18 ms to exit.
Absolute times varied substantially with host load.

| Task | First byte (ms) | First ratio (95% interval) | Exit (ms) | Exit ratio (95% interval) | Peak MiB |
|---|---:|---:|---:|---:|---:|
| OCICL version | 380.18 → 351.90 | 0.920 (0.876–0.978) | 449.22 → 411.91 | 0.920 (0.853–0.975) | 663.3 → 667.6 |
| OCICL lint | 360.55 → 351.01 | 0.949 (0.881–1.027) | 420.44 → 406.14 | 0.981 (0.879–1.047) | 667.0 → 669.7 |
| Squares | 117.25 → 114.98 | 0.988 (0.904–1.140) | 122.69 → 123.64 | 1.021 (0.908–1.135) | 140.0 → 140.0 |
| Compiler eval | 126.06 → 131.77 | 1.025 (0.842–1.182) | 143.22 → 147.61 | 1.036 (0.878–1.151) | 140.1 → 140.1 |

- Before 388,945,696 bytes, SHA-256 `1930635b147f57ee36e31b150ddb4b2bc2fdae34e41e12bf16916b8a9f4e2c27`
- After 388,945,888 bytes, SHA-256 `fc538e18f30e1e6ddb7770803736b1fdf4700b0219acfbbab5f16f2d2d298039`

### 🟩 Check embedded application bytes before publication

On Linux x86-64 the writer compares the saved native unit with the
original bytes and validates the heap checksum before publishing the
executable. The default loader can then skip both checksum passes for
its own mapped application. It still checks build identity, bounds,
entry, code and heap references. Run with `EGCL_VERIFY_IMAGE=1` to
detect accidental changes after saving. Separate images, workers,
REPLs and language executables still use full validation. See
[image checks](../../docs/developer/preview.md) for the tradeoff.

To isolate repeated validation, compare **the same executable** with
full checking and the default, in alternating order.

```sh
python3 bench/startup/apps.py --verify-before --pairs 31 ./ocicl ./ocicl version
```

In 31 warm pairs first output took 304.77 → 289.37 ms (paired ratio
0.908, 95% interval 0.879–0.965), exit 356.52 → 341.59 ms (0.923,
0.899–0.970). User CPU fell from 591 to 475 ms, system CPU stayed at
259 ms, minor faults fell from 92,948 to 91,205 and peak RSS from
668 to 658 MiB. In a separate 21-pair comparison with 6e6774ecd,
version user CPU fell from 700 to 559 ms, system CPU rose from 313 to
323 ms, minor faults rose from 90,965 to 91,214. No major faults.
Builds were running. Measurements precede naming the two source modes.

| Task | First byte (ms) | First ratio (95% interval) | Exit (ms) | Exit ratio (95% interval) | Peak MiB |
|---|---:|---:|---:|---:|---:|
| OCICL version | 353.50 → 321.97 | 0.946 (0.892–0.965) | 425.42 → 394.64 | 0.913 (0.887–0.988) | 666.4 → 657.8 |
| OCICL lint | 361.66 → 342.53 | 1.041 (0.938–1.091) | 432.53 → 412.52 | 1.040 (0.948–1.163) | 669.0 → 657.9 |
| Squares | 108.98 → 90.92 | 0.812 (0.756–0.934) | 116.28 → 97.26 | 0.845 (0.759–0.969) | 140.1 → 141.1 |
| Compiler eval | 125.33 → 121.77 | 0.954 (0.918–1.111) | 144.20 → 142.59 | 0.998 (0.917–1.117) | 140.2 → 140.2 |

- Before 388,945,888 bytes, SHA-256 `fc538e18f30e1e6ddb7770803736b1fdf4700b0219acfbbab5f16f2d2d298039`
- After 388,955,984 bytes, SHA-256 `837e7dd8b405d7ebee86013d8f48eacda819628bd689adef1b488f1d8d433a29`

🟥 **Discarded experiment.** Using single-threaded XXH3 for both checks
in a separate build reduced version user CPU by 98 ms but delayed first
output from 304 to 335 ms (21 pairs, ratio 1.084, 1.009–1.146).

### 🟩 Skip 86.7% of the objects in the relocation pass

EGHEAP05 stores the two repair counts in the space reserved for NIL.
A trusted embedded application mapped at the preferred address needs to
fix fields in only 418,699 of 2,814,840 pairs and 122,059 of 1,247,775
other objects in this OCICL snapshot. The loader bounds the counts and
installs NIL before using either range. External images, diagnostic
loads and moved mappings walk all references. A separate collector
index pass still reads variable-sized object headers. A test occupying
the preferred address before startup reproduced normal version and
lint output byte for byte, as did full diagnostic checking.

Use the release recipe against b93aeab48. In 21 warm pairs with other
builds active, version minor faults fell from 91,142 to 87,744. User
CPU fell from 510 to 478 ms, system CPU rose from 301 to 315 ms.
No major faults. The writable file mapping's resident size at first
output fell by about 39 MiB. A 31-pair repeat yielded 314.87 → 313.10
ms to first output (0.969, 95% interval 0.918–1.009) and 382.43 →
370.37 ms to exit (0.954, 0.899–1.028). Treat the timing as inconclusive.
The repeat saved 41 MiB peak RSS and 44 ms user CPU. These measurements
used the prototype before the source argument was given a named type.

| Task | First byte (ms) | First ratio (95% interval) | Exit (ms) | Exit ratio (95% interval) | Peak MiB |
|---|---:|---:|---:|---:|---:|
| OCICL version | 305.45 → 294.96 | 0.963 (0.867–0.997) | 369.46 → 343.86 | 0.915 (0.867–1.021) | 658.1 → 616.6 |
| OCICL lint | 338.72 → 310.91 | 0.914 (0.862–0.983) | 394.76 → 364.30 | 0.922 (0.865–0.999) | 658.1 → 619.4 |
| Squares | 121.64 → 111.12 | 0.900 (0.862–0.981) | 131.36 → 121.35 | 0.906 (0.856–1.018) | 140.9 → 139.8 |
| Compiler eval | 147.38 → 151.87 | 1.016 (0.959–1.063) | 165.69 → 174.33 | 1.012 (0.945–1.071) | 140.2 → 140.3 |

- Before 388,955,984 bytes, SHA-256 `837e7dd8b405d7ebee86013d8f48eacda819628bd689adef1b488f1d8d433a29`
- After 388,945,888 bytes, SHA-256 `871451af231d51d566bff7a9769c5f946afea207ed40aa7f8c1c9a0f2c92f991`

### 🟩 Carry verified helper metadata into the application

The EGLINK02 payload adds only the facts missing from the original
object prefix. These include argument bounds, checkpoint and loop
information, call result flags, direct call locations and counter sites.
The writer verifies each T1 object and compares its metadata and
counter sites with the decoded result. On startup the running application
skips instruction verification and static relocation replay for those
helpers. It still checks ranges and counter displacements, installs RX
text and restores the pools before invoking Lisp. Full diagnostic mode
repeats verification and compares the derived records. External images,
the REPL and language executables keep the earlier path.

Use the release recipe against ddbbe7614. The comparison build used
the equivalent prototype from the previous table. Across 21 warm pairs
with other builds active, version user CPU fell from 499 to 354 ms,
system CPU from 359 to 350 ms and minor faults rose from 87,357 to
87,543. No major faults. The added facts cost 3.45 MiB in the file.
The earlier prototype also improved version first output (317.22 →
280.16 ms, 0.889, 95% interval 0.810–0.953). Lint timing improved in
the prototype but was inconclusive on repeat.

| Task | First byte (ms) | First ratio (95% interval) | Exit (ms) | Exit ratio (95% interval) | Peak MiB |
|---|---:|---:|---:|---:|---:|
| OCICL version | 310.16 → 289.18 | 0.931 (0.821–0.992) | 375.31 → 340.82 | 0.924 (0.865–0.980) | 618.1 → 605.9 |
| OCICL lint | 321.59 → 303.00 | 0.905 (0.813–1.065) | 397.67 → 364.22 | 0.905 (0.791–1.001) | 620.9 → 608.7 |
| Squares | 119.13 → 114.52 | 0.976 (0.881–1.117) | 126.09 → 124.40 | 1.014 (0.943–1.146) | 140.8 → 140.1 |
| Compiler eval | 151.10 → 150.37 | 0.975 (0.906–1.051) | 176.27 → 170.86 | 0.972 (0.874–1.064) | 140.0 → 140.1 |

- Before 388,945,888 bytes, SHA-256 `871451af231d51d566bff7a9769c5f946afea207ed40aa7f8c1c9a0f2c92f991`
- After 392,561,648 bytes, SHA-256 `a3b07a117cd3bc2010b0bbfa1906881ea15ea59f9bcfc2fc324563f94788ee5f`

Against the installed system SBCL build in separate 21-pair trials,
first output took 26.39 vs 277.56 ms (10.409, 9.266–14.710).
Against compressed SBCL the result was 153.73 vs 261.36 ms (1.706,
1.583–1.840). Linux x86-64, warm cache. The three executable builds
have different dependencies. See the baseline notes above.

### Read helper resume points from the executable

EGLINK03 stores the size of the call flags and complete loop source rows.
This lets the loader keep bounded slices of the original operations and
flags. The same iterator reads them at save time and compares the result
with the full verifier. Only private standalone helper code uses the
mapped records. Normal objects retain their vector interface. The older
EGLINK02 was private to executables containing their own runtime. Separate
images still use the verified format.

Linux x86-64 release recipe above against ed3f4a5a3, 21 warm pairs.
Version user CPU fell from 264 to 239 ms and system CPU from 252 to
214 ms. Minor faults fell from 87,550 to 68,309 with no major faults.
Neither small workload showed a clear timing difference. In a separate
21-pair run system SBCL took 26.34 ms and EGCL took 231.98 ms to first
output (8.906, 95% interval 8.190–9.438).

| Task | First byte (ms) | First ratio (95% interval) | Exit (ms) | Exit ratio (95% interval) | Peak MiB |
|---|---:|---:|---:|---:|---:|
| OCICL version | 237.44 → 196.63 | 0.848 (0.781–0.915) | 283.66 → 227.38 | 0.806 (0.771–0.900) | 606.0 → 535.3 |
| OCICL lint | 239.25 → 205.54 | 0.851 (0.794–0.887) | 279.94 → 236.29 | 0.832 (0.777–0.878) | 608.9 → 538.6 |
| Squares | 100.84 → 105.43 | 1.040 (0.912–1.163) | 110.16 → 114.68 | 1.075 (0.940–1.193) | 139.9 → 140.2 |
| Compiler eval | 132.56 → 125.77 | 1.025 (0.867–1.065) | 151.38 → 142.49 | 0.998 (0.875–1.043) | 140.2 → 140.6 |

- Before 392,561,648 bytes, SHA-256 `a3b07a117cd3bc2010b0bbfa1906881ea15ea59f9bcfc2fc324563f94788ee5f`
- After 392,740,304 bytes, SHA-256 `6ffa2445dd9826486f1a69ed81c0b5e399033860614b2be69b0bedbddfc48d9c`

### Pack the resident compiler with Linux x86-64 applications

EGUNIT03 keeps the compiler unit's names and literal graph. Instead of
separate unlinked instruction buffers, it stores verified metadata and a
single page-aligned run of code. The writer checks every object, compares
decoded metadata and recovers the original bytes from the linked text.
The loader bounds each body and section, installs the original callable
identities for guarded calls and maps the code read/execute. A second save
can recover ordinary objects. EGCL_VERIFY_IMAGE=1 reconstructs, verifies,
relinks and compares the whole unit. Separate files, interactive builds,
language workers and incompatible layouts keep EGUNIT02.

Use the release recipe above against 59310da81. Across 21 warm pairs,
version used 262 → 164 ms user CPU, 237 → 171 ms system CPU and
68,438 → 54,258 minor faults. No major faults. The executable grew
0.82 MiB. Other builds were running and individual timings varied widely.
The ratio column uses the paired samples, particularly important for lint.

| Task | First byte (ms) | First ratio (95% interval) | Exit (ms) | Exit ratio (95% interval) | Peak MiB |
|---|---:|---:|---:|---:|---:|
| OCICL version | 214.43 → 176.98 | 0.827 (0.772–0.881) | 244.97 → 203.59 | 0.808 (0.762–0.894) | 535.5 → 479.7 |
| OCICL lint | 371.39 → 183.62 | 0.789 (0.695–0.906) | 420.55 → 214.20 | 0.806 (0.645–0.878) | 538.4 → 483.1 |
| Squares | 168.96 → 100.14 | 0.585 (0.547–0.669) | 178.56 → 106.17 | 0.555 (0.509–0.665) | 140.3 → 80.8 |
| Compiler eval | 150.49 → 150.14 | 0.998 (0.932–1.137) | 170.04 → 170.67 | 1.004 (0.932–1.203) | 140.3 → 137.6 |

- Before 392,740,304 bytes, SHA-256 `6ffa2445dd9826486f1a69ed81c0b5e399033860614b2be69b0bedbddfc48d9c`
- After 393,600,464 bytes, SHA-256 `04f5961264b2ff0099b63f03dbb39d6fc0946b35ead08142702e1cfb5a11da0d`

### Reuse more of the prepared Linux x86-64 compiler

The primary compiler can read its resume points from the executable. Its
temporary literal objects would immediately be replaced by restored roots,
so reserve the same heap and check the graph without building those objects.
Check helper counter distances when preparing code. This avoids reading
otherwise unused instruction pages just to fetch four bytes per counter.
Strict verification and separate images still check the saved code.

Against 05b7965a2 with the release recipe above, 21 warm pairs gave
183 → 162 ms user CPU, 188 → 163 ms system CPU, 55,293 → 47,252 minor
faults and zero major faults on version. Other builds were running.
The initial compiler slowdown did not reproduce on a 41-pair repeat
(141.78 → 134.77 ms, ratio 0.978, 95% interval 0.922–1.048).
Compressed SBCL still led 146.91 → 162.46 ms in a direct comparison.

| Task | First byte (ms) | First ratio (95% interval) | Exit (ms) | Exit ratio (95% interval) | Peak MiB |
|---|---:|---:|---:|---:|---:|
| OCICL version | 185.30 → 163.99 | 0.873 (0.851–0.965) | 222.00 → 198.42 | 0.878 (0.859–0.911) | 476.8 → 371.3 |
| OCICL lint | 192.49 → 161.20 | 0.844 (0.818–0.911) | 228.88 → 194.80 | 0.833 (0.800–0.936) | 480.4 → 376.1 |
| Squares | 70.94 → 47.33 | 0.689 (0.582–0.712) | 75.31 → 50.47 | 0.681 (0.605–0.719) | 80.1 → 55.6 |
| Compiler eval | 132.21 → 146.08 | 1.163 (1.019–1.256) | 146.30 → 162.39 | 1.179 (1.000–1.210) | 138.5 → 137.6 |

- Before 393,600,464 bytes, SHA-256 `04f5961264b2ff0099b63f03dbb39d6fc0946b35ead08142702e1cfb5a11da0d`
- After 393,616,672 bytes, SHA-256 `2a2c108c3d49a93e05fb00591e78d94d15af8bf819856628536bd3449a7371db`

### Preserve compiler symbol addresses on Linux x86-64

Ask the kernel for a second non-replacing address hint for compiler
symbols. EGHEAP0S stores the number of consecutive preferred symbols
in the high half of the serial word. All other pins still use ordinals.
If either placement fails, walk the heap and translate saved addresses.
The checked loader always walks the heap. A symbol conflict while
saving keeps EGHEAP05. Images still require a matching build.

Use the release recipe above against 651550a7d. On OCICL, 418,699 →
27,670 list cells and 122,059 → 53,841 objects needed repair at preferred
addresses. The writable file mapping had 21,764 → 5,980 KiB of private
dirty pages. In 21 warm version pairs, user CPU was 176 → 152 ms, system
CPU 204 → 149 ms, minor faults 47,335 → 43,364 and major faults zero.
Direct first-byte comparisons gave 28.16 → 146.80 ms versus system SBCL
and 157.17 → 149.92 ms versus compressed SBCL. The latter was inconclusive
(paired ratio 1.001, 95% interval 0.899–1.025). Other builds were running.

| Task | First byte (ms) | First ratio (95% interval) | Exit (ms) | Exit ratio (95% interval) | Peak MiB |
|---|---:|---:|---:|---:|---:|
| OCICL version | 181.68 → 167.79 | 0.921 (0.869–0.988) | 222.17 → 205.46 | 0.905 (0.823–1.015) | 371.5 → 365.0 |
| OCICL lint | 203.63 → 184.18 | 0.937 (0.857–1.003) | 244.57 → 218.82 | 0.922 (0.831–0.968) | 376.0 → 370.0 |
| Squares | 55.99 → 50.01 | 0.921 (0.864–1.008) | 59.98 → 52.24 | 0.915 (0.824–1.044) | 55.9 → 54.9 |
| Compiler eval | 188.30 → 150.05 | 0.917 (0.797–1.000) | 207.74 → 170.39 | 0.943 (0.808–1.008) | 138.0 → 137.7 |

- Before 393,616,672 bytes, SHA-256 `2a2c108c3d49a93e05fb00591e78d94d15af8bf819856628536bd3449a7371db`
- After 393,594,176 bytes, SHA-256 `e5574b1d96bcb749e5642a76a2330fe762feeb2440eeee0085dbcaa46180aec8`

### Map the collector and identity directories

EGHEAP06 replaces EGHEAP05 and EGHEAP0S for large Linux x86-64 heaps.
Small heaps still use EGHEAP03. This build-local format adds masks for
identity hashes after the root tables and an object directory at the end.
Each 64-block group has a bitmap of valid starts and a count of earlier
starts. The resulting position identifies the object. Its directory word
initially stores the tagged address. After collection it can hold a changed
owner number or a vacant marker. The saved program file stays unmodified.

The writer constructs the directories from live objects. Strict restoration
reconstructs both directories and checks every entry. Embedded apps bound
the directory sizes and check each object address. A displaced heap builds
its own object directory. Address-conflict tests covered heap, symbol and
combined conflicts on version and lint. The large-heap collection test
retains two thirds of 65,536 objects, checks their values and identity
hashes, then collects the rest.

Against 347982db2 with the release recipe above, 21 warm version pairs
used 147 → 134 ms user CPU, 141 → 119 ms system CPU, 43,406 → 37,124
minor faults and zero major faults. Private dirty memory at output fell
from 156,396 to 133,176 KiB. The file grew 13.78 MiB. Other builds ran
during these tests. Separate 21-pair comparisons measured the following.

- 🟩 Compressed SBCL 142.28 ms, EGCL 124.29 ms (ratio 0.843, 95% interval 0.824–0.910).
- System SBCL 23.45 ms, EGCL 127.66 ms (ratio 5.438, 95% interval 4.802–7.726).
- This EGCL executable maps uncompressed compiler, helper and heap sections.

| Task | First byte (ms) | First ratio (95% interval) | Exit (ms) | Exit ratio (95% interval) | Peak MiB |
|---|---:|---:|---:|---:|---:|
| OCICL version | 163.93 → 142.79 | 0.853 (0.813–0.916) | 199.81 → 169.11 | 0.821 (0.794–0.921) | 364.9 → 339.6 |
| OCICL lint | 148.72 → 133.59 | 0.904 (0.811–0.945) | 173.38 → 157.73 | 0.880 (0.791–0.914) | 369.9 → 344.7 |
| Squares | 48.32 → 49.55 | 1.064 (0.953–1.140) | 50.81 → 51.72 | 1.026 (0.913–1.187) | 54.8 → 54.7 |
| Compiler eval | 148.49 → 151.70 | 0.993 (0.891–1.102) | 167.75 → 170.39 | 0.997 (0.893–1.115) | 137.6 → 137.6 |

- Before 393,594,176 bytes, SHA-256 `e5574b1d96bcb749e5642a76a2330fe762feeb2440eeee0085dbcaa46180aec8`
- After 408,042,976 bytes, SHA-256 `e0d3bfc82babe9848ff6a60696a3ec9543f3e5d42cd0f2fb13a02653364f9ef1`

### Size repair chunks for smaller heaps

After symbol placement, OCICL still launched up to 32 workers on this
16-CPU machine. Use at least 16,384 items per chunk and keep short repairs
on the calling thread. OCICL now needs six workers across both prefixes.
The release recipe against e855d6113 produced the following warm 21 pairs.

| Task | First byte (ms) | First ratio (95% interval) | Exit (ms) | Exit ratio (95% interval) | Peak MiB |
|---|---:|---:|---:|---:|---:|
| OCICL version | 148.89 → 142.21 | 0.991 (0.922–1.050) | 174.63 → 167.96 | 0.959 (0.902–1.006) | 339.7 → 339.6 |
| OCICL lint | 149.26 → 146.08 | 0.970 (0.906–1.061) | 175.77 → 168.40 | 1.001 (0.900–1.031) | 344.7 → 344.9 |
| Squares | 53.03 → 54.05 | 1.043 (0.943–1.107) | 56.30 → 58.84 | 1.081 (0.962–1.232) | 55.8 → 55.9 |
| Compiler eval | 154.36 → 148.17 | 0.931 (0.893–1.005) | 175.01 → 168.23 | 0.952 (0.880–1.025) | 137.6 → 137.4 |

Version used 142 → 135 ms user CPU, 130 → 111 ms system CPU and
37,380 → 37,452 minor faults with no major faults. A 41-pair repeat
gave first byte 135.53 → 137.43 ms (1.009, 0.974–1.070). Across both
runs first byte was inconclusive (1.005, 0.976–1.042). Median total CPU
per process, summing user and system within each observation, improved
254.15 → 232.97 ms (0.934, 0.899–0.971). This includes process exit.

- Before 408,042,976 bytes, SHA-256 `e0d3bfc82babe9848ff6a60696a3ec9543f3e5d42cd0f2fb13a02653364f9ef1`
- After 408,019,936 bytes, SHA-256 `7c8121bdf2d8550a5364492c7fe218e98ff47a8696fe548f03bf85ce785a5d06`

### Leave strings and packed vectors on disk until used

EGHEAP07 groups strings and packed vectors at the end of the payload.
Two additional footer words identify the first object of each kind.
The writer knows the exact kind and size of every object. When the heap
and symbols land at the preferred addresses in a standalone app, the
loader checks each consecutive span and uses those lengths directly.
Checked and displaced loads still inspect each header and confirm the
groups. The corruption test exercises both boundary words.

Against 8f39e988f with the release recipe above, the clear benefit was
peak memory. In 21 warm pairs version used 116 → 111 ms user CPU,
100 → 93 ms system CPU, 37,495 → 36,526 minor faults and no major faults.
The first-byte intervals include a tie. For lint, median process CPU
fell from 222 to 192 ms (0.880, 0.831–0.943). Separate paired comparisons
gave compressed SBCL 149.88 ms versus EGCL 116.12 ms (0.775, 0.721–0.826)
and system SBCL 17.47 ms versus EGCL 114.60 ms (6.653, 5.255–9.435).
The machine was shared with other builds.

| Task | First byte (ms) | First ratio (95% interval) | Exit (ms) | Exit ratio (95% interval) | Peak MiB |
|---|---:|---:|---:|---:|---:|
| OCICL version | 126.33 → 125.42 | 1.034 (0.907–1.099) | 153.03 → 149.77 | 1.023 (0.882–1.066) | 341.1 → 286.3 |
| OCICL lint | 132.48 → 122.83 | 0.935 (0.849–1.007) | 155.94 → 142.67 | 0.912 (0.860–0.967) | 346.0 → 291.5 |
| Squares | 48.19 → 39.62 | 0.780 (0.716–1.017) | 54.98 → 44.58 | 0.797 (0.735–1.009) | 55.9 → 55.5 |
| Compiler eval | 126.75 → 127.15 | 0.967 (0.912–1.094) | 144.94 → 143.71 | 0.978 (0.879–1.075) | 137.6 → 137.4 |

- Before 408,019,936 bytes, SHA-256 `7c8121bdf2d8550a5364492c7fe218e98ff47a8696fe548f03bf85ce785a5d06`
- After 408,034,800 bytes, SHA-256 `c2b13dee9379fbd42366fb409147b302b36bcbadd88c890afd6f02784bb39d55`

### Index closure versions by saved body number

The callable addresses form the last part of the pinned table. A checked
index in the same order replaces a temporary hash table. No image change.
The release recipe against a1dbc967b gave the following 21 warm pairs.
Version used 125 → 118 ms user CPU, 98 → 98 ms system CPU, 36,817 → 36,406
minor faults and zero major faults. A 51-pair repeat measured first output
134.18 → 132.07 ms (0.978, 0.960–1.016), still inconclusive. Total process
CPU on the repeat fell 222.54 → 216.31 ms (0.972, 0.942–0.990).

| Task | First byte (ms) | First ratio (95% interval) | Exit (ms) | Exit ratio (95% interval) | Peak MiB |
|---|---:|---:|---:|---:|---:|
| OCICL version | 137.24 → 131.07 | 0.959 (0.910–1.057) | 156.80 → 150.30 | 0.988 (0.897–1.043) | 286.5 → 288.2 |
| OCICL lint | 142.97 → 137.47 | 0.975 (0.902–1.013) | 166.70 → 159.82 | 0.953 (0.903–0.999) | 291.5 → 292.9 |
| Squares | 49.74 → 39.56 | 0.947 (0.861–1.044) | 53.80 → 46.88 | 0.955 (0.883–1.031) | 55.5 → 54.8 |
| Compiler eval | 143.43 → 146.75 | 0.998 (0.906–1.035) | 161.99 → 167.25 | 0.988 (0.904–1.046) | 138.3 → 137.3 |

- Before 408034800 bytes, SHA-256 `c2b13dee9379fbd42366fb409147b302b36bcbadd88c890afd6f02784bb39d55`
- After 408049552 bytes, SHA-256 `dca6fc4fe70fb50283f196b6a81ec2eb41d1649a8649dd6bfc42c5797dca53c7`

### Skip process ID queries when profiling is disabled

This independent trial used a1dbc967b and the same release recipe. With
both perf variables unset, `strace -qq -e trace=getpid -o calls ./ocicl version`
recorded 12,777 → 0 calls. With EGCL_PERF_MAP set to a fresh path and
EGCL_PERF_JITDUMP=1, the dump contained the child PID and matched every
map entry by address, length and label. No format changes.

The 21 warm pairs below ran during heavy build activity. Version used
142 → 187 ms user CPU, 126 → 138 ms system CPU, 36,816 → 36,311 minor
faults and zero major faults. In 51 additional pairs first output was
133.03 → 130.30 ms (0.986, 0.946–1.034). Timing remains inconclusive.

| Task | First byte (ms) | First ratio (95% interval) | Exit (ms) | Exit ratio (95% interval) | Peak MiB |
|---|---:|---:|---:|---:|---:|
| OCICL version | 158.88 → 201.17 | 1.025 (0.920–1.186) | 179.99 → 240.88 | 1.035 (0.904–1.223) | 286.5 → 289.4 |
| OCICL lint | 141.59 → 143.06 | 0.916 (0.872–0.993) | 163.00 → 163.45 | 0.924 (0.883–0.988) | 291.5 → 295.3 |
| Squares | 51.94 → 50.28 | 0.954 (0.814–1.015) | 58.12 → 54.92 | 0.964 (0.830–1.021) | 55.4 → 55.5 |
| Compiler eval | 143.63 → 134.95 | 0.920 (0.852–1.101) | 159.91 → 152.82 | 0.944 (0.855–1.104) | 137.6 → 137.7 |

- Before 408034800 bytes, SHA-256 `c2b13dee9379fbd42366fb409147b302b36bcbadd88c890afd6f02784bb39d55`
- After 407985216 bytes, SHA-256 `b0c0585c274fab4edad249705141d100e3855946b2f7d5927b86a1aa82f8de55`

### Count compiler literals directly from the packed unit

For a standalone packed compiler the saved heap supplies the actual values.
Read the unaligned little-endian descriptors to count nodes and pairs for
root and nursery sizing. Check lengths and bit padding during the walk.
Ordinary units and strict verification still decode the graph as before.

The release recipe measured this change alone against a1dbc967b, in 21
warm pairs. Version used 112 → 118 ms user CPU, 100 → 100 ms system CPU,
36,817 → 35,541 minor faults and no major faults. Peak memory fell 8.4 MiB
for version and 3.3 MiB for Squares. Timing was inconclusive.

| Task | First byte (ms) | First ratio (95% interval) | Exit (ms) | Exit ratio (95% interval) | Peak MiB |
|---|---:|---:|---:|---:|---:|
| OCICL version | 131.25 → 132.21 | 0.985 (0.932–1.062) | 152.47 → 151.75 | 0.987 (0.923–1.068) | 286.4 → 278.0 |
| OCICL lint | 125.42 → 124.02 | 0.976 (0.873–1.077) | 144.76 → 140.87 | 0.982 (0.866–1.087) | 291.5 → 283.4 |
| Squares | 37.99 → 36.66 | 0.959 (0.827–1.318) | 41.86 → 45.89 | 0.984 (0.919–1.360) | 56.0 → 52.7 |
| Compiler eval | 131.79 → 138.22 | 1.039 (0.920–1.080) | 146.59 → 153.66 | 1.040 (0.904–1.114) | 137.5 → 137.5 |

- Before 408034800 bytes, SHA-256 `c2b13dee9379fbd42366fb409147b302b36bcbadd88c890afd6f02784bb39d55`
- After 408019952 bytes, SHA-256 `47aacc2538f8c82d9a876b7c91ea6e8e23ebb86104efb3161face55676064387`

### Keep the file mapping alive once per restored object table

A restored object borrows its exclusive checked span from the old object
table, like nursery objects borrowing their space. The table moves as a
unit during minor collection and cloned storage is independent. Restore
still checks alignment, bounds and overlap. The disk layout is unchanged.

This isolated run against a1dbc967b used the same release recipe and 21
warm pairs. Version used 111 → 104 ms user CPU, 96 → 91 ms system CPU,
36,839 → 36,287 minor faults and no major faults. Total process CPU fell
207.09 → 193.48 ms (0.932, 0.908–0.971). First output for both application
benchmarks remained inconclusive. In four of five debugger runs the helper
installer finished after the object table.

| Task | First byte (ms) | First ratio (95% interval) | Exit (ms) | Exit ratio (95% interval) | Peak MiB |
|---|---:|---:|---:|---:|---:|
| OCICL version | 131.98 → 128.26 | 0.968 (0.927–1.035) | 153.63 → 144.88 | 0.981 (0.907–1.026) | 286.0 → 286.5 |
| OCICL lint | 138.04 → 137.09 | 0.991 (0.941–1.055) | 158.72 → 154.72 | 0.968 (0.927–1.064) | 291.0 → 291.7 |
| Squares | 41.79 → 44.54 | 0.977 (0.844–1.104) | 47.12 → 49.27 | 0.939 (0.839–1.064) | 56.0 → 56.1 |
| Compiler eval | 148.48 → 139.92 | 0.927 (0.873–0.976) | 167.19 → 155.69 | 0.938 (0.880–0.978) | 138.4 → 137.5 |

- Before 408034800 bytes, SHA-256 `c2b13dee9379fbd42366fb409147b302b36bcbadd88c890afd6f02784bb39d55`
- After 408032576 bytes, SHA-256 `ad8e57739c0ebfd1d64e3984c9bfa79d5320e51355ddb5841b0824fec93c896f`

### Combined compiler and closure changes

The release recipe for fda1da41c against a1dbc967b gave these 21 warm
pairs. Version used 109 → 105 ms user CPU, 88 → 80 ms system CPU, 36,629
→ 34,378 minor faults and zero major faults. Separately, system SBCL
took 17.21 ms against 110.50 ms (6.206, 4.723–7.399).

| Task | First byte (ms) | First ratio (95% interval) | Exit (ms) | Exit ratio (95% interval) | Peak MiB |
|---|---:|---:|---:|---:|---:|
| OCICL version | 120.70 → 108.58 | 0.934 (0.880–0.973) | 140.97 → 127.30 | 0.943 (0.863–0.974) | 287.1 → 282.1 |
| OCICL lint | 213.09 → 199.35 | 0.971 (0.915–1.103) | 235.27 → 237.13 | 0.968 (0.936–1.047) | 292.9 → 287.6 |
| Squares | 37.89 → 32.09 | 0.841 (0.749–0.954) | 43.97 → 37.96 | 0.872 (0.773–0.962) | 56.0 → 52.4 |
| Compiler eval | 119.06 → 125.95 | 1.010 (0.911–1.119) | 134.90 → 143.44 | 1.012 (0.926–1.141) | 138.5 → 137.6 |

- Before 408034800 bytes, SHA-256 `c2b13dee9379fbd42366fb409147b302b36bcbadd88c890afd6f02784bb39d55`
- After 408004032 bytes, SHA-256 `b1c7585ec52caa16fc6b0a3f4ea17ea0df0dc7d118c7627abc8c289d1bbdec06`

### Bulk profile index for prepared helpers

A prepared batch owns an empty helper arena. Each helper gets a fresh
definition number, so its counters can be placed in saved order. Find
each entry counter in its own short list. Build the ordered index once
and reject duplicate keys before publishing the batch. Live code and
strict replay keep the incremental lookup path.

Isolated trial against fda1da41c using the release recipe. The first 21
warm pairs appear below. Version used 99 → 86 ms user CPU, 87 → 89 ms
system CPU, 34,610 → 35,229 minor faults and zero major faults. Repeating
with 51 more version pairs gave 124.89 → 117.14 ms (0.953, 0.897–1.001).
Across all 72 pairs, first byte was 122.13 → 109.19 ms (0.941, 0.897–0.972)
and CPU was 201.10 → 183.11 ms (0.936, 0.895–0.977). Lint first byte was
inconclusive across 62 pairs (0.952, 0.895–1.045). The lint repeat saw
memory pressure and some major faults on this shared host.

| Task | First byte (ms) | First ratio (95% interval) | Exit (ms) | Exit ratio (95% interval) | Peak MiB |
|---|---:|---:|---:|---:|---:|
| OCICL version | 113.88 → 106.59 | 0.921 (0.828–1.012) | 131.46 → 127.59 | 0.924 (0.866–1.026) | 282.8 → 278.7 |
| OCICL lint | 123.84 → 135.31 | 1.039 (0.935–1.157) | 143.75 → 155.82 | 1.050 (0.964–1.165) | 288.1 → 283.7 |
| Squares | 48.31 → 46.72 | 0.974 (0.693–1.238) | 52.20 → 51.92 | 0.972 (0.729–1.324) | 51.8 → 52.5 |
| Compiler eval | 149.00 → 165.97 | 1.026 (0.837–1.298) | 174.47 → 184.97 | 1.044 (0.865–1.239) | 138.4 → 137.4 |

- Before 408004032 bytes, SHA-256 `b1c7585ec52caa16fc6b0a3f4ea17ea0df0dc7d118c7627abc8c289d1bbdec06`
- After 408118672 bytes, SHA-256 `5a74666d288b9cf23550348b22f38e69beb398f1e57f6dbeefce85143d8ff7b6`

### Combined counter index and restored binding check

Compare 217b04b4f against da845d0c1 using the release recipe. Both hold
one image reference. The later build also constructs the prepared profile
index in bulk and compares saved bindings against the restored NIL. The
first 21 warm pairs below ran under load. Version used 171 → 142 ms user
CPU, 140 → 144 ms system CPU, 34,599 → 35,126 minor faults and zero major
faults. In that session system SBCL took 21.81 ms against 170.45 ms
(7.701, 7.436–8.009). In a separate 21-pair run against compressed SBCL
the times were 145.53 → 100.48 ms (0.665, 0.631–0.742).

Repeating version for 51 pairs gave 118.36 → 114.83 ms (0.954,
0.917–1.012). Across all 72 pairs the median of the within-pair first-byte
ratios was 0.923 (0.886–0.971) and total CPU was 200.37 → 189.63 ms
(0.932, 0.891–0.948). Compare within each pair on this shared machine.

| Task | First byte (ms) | First ratio (95% interval) | Exit (ms) | Exit ratio (95% interval) | Peak MiB |
|---|---:|---:|---:|---:|---:|
| OCICL version | 193.07 → 167.71 | 0.834 (0.814–0.917) | 228.13 → 203.78 | 0.853 (0.831–0.916) | 278.7 → 277.7 |
| OCICL lint | 216.52 → 185.14 | 0.878 (0.827–0.906) | 256.34 → 223.40 | 0.883 (0.847–0.923) | 283.8 → 282.6 |
| Squares | 54.38 → 57.66 | 1.069 (0.967–1.209) | 62.06 → 66.33 | 1.031 (0.963–1.206) | 52.1 → 52.6 |
| Compiler eval | 267.60 → 259.36 | 0.980 (0.933–1.083) | 293.38 → 289.30 | 0.986 (0.932–1.083) | 138.4 → 137.8 |

- Before 407995840 bytes, SHA-256 `b81c7d2f5c0dcd3d39f1aba23380e47283411ac1e958c9e7cdf5cdefc2f6f727`
- After 408048960 bytes, SHA-256 `4f7de0b9c33c5ec2e93677453c7ba0876bfce9417cc3d8073afd6b9b11fae38a`

### Compact owners for saved objects

One private mapping holds disjoint runs of 16-byte blocks. A saved
object needs only its tagged address, length in blocks and storage kind.
On x86-64 that is 16 bytes instead of 40. Keep these spans first and
newly promoted objects second. Both share the same ordinals in the
address index and the GC card table. Sweeping a gap in the saved prefix
renumbers both parts. The collector still checks native writes into both
parts, including when a saved object points to a young value that moves.
The file format stays the same. The loader still checks aligned extents
and the table retains the mapping for the lifetime of every span.

OCICL has 1,247,775 such objects, so this saves 28.56 MiB of private
writes. Squares has only 5,596, a saving of 131 KiB. In a preliminary
trial, the original Squares files gave a 3.6% slowdown over 193 pairs.
Byte-identical copies of each build ran about 7% faster than their own
originals over 41 pairs each and incurred 369–410 fewer minor faults.
Comparing the fresh copies to one another gave 1.002 (0.979–1.018)
over 65 pairs. A warm file cache alone does not ensure equivalent page
fault behavior. Keep both sets of results. To repeat the control on
Linux, use new files on the same filesystem for each build.

```bash
for side in before after; do
    for app in squares ocicl; do
        cp -f --reflink=never "build/startup/$side/$app" "build/startup/$app-$side"
        cmp "build/startup/$side/$app" "build/startup/$app-$side"
    done
done
python3 bench/startup/apps.py --pairs 51 build/startup/squares-{before,after}
python3 bench/startup/apps.py --pairs 51 build/startup/ocicl-{before,after} version
```

Final version against 217b04b4f with the release recipe above. In the
21 warm pairs below, version used 81 → 78 ms user CPU, 84 → 74 ms system
CPU and 35,369 → 27,766 minor faults, with zero major faults. Median
total CPU per launch fell from 165.48 to 147.25 ms (0.895, 0.857–0.925)
and lint from 180.40 to 159.69 ms (0.893, 0.874–0.929). Private dirty
pages at first output fell from 123,628 to 94,368 KiB. The concurrent
work to install functions can still determine when output appears.

On 51 fresh-copy pairs, Squares took 29.17 → 29.17 ms (1.001,
0.984–1.016). OCICL version took 97.15 → 95.15 ms (0.982, 0.971–1.018)
and 171.40 → 150.68 ms CPU (0.892, 0.870–0.907). The consistent wins
are CPU and memory. First byte was inconclusive. Separate 21-pair runs
gave 13.67 → 91.64 ms against system SBCL (6.741, 6.610–6.913) and
163.48 → 96.86 ms against compressed SBCL (0.600, 0.553–0.626).

| Task | First byte (ms) | First ratio (95% interval) | Exit (ms) | Exit ratio (95% interval) | Peak MiB |
|---|---:|---:|---:|---:|---:|
| OCICL version | 92.51 → 92.65 | 1.012 (0.978–1.040) | 115.67 → 111.70 | 0.960 (0.932–0.999) | 278.3 → 252.2 |
| OCICL lint | 104.61 → 105.69 | 0.986 (0.954–1.042) | 130.59 → 124.08 | 0.956 (0.923–0.997) | 283.1 → 257.9 |
| Squares | 30.36 → 31.15 | 1.029 (0.985–1.049) | 35.31 → 36.11 | 1.026 (0.987–1.041) | 52.5 → 51.3 |
| Compiler eval | 129.18 → 127.02 | 0.976 (0.947–1.073) | 146.22 → 143.13 | 0.993 (0.946–1.063) | 138.6 → 137.7 |

- Before 408048960 bytes, SHA-256 `4f7de0b9c33c5ec2e93677453c7ba0876bfce9417cc3d8073afd6b9b11fae38a`
- After 408098704 bytes, SHA-256 `05043b12c5ade2b2097c0539dadd06d15930bce1e7219794a2568ef46532d2ac`

### Map initial helper counters privately

EGLINK04 adds the length and initial bytes of the helper counters for
Linux x86-64 standalone executables. Compute each initial seed and cursor
from the verified profile site at save time. The writer checks each
counter displacement and checksums the saved heap on disk. The loader
bounds the counter span against the installed sites. Strict replay
reconstructs each counter independently and compares all its bytes.

The code stays RX. The counters are a separate non-executable, writable
private mapping, with a copy fallback. A second launch sees the original
values. A unit test covers a partial last page, failed mapping, a damaged
seed and an incorrect length. Existing executables carry their matching
loader. Separate images keep EGLINK01 and full verification.

With the release recipe against 025300681, OCICL grew by 6,475,264 bytes.
At first output only 44 KiB of the 6,320 KiB counter mapping was private
dirty. Overall private dirty fell from 94,368 to 88,096 KiB. Host speed
changed sharply during the first 21 version pairs below, putting the two
medians in different speed ranges. User CPU was 82 → 119 ms, system CPU
80 → 107 ms, minor faults 27,987 → 26,540 and major faults zero.

Repeating 71 pairs on those files gave 164.88 → 158.54 ms (0.964,
0.952–0.978), 137 → 133 ms user CPU, 128 → 120 ms system CPU,
27,986 → 26,540 minor faults and zero major faults. Across all 92 pairs
first byte was 163.87 → 157.81 ms (0.965, 0.953–0.978) and total CPU
260.05 → 249.81 ms (0.964, 0.947–0.972). The fresh-copy control gave
170.55 → 161.91 ms (0.944, 0.924–0.970) for version and 53.71 → 54.01 ms
(0.997, 0.979–1.005) for Squares over 51 pairs. System SBCL took 22.93 ms
against 158.58 ms (6.882, 6.625–7.000) in a separate 21-pair comparison.

| Task | First byte (ms) | First ratio (95% interval) | Exit (ms) | Exit ratio (95% interval) | Peak MiB |
|---|---:|---:|---:|---:|---:|
| OCICL version | 92.21 → 152.99 | 0.972 (0.919–0.998) | 110.96 → 182.24 | 0.964 (0.922–0.990) | 248.7 → 242.7 |
| OCICL lint | 104.65 → 102.35 | 0.966 (0.927–1.020) | 125.28 → 119.80 | 0.952 (0.922–0.978) | 254.0 → 248.1 |
| Squares | 30.88 → 31.45 | 1.010 (0.992–1.034) | 35.27 → 36.30 | 1.019 (0.994–1.032) | 52.5 → 51.3 |
| Compiler eval | 226.70 → 230.58 | 1.020 (0.945–1.064) | 254.69 → 257.43 | 1.019 (0.950–1.061) | 138.8 → 137.5 |

- Before 408098704 bytes, SHA-256 `05043b12c5ade2b2097c0539dadd06d15930bce1e7219794a2568ef46532d2ac`
- After 414573968 bytes, SHA-256 `74e5ae065024007a672a0eca881acbd87900d52d1a6828c6a6b3f97fd2cea697`

### Keep relocation records out of the launch path

On Linux x86-64 an ordinary standalone application uses EGUNIT04 for the
packed compiler and EGLINK05 for prelinked helpers. The machine code,
profiling counters, stack maps and resume records remain directly
accessible. Each section ends with a raw DEFLATE stream and its 64-bit
little-endian byte length. Normal startup reads the length and skips
the stream. Existing executables keep their own loaders. This change
does not alter separate images or require a compression library.

The stream stores patch positions as distances within each function.
For each row, store the distance, kind and operand as three 32-bit
little-endian words, grouped into twelve byte columns across functions.
Each shortened prefix starts with its first row index. The saver checks
every reconstructed prefix against the verified input and checks the
compressed stream by inflating it before writing. A second save and
`EGCL_VERIFY_IMAGE=1` reconstruct the original records. The decoder limits
the row count to one per four code bytes, since displacement fields
cannot overlap.

🟩 **OCICL shrank by 38.30 MB and reached first output 7.0% sooner.**
Compare fresh Linux x86-64 release builds of `48e5531af` and `ee2287732`
with the recipe above. Both used OCICL 2.21.0 at `60a7873f0a2a` with
the same local edits. Sizes in MB use 1,000,000 bytes.

| File | Before MB | After MB | Reduction |
| --- | ---: | ---: | ---: |
| OCICL | 407.58 | 369.28 | 9.4% |
| OCICL packaged with `zstd -6 -T1 -c` | 78.33 | 67.88 | 13.3% |
| Squares | 56.11 | 47.27 | 15.8% |

The two archives hold 7,319,876 bytes in place of 45,798,960 bytes
of relocation rows, with a small additional cost for indexes and framing.
An independent decoder recovered all 5,549,430 rows. All 12,778 compiler
and 35,680 helper prefixes matched the originals after reconstruction.
Both sections had byte-identical machine code.

Run the `apps.py` commands above with the default 21 alternating pairs
and again with `--pairs 51` before the paths. Version and Squares also
had 51 pairs on fresh copies of the same binaries. The table pools all
runs with a warm file cache. Times and peak resident memory are medians.
The first-output ratio is the median of individual after/before ratios,
with a 95% interval. For the GC row, replace `bench/startup/squares.lisp`
and `show-squares` in the save recipe with `tests/image/collection.lisp`
and `check-collection`. Each launch must print `SURVIVED`.

| Task | Pairs | First output ms | Paired ratio (95% interval) | CPU ms | Peak MiB |
| --- | ---: | ---: | ---: | ---: | ---: |
| OCICL version | 123 | 92.42 → 85.30 | 0.930 (0.913–0.948) | 148.22 → 137.39 | 241.64 → 207.18 |
| OCICL lint | 72 | 100.98 → 94.22 | 0.932 (0.920–0.957) | 157.49 → 150.84 | 246.24 → 212.21 |
| Squares | 123 | 29.85 → 28.69 | 0.957 (0.951–0.966) | 34.30 → 32.82 | 52.14 → 41.54 |
| Compiler eval | 72 | 129.64 → 127.13 | 0.966 (0.945–0.978) | 237.68 → 233.15 | 137.72 → 137.61 |
| Full GC | 72 | 68.74 → 68.13 | 0.993 (0.978–1.007) | 72.85 → 72.15 | 61.00 → 50.77 |

Host load varied. The initial 21 version pairs were inconclusive
(0.985, 0.867–1.111). The fresh copies and final 51 pairs gave 0.922
(0.899–0.932) and 0.937 (0.901–0.952) respectively. Compiler eval
was inconclusive in the final repeat alone (0.975, 0.965–1.015).
Cold file caches and other platforms remain unmeasured.

🟧 **Saving costs more.** Over 21 pairs on a busy host, writing Squares
from the compiler took 800.87 → 1,125.53 ms through exit (1.406,
1.336–1.480). Launching a saved app to write another executable took
602.47 → 951.95 ms (1.632, 1.450–1.717).

For the save measurements, use the same fresh directories and the
`apps.py` driver with a shared absolute output path. Read the exit column
for the total cost of writing a file. The first byte here is the marker
printed before the save starts. For the second save run the same driver
with `BEFORE/stage AFTER/stage` after creating each stage as below.

```bash
dest=$PWD/build/startup/resaved
save="(progn (format t \"saving~%\") (finish-output) (egcl-ext:save-lisp-and-die \"$dest\" :executable t :application t :toplevel #'show-squares))"
python3 bench/startup/apps.py BEFORE/egcl AFTER/egcl --no-init \
    --load bench/startup/squares.lisp --eval "$save" >build/save.csv
for out in BEFORE AFTER; do
    "$out/egcl" --no-init --load bench/startup/squares.lisp \
        --eval "(defun save-again () $save)" \
        --eval "(egcl-ext:save-lisp-and-die \"$PWD/$out/stage\" :executable t :application t :toplevel #'save-again)"
done
python3 bench/startup/apps.py BEFORE/stage AFTER/stage >build/resave.csv
EGCL_VERIFY_IMAGE=1 "$dest"
```

OCICL executables used for the comparison

- Before 407582752 bytes, SHA-256 `095dc363191c08a1dd7eefec8a4c3c8f519513e4411578eee9180fe7a054d538`
- After 369282944 bytes, SHA-256 `3fcbf48d1b7e902ef5c60ab96c06e516f5a985acbbf88432e84691acbca10251`

### Smaller mapped directories and shared resume tables

Use the same Linux x86-64 release recipe and OCICL snapshot as the
relocation experiment. Start at `9a64be5b0`, which includes that change.
Each step below includes the preceding changes.

* Prepared helper slot plans now use the same 32-bit indices as the
  runtime. The 64 MiB pool can hold at most 8,388,608 eight-byte slots.
  The loader checks each index against the saved extent.
* For a direct standalone heap whose tagged offsets all fit in 32 bits,
  EGHEAP09 stores each identity hash and its key in a single word.
  The key remains intact when the collector clears a dead object's hash.
  The object directory stores tagged 32-bit distances from the first
  variable-size object. Sweeping can replace a distance with a smaller
  owner ordinal or a vacancy. Larger heaps and separate images retain
  wide entries.
* EGUNIT05 and EGLINK07 group identical resume tables within each section.
  A five-byte reference gives the table offset and the widths of its
  operation and instruction position fields. Both widths range from one
  to four bytes and the kind occupies one byte. Each function keeps its
  own call flags. Rows remain directly readable in mapped memory.
  The shared tables and their little-endian 64-bit length precede the
  DEFLATE archive. The saver reconstructs every original prefix and
  compares it byte for byte. Strict verification and a second save can
  recover both original record widths.

For paired timings, use `apps.py` as above. To measure repeated identity
lookups across collections, use `tests/image/identities.lisp` and
`check-keys` in the Squares recipe. Expect `HASH-OK`. The workload
saves 65,537 distinct vector keys in an EQ table, deletes alternate
entries, collects three times and checks the remaining values. Run
`EGCL=target/release/egcl bash tests/image/run.sh` to check normal and
strict reloads, nested roots, closures, re-saving and a callback.

🟩 **File sizes in bytes**

| Step | Revision | OCICL | Squares |
| --- | --- | ---: | ---: |
| Compressed relocations | `9a64be5b0` | 369,282,944 | 47,270,544 |
| Narrow helper slots | `c512f6a61` | 367,453,680 | 47,269,920 |
| Pack identity rows | `d42e08ffd` | 360,874,416 | 47,160,432 |
| Relative collector directory | `e39e71cb4` | 355,922,384 | 47,146,256 |
| Shared resume tables | `66384b954` | 338,196,768 | 41,931,888 |

The final OCICL has 2,922,652 bytes of compiler resume tables and
6,236,760 bytes of helper tables. Independent decoding recovered
all 12,778 compiler and 35,680 helper prefixes. The corresponding
machine code sections matched byte for byte. A launcher rebuilt after lint cleanup
in another directory was 64 bytes smaller.
The executable code, read-only data and read-only relocation data
sections matched. File sizes and hashes here refer to the timed builds.

Each step had 21 alternating pairs against its predecessor. The first
slot trial showed slower Squares (paired first-output ratio 1.038,
95% interval 1.012–1.061). The directory trial showed slower OCICL lint
(1.054, 1.004–1.061). Repeating each comparison with fresh copies of
the same binaries for 61 pairs gave 0.994 (0.980–1.012) for Squares
and 0.996 (0.988–1.021) for lint. Host load varied during the trials.

🟧 **Packaging tradeoff.** With `zstd -6 -T1 -c` the compressed file grew
from 67,880,367 to 68,507,029 bytes. Both files unpacked byte for byte.
The reduction in installed size is independent of transport compression.
With `zstd -9 -T1 -c` the same comparison gave 65,503,708 → 66,828,916
bytes. Both round trips matched the executable.

The startup comparisons use the first and last builds above, copied
with `cp --reflink=never` to fresh paths and checked with `cmp`. Use a warm
file cache and alternating launches. Each run has 51 pairs for OCICL and
Squares, 31 for compiler eval, hash lookups and GC. Use `--pairs` before the
paths in the commands above. CPU is total user plus system time. The
ratio is the median paired time to first output, after divided by before.

🟩 **Repeat after the other local builds and tests finished**

| Task | Pairs | First output ms | Paired ratio (95% interval) | CPU ms | Peak MiB |
| --- | ---: | ---: | ---: | ---: | ---: |
| OCICL version | 51 | 85.42 → 80.40 | 0.936 (0.924–0.967) | 142.11 → 132.27 | 206.64 → 177.75 |
| OCICL lint | 51 | 93.17 → 88.39 | 0.928 (0.911–0.957) | 151.48 → 141.03 | 211.63 → 182.56 |
| Squares | 51 | 29.12 → 26.13 | 0.891 (0.874–0.906) | 33.51 → 29.82 | 42.12 → 35.11 |
| Compiler eval | 31 | 127.02 → 122.42 | 0.976 (0.930–1.013) | 235.53 → 233.84 | 138.22 → 138.30 |
| Saved EQ keys | 31 | 113.23 → 109.84 | 0.976 (0.965–0.993) | 118.85 → 114.38 | 54.20 → 45.93 |
| Full GC | 31 | 66.89 → 63.11 | 0.948 (0.930–0.970) | 71.55 → 67.48 | 49.58 → 41.63 |

**Initial run on the busy host**

Other tests ran during these measurements. Compare within each pair
as machine load changed substantially across tasks.

| Task | Pairs | First output ms | Paired ratio (95% interval) | CPU ms | Peak MiB |
| --- | ---: | ---: | ---: | ---: | ---: |
| OCICL version | 51 | 147.84 → 140.06 | 0.949 (0.933–0.964) | 241.96 → 225.86 | 207.09 → 178.85 |
| OCICL lint | 51 | 167.68 → 157.77 | 0.942 (0.921–0.953) | 263.28 → 241.68 | 211.79 → 183.65 |
| Squares | 51 | 119.58 → 102.91 | 0.962 (0.891–1.073) | 93.95 → 72.97 | 42.22 → 35.25 |
| Compiler eval | 31 | 241.48 → 238.25 | 0.983 (0.958–1.022) | 399.12 → 408.95 | 138.34 → 138.45 |
| Saved EQ keys | 31 | 212.45 → 204.18 | 0.968 (0.929–0.997) | 220.03 → 210.93 | 54.59 → 46.58 |
| Full GC | 31 | 122.74 → 117.13 | 0.956 (0.938–0.971) | 130.76 → 123.27 | 49.84 → 42.30 |

Saving Squares from EGCL took 1,059.16 → 1,101.52 ms through exit
(21 pairs, ratio 1.028, 0.948–1.082). A second save took 976.81 →
1,007.01 ms (1.034, 0.975–1.069). Both are inconclusive. These
compare against the build that already compresses relocations.
Use the save and re-save commands in the preceding section.

The two OCICL SHA-256 values identify the pair.

- Before `3fcbf48d1b7e902ef5c60ab96c06e516f5a985acbbf88432e84691acbca10251`
- After `897db6e1630caffde016de913e58adef0fdd7f00b8ba8883121502a0faa68137`
