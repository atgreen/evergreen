# Generic function dispatch

## Structure lookup by layout · 31 December 2026

The eight-entry cache in 6729ad61b missed on every dispatch when nine
structure types took turns. Each miss rebuilt the cache and allocated
160 bytes. Looking up the exact row by the instance's layout ID saves
14,400,000 bytes over [90,000 rotating dispatches](structure-rotation.lisp).
It also speeds up the [three-type workload](structure.lisp), where the
cache already fit.

| Workload | Cached median | Indexed median | Elapsed time saved | Bytes per batch, cached → indexed |
|---|---:|---:|---:|---:|
| Three types | 219.8 ms | 155.7 ms | 29.2% | 35,200,080 → 35,200,080 |
| Nine types in rotation | 328.7 ms | 162.1 ms | 50.7% | 46,240,288 → 31,840,288 |

On Linux x86-64, each workload ran in six pairs of fresh processes,
reversing the starting version each pair. Each process warmed up once,
then timed five batches. The medians cover [all 30 batches per version
and workload](structure-layout.csv).

```sh
target/release/egcl --no-init < bench/dispatch/structure.lisp
target/release/egcl --no-init < bench/dispatch/structure-rotation.lisp
```

## Structure row cache · 30 December 2026

[structure.lisp](structure.lisp) times 20,000 rounds of three generic
dispatches, one TYPE-OF and one TYPEP over three workload structures
registered beside 16 filler structures: 100,000 structure-row lookups
per call. The parent is 7dfbd1f3.

**The cache cut median elapsed time by 47.3%** across eight alternating
launches. Each launch timed five calls after one warm-up batch, and the
starting order reversed every pair. Launch medians ran 349.0–411.9 ms
for the parent and 183.3–243.1 ms with the cache. Both versions allocated
the same 35,200,080 bytes per call, so cache hits add no allocation.

| Version | Calls | Median elapsed | Median CPU |
|---|---:|---:|---:|
| Parent | 40 | 365.1 ms | 379.6 ms |
| Cache | 40 | 191.5 ms | 221.2 ms |

The [raw observations](structure.csv) hold every timed call. Run with
`target/release/egcl < bench/dispatch/structure.lisp`.

## Primitive receiver counts after a cache hit · 20 December 2026

The CL-JSON and YASON encoders call generic functions on ordinary Lisp
values. A successful method lookup used to enter the class registry in
T1 and read a symbol cell to count the receiver. The cache now keeps
the live class vector and the position of the counter seen on the first
call. Each hit checks the method list, class identity and counter key.
Replacing or removing the class clears the live slot. The ordinary
observer still handles changes and classes outside the first four keys.

**CL-JSON retired 1.27–2.60% fewer instructions. YASON retired 5.96%
fewer in both launches.** The mixed-receiver test checks the dispatch
cost in isolation. All three workloads check results.

| Program | CPU | Parent M instr | New M instr | Change | M calls saved | Parent ms | New ms |
|---|---:|---:|---:|---:|---:|---:|---:|
| CL-JSON | 3 | 20,786.32 | 20,246.73 | -2.60% | 13.48 | 2,618.13 | 2,425.18 |
| CL-JSON | 4 | 20,900.07 | 20,633.65 | -1.27% | 5.76 | 2,645.16 | 2,536.37 |
| YASON | 1 | 1,879.63 | 1,767.55 | -5.96% | 2.70 | 167.97 | 155.53 |
| YASON | 1 | 1,880.09 | 1,767.99 | -5.96% | 2.70 | 166.72 | 153.33 |
| Mixed receivers | 3 | 108.03 | 83.07 | -23.11% | 0.56 | 10.67 | 8.55 |
| Mixed receivers | 4 | 107.98 | 83.04 | -23.10% | 0.56 | 10.38 | 7.90 |

Each row shows the medians of eight alternating pairs of instruction
counts and eight separate timing pairs on one pinned core. The two
launches reversed the starting order. The first two [YASON](yason.lisp)
launches used version 0.8.3 and checked all three encoded batches against
the reference string. The [mixed test](primitive.lisp) used 120,000
dispatches. EGCL ran a plain Linux x86-64 bundle with automatic T2.
The [parent](https://github.com/atgreen/evergreen/commit/6c5bda0904e2904c433550db5edf7935c3709a44)
and candidate had matching sets of T2 functions at measurement boundaries.

The median paired time reductions in CL-JSON were 3.87% and 1.65%.
Resampling each launch’s eight instruction pairs 10,000 times gave
95% intervals of 1.73–4.35% and 1.30–1.37% fewer instructions.
The pairs share processes. The difference between launches shows why
the narrower interval alone understates uncertainty. Branch misses rose
3.08% on CPU 4 and fell about 14% on CPU 3.

The [raw observations](primitive-receivers.csv) include the earlier
vector-only experiment. It saved 19.09% of the mixed test’s instructions
and four calls per hit. Checking the counter key as well saved about
23.1% and removed an additional 80,000 observer calls for the four
tracked types. In CL-JSON the vector alone saved 2.34% in one launch,
within the range of the final change.

In direct comparisons with the vector alone, adding the counter key
saved another 1.08% of YASON instructions in both launches. On CPU 1
the release build shared the core. The processes spent about half
the interval waiting to run. Branch misses rose 31.84% and elapsed
time rose 7.23%. On CPU 4 misses fell 5.51% and time fell 4.21%.
One earlier attempt had different T2 sets and was discarded.

### What runs on each hit

In the installed EGCL T2 body of `%PRIMITIVE-PRIMARY`, the parent’s
indirect call at `+0x1cc` entered `%CLASS-REGISTRY`. That routine read
the symbol cell through the runtime. The new body reads the vector
through the cached entry and updates the counter directly on a matching
key. It grew from 1,186 to 1,809 bytes. The warmed SBCL dispatcher for
`CLASSIFY-VALUE` was 598 bytes. It tests tags and object headers and
selects the method without maintaining EGCL’s receiver diagnostics.
These bodies do different amounts of work. The measured savings above
compare EGCL with its own parent.

## Stream classification and integer printing at a5a47d5b

![Warm YASON, output, storage and field-count comparisons](dispatch-a5a47d5b.svg)

**YASON took 27.9% less time** than at 6972d007 by median paired
change. It still took 7.51× as long as SBCL. The two changes removed
work along different parts of the same encoding path.

* Stream classification now looks up each optional function once.
  The [classifier-only trial](classify-a5a47d5b.csv) improved YASON
  by 11.3%.
* The integer printer now uses digits directly for ordinary non-radix
  output. Private streams check the last character of a completed
  chunk for FRESH-LINE and compute the exact column on demand. The
  [printer trial](printer-a5a47d5b.csv) improved YASON by another 16.7%.

[Matched flamegraphs](flame-a5a47d5b.svg) and [inclusive path samples](paths-a5a47d5b.csv)
show 240.5 to 186.5 ms of main-thread user CPU per batch. Primitive
classification fell from 58.3 to 35.1 ms, and single-object printing
from 56.1 to 27.9 ms. Profiles use Linux perf at 997 Hz on CPUs 2–3
for 20 checked batches after 11 warmups. EGCL used frame pointers.
Both EGCL runs share the SBCL reference from the previous comparison.

[Unprofiled timings](dispatch-a5a47d5b.csv) cover two fresh process
groups with the same six-order rotation as below. The 95% bootstrap
interval for the reduction across 24 warm pairs was 26.2–29.1% for YASON,
29.5–39.2% for [hexadecimal offsets](output.lisp) and 4.5–9.0% for
[storage dispatch](storage.lisp). Field counting was 3.3% slower,
with an interval from 1.0% faster to 5.6% slower.

[Warm CL-JSON](json-a5a47d5b.csv) took 3.899 s versus 4.240 s before
and 1.436 s on SBCL (2.71×). The median paired change was −4.85%
across 12 warm pairs on CPUs 0 and 4. Its interval of −10.98% to
+3.46% leaves the wall-time change inconclusive. [Counter runs](controls-a5a47d5b.csv)
found 2.01% and 2.51% fewer cycles with essentially unchanged RSS.
Babel cycles changed −0.20% and +0.80%. CL-PPCRE cycles ranged from
−1.82% to +2.63% across six groups including four repeats on CPU 0.
The median cycle change was −0.01%, but median elapsed change was +2.08%.

The two initial CL-JSON requests showed a 5.7% slowdown. In six
[fresh-process rechecks](first-a5a47d5b.csv) on CPU pairs 0–1, 2–3
and 4–5, changes varied in both directions. The median paired change
was −0.78% for CL-JSON and −0.59% for CL-PPCRE.

## Reusing the receiver type at 6972d007

![Warm elapsed times for YASON and field counting](dispatch-6972d007.svg)

**YASON improved 8.95% and field counting improved 12.07%** by the
median paired change against 1973df2f. A hit in a two-argument method
cache already identifies the receiver type. EGCL now uses that result
to update the live class counters. If every method accepts any second
argument, the cache can also skip checking its type until the methods
change.

[Elapsed measurements](dispatch-6972d007.csv) cover two fresh groups on
CPUs 2–3 and 4–5. After one warmup in each process, we ran all six
orders of the three versions twice, pinning the main threads to CPUs
2 and 4 respectively. Each run checked the result. Resampling 24 warm
pairs gave 95% intervals of 8.63–9.22% for YASON and 8.30–16.04% for
field counting. These pairs share processes. The first field-count
request was 16% slower across just two pairs. A [fresh-process check](first-6972d007.csv)
on CPUs 0–1 alternated the two EGCL builds and found all 12 pairs
faster, with a median improvement of 10.5%.

[Matched YASON flamegraphs](flame-6972d007.svg) and [inclusive CPU times](paths-6972d007.csv)
show two-argument dispatch falling from 71.7 to 54.2 ms per batch.
The last three rows are descendants of dispatch and overlap. Total
profiled user CPU time stayed at 240.5 ms per batch on both EGCL builds,
versus 22.5 ms on SBCL. These separate runs used frame pointers for
EGCL and Linux perf at 997 Hz on CPUs 2–3 over 20 checked batches after
11 warmups. The chart above uses unprofiled wall time.

[CL-JSON warm wall time](json-6972d007.csv) was 3.963 s versus
4.180 s previously and 1.461 s on SBCL (2.71×). The 12 paired changes
on CPUs 0 and 4 were inconclusive, with a median of −1.82% and a 95%
interval of −5.73% to +2.34%. [Hardware counters](controls-6972d007.csv)
show a possible regression. Six groups of five warm pairs ranged from
−0.61% to +2.87% in CL-JSON cycles (median +1.18%, RSS +0.10%).
CPU 6 reported unavailable counters, so a fresh group ran on CPU 2.
Across two groups, CL-PPCRE cycles changed −0.56% and −0.48%, and
Babel changed +0.07% and +0.41%.

## Two-argument method selection at c07a5414

![First-batch timings and CPU stacks](dispatch-c07a5414.svg)

Following WRITE-DELIMITER down the [YASON stacks](paths-c07a5414.csv)
showed repeated searches for applicable methods. EGCL now reuses a
single primary method when both primitive types and the method list
still match. On the second batch, dispatch for two arguments fell from
94 to 38 ms. The method search went from 51 ms to zero observed samples.
Receiver observation rose from 4 to 19 ms. These inclusive times overlap.

[Six fresh groups](dispatch-c07a5414.csv) alternated the previous build,
this build and SBCL with the reverse order. On CPUs 4 and 5, YASON fell
from 378 to 263 ms, still 6.9× SBCL at 38 ms. Five groups improved.
The independent [field count](pair.lisp) on CPUs 6 and 7 fell from 85
to 42 ms versus 5.5 ms for SBCL. All six groups improved. Paired median
ratios and bootstrap intervals were 0.686 [0.502, 0.970] and
0.434 [0.390, 0.877]. Compare within each run because host load varied.

[Four alternating pairs](controls-c07a5414.csv) showed mean cycle changes
of −0.09% for CL-JSON, −1.21% for CL-PPCRE and −2.72% for Babel.
One Babel pair fell 12.86%, so the mean gives weak evidence of a gain.

## Printing integers at 47966821

![First-batch YASON and offset timings with CPU stacks](dispatch-47966821.svg)

EGCL's 512-byte T1 PRINC entry delegated to FORMAT and its 9,556-byte
control interpreter. SBCL's 316-byte PRINC reached its integer output
routine through OUTPUT-OBJECT. EGCL now sends fresh digits directly
for non-pretty integer output. It still checks the stream and honors
the current print base and radix. The [inclusive profiles](paths-47966821.csv)
put first-batch PRINC at 290 ms before and 27 ms after. No samples
remained under the control interpreter. On the second batch PRINC
fell from 233 to 30 ms, versus about 13 ms on SBCL.

[Six fresh groups](dispatch-47966821.csv) alternated bee2031e, 47966821,
SBCL 2.6.11 and the reverse on CPUs 2 and 3. YASON fell from 437 to
269 ms, still 12.8× the SBCL median of 21 ms. The independent
[hexadecimal listing](output.lisp) fell from 136 to 18 ms. Feed it
to each executable and check OUTPUT-PASSED. Paired median ratios were
0.617 [0.442, 0.896] and 0.193 [0.120, 0.208] using the bootstrap
procedure below. Both improvements held in all six groups.

[Four alternating control pairs](controls-47966821.csv) gave mean cycle
changes of −1.63% for JSON and +2.20% for CL-PPCRE. The Babel mean
of −13.0% includes a −43% outlier. The host was shared.


## Simple vectors and string streams at bee2031e

![Elapsed times and matched first-batch YASON stacks](dispatch-bee2031e.svg)

YASON invokes a generic function for indentation even when the selected
method does nothing. SBCL emitted a 28-byte fast method for that case.
EGCL's T1 generic entry was 2,911 bytes and called the method selector
on each ordinary string stream. The primitive table now covers built-in
string streams and simple vectors. It distinguishes the latter from
other vectors while reporting VECTOR for receiver profiles. EQL hits
and methods that need a next method retain full selection.

[Inclusive profile times](paths-bee2031e.csv) show first-batch indentation
falling from 311 to 49 ms. Receiver observation fell from 305 to 35 ms.
These times overlap. Zeros mean no matching frame sampled. SBCL had only
20 samples on the first batch and 14 on the second. The second EGCL batch
spent 233 of 460 ms in PRINC, versus about 13 of 30 ms on SBCL.

[Six fresh groups](dispatch-bee2031e.csv) on CPUs 0 and 1 compared 9a925807,
bee2031e and SBCL 2.6.11 in that order and its reverse. Use the YASON
procedure below and feed [storage.lisp](storage.lisp) to the same three
executables. Storage counts input stream, simple vector and string sizes
through distinct methods. Median elapsed fell from 1.058 to 0.764 s for
YASON and from 169 to 38 ms for storage. Median paired ratios were 0.672
[0.645, 0.766] and 0.248 [0.151, 0.298] respectively, with 95% bootstrap
intervals from 10,000 resamples of six groups and seed 5066. The host
was shared. YASON still took 20.6× the 37 ms SBCL median.

[Warm controls](controls-bee2031e.csv) on CPUs 4 and 5 gave mean cycle
changes of +0.14% for JSON, −0.64% for Babel and +1.48% for CL-PPCRE.
A further twelve CL-PPCRE pairs averaged +3.09% with eleven slower.
Each process ran one warmup before alternating measured requests.

## Mixed receivers

Run the checked mixed-receiver probe from the repository root.

```sh
target/release/egcl <bench/dispatch/primitive.lisp
sbcl --noinform --no-sysinit --no-userinit --script bench/dispatch/primitive.lisp
```

Each timed sample contains 120,000 calls after 600,000 warmup calls.
Compare allocation counts and elapsed time. Short SBCL samples have
limited clock resolution.

## Transfer to YASON

This separate workload encodes a vector of 20,000 records three times.
Each record contains an integer ID, a status string and a byte value.
Setup constructs a reference using FORMAT. The timed region includes
building each output string and checking all 380,269 characters.
The workload deliberately exercises YASON's own generic methods and
EQL specializers. It stays separate from the published application suite.

These are the sources used on Linux x86-64. Use clean checkouts of
the same revisions for both implementations.

| Source | Revision |
| --- | --- |
| [YASON](https://github.com/phmarek/yason) | `0c84b29a32c284f6b4be6f8587ff89b5702a6fda` |
| [trivial-gray-streams](https://github.com/atgreen/trivial-gray-streams) | `e3c675548a9d935fc40860349ed984687c75abe0` |
| [Alexandria](https://github.com/atgreen/alexandria) | `ec09d2346f2314fe799cd76002e465b88623417d` |

Set the three source directories to your checkouts. The example uses
the Alexandria install from bench/apps. Give each build a private
compiled-file cache, and run once to populate it before comparing
fresh processes in alternating order.

```sh
alexandria="$PWD/build/bench-apps/deps/ocicl/alexandria-ec09d23"
gray="$HOME/git/trivial-gray-streams"
yason="$HOME/git/yason"
registry="(asdf:initialize-source-registry '(:source-registry
  (:tree \"$alexandria/\") (:tree \"$gray/\") (:tree \"$yason/\")
  :ignore-inherited-configuration))"
{ echo "$registry"; cat bench/dispatch/yason.lisp; } |
  XDG_CACHE_HOME="$PWD/build/yason-egcl" target/release/egcl
{ echo '(require :asdf)'; echo "$registry"; cat bench/dispatch/yason.lisp; } |
  XDG_CACHE_HOME="$PWD/build/yason-sbcl" sbcl --noinform --no-sysinit --no-userinit --disable-debugger
```

Require a line containing only `YASON-PASSED` and check for errors.

## Linux x86-64 observations

These are preliminary seconds on a shared host with other tests running.
The two EGCL builds used automatic promotion. Before was 0249e94a.
After was 004f9e02. The latter includes primitive classification,
class-history lookup and elimination of unused next-method closures.
Each pair used fresh processes. The execution order alternated.
The CL-JSON column measures the unchanged five-round application
benchmark on CPUs 0 and 1. The YASON columns measure the separate
three-encode workload above on CPUs 8 and 9. Compare within a workload.

| Pair | CL-JSON before | CL-JSON after | YASON before | YASON after | YASON SBCL 2.6.10 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1 | 14.174 | 13.159 | 3.135 | 2.530 | 0.066 |
| 2 | 14.418 | 12.991 | 2.823 | 2.616 | 0.066 |
| 3 | 14.696 | 13.518 | 3.007 | 2.455 | 0.062 |
| 4 | 14.795 | 13.527 | 2.974 | 2.428 | 0.062 |

The medians fell by 8.4% for CL-JSON and 16.7% for YASON.
YASON allocation fell from 492,247,536 to 400,087,008 bytes.
SBCL allocated about 13.4 MB. The remaining YASON time ratio is
roughly 39 to 1. The small sample and concurrent load limit precision.
CL-PPCRE showed no clear improvement in a separate test of the first
change alone. These observations do not establish release performance.

## Guarding EQL specializers

YASON has methods for particular values. Previously one such method
disabled class history for every input to that generic function. In
337d1935 the history records which values must go through full method
selection. An integer that misses all those values can reuse a class
entry. Methods with no EQL specializers skip the scan.

The first prototype scanned inline. In one four-pair run the YASON
median fell from 2.681 to 2.309 seconds, but a repeat of the mixed
receiver probe without EQL methods rose from 58.9 to 63.6 ms.
CL-JSON moved from 13.14 to 13.34 seconds with mixed results across
pairs. The committed version moved the scan to a conditional helper.
The mixed probe then rose from 59.4 to 60.3 ms with unchanged allocation
(9,920,000 bytes per sample). These comparisons used separate runs.

The following fresh comparison isolates the committed change on YASON.
The left column uses 004f9e02, the right EGCL column uses 337d1935.
The order reversed on alternate runs, including SBCL.

| Run | YASON before | YASON after | YASON SBCL |
| --- | ---: | ---: | ---: |
| 1 | 2.5226 | 2.2869 | 0.062 |
| 2 | 2.5229 | 2.3253 | 0.054 |
| 3 | 2.4101 | 2.3391 | 0.067 |
| 4 | 2.4403 | 2.6155 | 0.064 |

The median fell 6.0% from 2.481 to 2.332 seconds, closing 6.2% of
the gap to SBCL. Allocation fell to 395,287,504 bytes. The last pair
regressed and EGCL still took 37 times as long as SBCL at the median.

## Cumulative CL-JSON comparison

This separate run compares the original eeef5066 code with 337d1935.
It includes the [character and library changes](../characters/README.md)
and all the dispatch changes above. These numbers cannot isolate the
effect of the EQL check. The unchanged bench/apps JSON workload ran
in fresh processes on CPUs 0 and 1 with automatic promotion and the
same dependencies. Each row reverses the previous execution order,
starting with the baseline, SBCL and then the candidate. Times are
seconds on a shared Linux x86-64 host during other validation.

| Run | eeef5066 | 337d1935 | SBCL |
| --- | ---: | ---: | ---: |
| 1 | 15.2225 | 13.1320 | 1.2730 |
| 2 | 14.8413 | 12.9289 | 1.2457 |
| 3 | 14.6785 | 12.8200 | 1.2734 |
| 4 | 15.0380 | 12.8832 | 1.3124 |

CL-JSON took less time in every pair. The median fell from 14.940 to
12.906 seconds (13.6%). SBCL took 1.273 seconds. That closes
14.9% of the original time gap, leaving EGCL at 10.1 times SBCL.
Halving the baseline on this host would require 7.470 seconds.
The shared load and four pairs limit the precision of these estimates.

## Cumulative comparison through 2a6a626b

This repeat covers all changes since eeef5066, including the
[package and binding work](../packages/README.md) and the
[EXPT correction](../numbers/README.md). The same two applications
improved in all four pairs. Time each workload independently on
the same CPU pair for all three builds. Here CL-JSON used CPUs 4 and
5 and YASON used CPUs 2 and 3. CL-JSON ran baseline, SBCL, candidate
in the first row. YASON ran baseline, candidate, SBCL. Each subsequent
row reversed the order. Times are seconds in fresh processes with
automatic EGCL tiering. The host ran other tests concurrently, so
compare within this table. Host load changed between pairs.

| Application | Pair | eeef5066 | 2a6a626b | SBCL 2.6.10 |
| --- | ---: | ---: | ---: | ---: |
| CL-JSON round trip | 1 | 16.8773 | 13.4281 | 1.4014 |
| CL-JSON round trip | 2 | 16.5728 | 13.7719 | 1.3636 |
| CL-JSON round trip | 3 | 14.9418 | 11.3550 | 1.2587 |
| CL-JSON round trip | 4 | 15.1592 | 11.4082 | 1.2590 |
| YASON encoding | 1 | 2.0882 | 1.8629 | 0.0410 |
| YASON encoding | 2 | 2.2356 | 1.7833 | 0.0320 |
| YASON encoding | 3 | 2.1631 | 1.7562 | 0.0390 |
| YASON encoding | 4 | 2.1102 | 1.6959 | 0.0360 |

CL-JSON fell from 15.866 to 12.418 seconds at the median, a 21.7%
reduction. With SBCL at 1.311 seconds, that closes 23.7% of the gap
and leaves EGCL at 9.47 times SBCL. The halfway target on this run
is 7.933 seconds. Another 4.485 seconds must come off the median.

YASON fell from 2.137 to 1.770 seconds at the median, a 17.2%
reduction. With SBCL at 0.0375 seconds, that closes 17.5% of the gap
and leaves EGCL at 47.2 times SBCL. These results measure the combined
effect of the changes. Individual savings from different runs cannot
be added together.

## Sharing primitive classification within a call

An experiment against 0c367678 reused the primitive class list for
receiver profiling and method selection, looked up the live class
directly and skipped %INVOKE-PRIMARIES when the first primary ignored
the next method. We dropped this change after the application runs.

In the baseline profile, 2,608 samples under BENCH-APP::RUN included
%DISPATCH. Below the innermost dispatch, 1,767 still had JSON frames.
Among the other 841, the first nested MOP function was %OBSERVE-RECEIVER
in 345, %INVOKE-PRIMARIES in 169 and %APPLICABLE-METHODS in 151.
Missing frames make this split approximate.

The mixed probe fell from 107.7 to 88.3 ms per 120,000 calls
(ten samples per build) and from 9.92 to 1.92 MB allocated.
Extrapolating that saving to 1,400,005 ENCODE-JSON calls predicts
0.23 seconds saved if the mix were identical. The actual workload
has optional arguments and a different receiver mix. Separate TIME
runs showed allocation falling from 1,972,082,704 to 1,860,082,304
bytes for CL-JSON and from 396,247,504 to 391,447,504 for YASON.

Fresh processes on shared x86-64 Linux ran in alternating order
starting with baseline, experiment, SBCL. CL-JSON used CPUs 0 and 1,
YASON CPUs 2 and 3. Times are seconds with automatic EGCL promotion.

| Workload | Baseline | Experiment | SBCL |
| --- | ---: | ---: | ---: |
| CL-JSON | 13.6041 | 13.5671 | 1.6862 |
| CL-JSON | 13.5338 | 13.6652 | 1.6879 |
| CL-JSON | 13.7174 | 14.1276 | 1.7134 |
| CL-JSON | 13.5408 | 14.0947 | 1.6941 |
| YASON | 2.4598 | 2.3665 | 0.047 |
| YASON | 2.3757 | 2.4135 | 0.046 |
| YASON | 2.3818 | 2.4167 | 0.044 |
| YASON | 2.3851 | 2.3761 | 0.045 |

CL-JSON rose from 13.572 to 13.880 seconds at the median, 8.21×
SBCL. Its gap widened by 2.6%. YASON split evenly and rose from
2.383 to 2.395 seconds, 52.6× SBCL. Its gap widened by 0.5%.
The lower allocation did not translate into a reliable time saving.

## Mixed primitive dispatch in x86-64 assembly

The same undeclared CLASSIFY-VALUE from primitive.lisp has seven
methods. Each checked sample makes 120,000 calls after 600,000 warmup
calls. SBCL 2.6.10 reported zero bytes consed in all five samples.
Default EGCL d989c990 reported 9,920,000 bytes allocated per sample
in both processes. These numbers include the whole loop.

To inspect SBCL after it has seen all six types, run

```sh
sbcl --noinform --no-userinit --no-sysinit --load bench/dispatch/primitive.lisp \
     --eval "(disassemble #'classify-value)" --quit
```

SBCL's 598-byte GF-DISPATCH begins by testing the argument's tag.
For a fixnum the odd result of subtracting 15 takes L27. There it
selects a value in a register and rejoins the common dispatch code.

```asm
lea  r8, [r10-15]
test r8b, 1
jne  L27
; ...
L27:
mov  rdx, rax
jmp  L3
```

EGCL's entry can promote during the run. Inspect the T2 code for
EGCL-MOP::%SELECT-UNARY in EGCL_PERF_JITDUMP. In this run the helper
had 1,923 bytes. The branch at +0x1f1 for a nonempty method tail
goes to +0x50a. Even with room in the allocation buffer the code
constructs (LIST A) for %DISPATCH before checking method history.

```asm
; +0x565
mov  rdx, [rbp-0x18]        ; argument
mov  [rax], rdx
mov  rdx, [rbp-0x38]        ; NIL
mov  [rax+8], rdx
add  qword ptr [r15+0x28], 16
add  rax, 1                 ; tag the cons
; ... load the four arguments and callee
; +0x5b1
call qword ptr [rax+5]
```

One 16-byte cons per call accounts for 1,920,000 bytes, only 19.4%
of the observed allocation. Removing it alone would leave most of
the allocation unexplained. The two routine sizes cover different
responsibilities and cannot predict speed.

An uncommitted experiment unrolled the four receiver key checks and
used SVREF. T1 %OBSERVE-RECEIVER shrank from 17,160 to 11,037 bytes.
Median CPU milliseconds in process order were 59.1 (original), 70.5
(experiment), 73.1 (experiment), 60.1 (original). Allocation stayed
unchanged. Promotion varied across runs on this shared host. We
discarded the experiment because it showed no speedup.

## Guarded primitive dispatch

In a7559a68 the first ordinary lookup can populate a table indexed by
primitive type. A hit calls the selected primary with the original
argument. The method list must be identical, EQL specializers must miss
and no auxiliary method or next-method continuation may be needed.
The table is shared by T1 and T2. SBCL generates tests for the specific
generic function. EGCL still runs its general type classifier and
receiver profiling code.

Results below are medians of four process medians with five samples
per process on shared Linux x86-64. Three EGCL builds ran in alternating
order on CPUs 4 and 5. The long run changed only the timed call in
primitive.lisp from (mixed-values 20000) to (mixed-values 200000).
SBCL 2.6.10 ran separately on the same CPUs. Concurrent validation jobs
affected elapsed time. CPU time includes worker threads.

| 1,200,000 calls | Elapsed ms | CPU ms | Bytes allocated |
| --- | ---: | ---: | ---: |
| d989c990 | 895.6 | 564.3 | 99,200,000 |
| Experimental linear history | 528.5 | 257.1 | 0 |
| a7559a68 type table | 569.3 | 258.2 | 0 |
| SBCL | 29.0 | 14.7 | 0 |

Both experiments bypassed the argument list and the remaining general
method machinery on eligible hits. The measurements show no clear CPU
advantage for indexing over searching six types. Indexing bounds the
lookup cost as the history grows. EGCL still took about 18 times the
SBCL CPU time. In the original 120,000-call test, all 20 samples of
each experimental version reported zero bytes allocated.

CL-JSON often supplies the optional stream to ENCODE-JSON. Commit
689340ce extends the table lookup to this case. Four fresh pairs
alternated order on CPUs 0 and 1 for CL-JSON and 2 and 3 for YASON.
Times below are medians in seconds. CL-JSON CPU uses process ticks
between GO and BENCH-DONE. YASON uses Lisp TIME.

| Workload | a7559a68 elapsed | 689340ce elapsed | a7559a68 CPU | 689340ce CPU |
| --- | ---: | ---: | ---: | ---: |
| CL-JSON | 14.218 | 13.570 | 13.315 | 12.785 |
| YASON integers and strings | 2.613 | 2.775 | 2.513 | 2.502 |

CL-JSON improved in all four pairs on both measures. YASON allocated
391,447,904 bytes instead of 396,247,824 but lost two elapsed pairs.
The comparison isolates the optional argument change. It does not
remeasure the full branch against the original release or SBCL.

A separate live compiler check added &optional y to CLASSIFY-VALUE
and each of its methods in primitive.lisp and supplied NIL as the
second argument in the loop. With 120,000 calls per sample and four
fresh alternating pairs on CPUs 2 and 3, extending the compiler's
next-method analysis to live methods with extra parameters changed
the medians from 71.00 to 36.20 ms elapsed and from 69.06 to 41.52 ms
CPU. Allocation fell from 24,640,000 to 3,840,000 bytes per sample.
The remaining 32 bytes per call are consistent with the entry point
building the rest list and then prepending the required argument.

### Application checkpoint at ef7f180e

[Elapsed time chart](json-goal.svg) for four fresh processes per
implementation, reversing the order each round on shared Linux x86-64
with concurrent validation jobs. Both EGCL builds used default tiering.
Medians are in seconds. The last column counts elapsed wins against
eeef5066. CL-JSON used CPUs 2 and 3 with process ticks around the
measured region. YASON used Lisp TIME on CPUs 8 and 9 for integers
and strings and CPUs 10 and 11 for decimals.

| Workload | eeef5066 elapsed | ef7f180e elapsed | SBCL 2.6.10 elapsed | eeef5066 CPU | ef7f180e CPU | Wins |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| CL-JSON | 23.9198 | 13.3432 | 1.8840 | 21.540 | 12.760 | 4/4 |
| YASON integers and strings | 10.5902 | 10.0986 | 0.1565 | 5.228 | 4.413 | 2/4 |
| YASON decimals | 6.8040 | 4.1696 | 0.1595 | 3.175 | 1.962 | 4/4 |

CL-JSON elapsed fell 44.2% and CPU fell 40.8%. The elapsed gap to
halving the original time was 1.38 seconds. EGCL still took 7.1 times
as long as SBCL. Shared host load affected elapsed time substantially.
The four original CL-JSON times ranged from 22.68 to 30.17 seconds.

### Passing the optional argument directly

In bfeda7a6 the x86-64 T1 entry for CLASSIFY-VALUE in the optional
probe checks for two register arguments before saving a rest list.
The branch at +0x7f now skips the helper for two arguments. Previously
the branch at +0x63 skipped it for at most one. The guarded hit also
avoids prepending the required argument to that list.

```asm
mov [rbp-0x10], rsi
cmp rcx, 2
jbe empty_rest
```

Four alternating pairs on CPUs 4 and 5 reduced allocation from
3,840,000 bytes to zero in all 20 samples of 120,000 calls each.
Median process CPU was essentially flat at 39.03 vs 39.12 ms.
Comparing ef7f180e with bfeda7a6 separately on CPUs 0 and 1,
CL-JSON CPU fell in all four pairs, from a median 12.800 to 12.615
seconds. Median elapsed fell from 13.642 to 13.484 seconds.
On CPUs 6 and 7 YASON integers and strings allocated 385,687,968
bytes instead of 391,447,904 but median elapsed rose from 4.612 to
5.028 seconds. Each version won two elapsed pairs.
