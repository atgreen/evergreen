# Babel collection costs on Linux x86-64

Compiler heaps now collect the old generation according to promotions
since the last full trace. They also track the subset of young keys
with an identity hash. This avoids probing the identity table for
every discarded cell. The [heap notes](../../docs/developer/concurrency.md)
describe the thresholds and relocation rules.

## Attribution

[Collection totals](babel-collections.csv) come from CPU 5 on the
Intel Core Ultra 7 255H. Each instrumented executable built Babel
once then loaded its 51 FASLs in three fresh processes. Values below
are cumulative collector times for the build or medians of load runs.
They exclude entry into the slow poll, external root enumeration and
the final uncollected allocations. Instrumentation and concurrent
activity on other CPUs affect wall times.

| Observation | Previous | Sparse hashes | Both changes |
|---|---:|---:|---:|
| Full traces in build | 40 | 40 | 6 |
| Time in build full traces | 12.89 s | 12.10 s | 1.81 s |
| Total GC in build | 18.54 s | 15.63 s | 5.83 s |
| Full traces per cached load | 5 | 5 | 1 |
| Total GC per cached load | 882 ms | 615 ms | 457 ms |
| Cons hash cleanup and relocation phase per load | 187 ms | 0.8 ms | 0.8 ms |

Previously some hash work was charged to tracing and object cleanup.
The new hash phase includes both cons and variable object keys.
Collector p95 fell from 397 to 60 ms in the build. The longest
collection still took 597 ms. Quantiles use nearest ranks. The
allocation columns sum newly allocated bytes since the previous
collection, excluding survivor copies and bookkeeping. The copied
and promoted columns count cons cells.

## Memory tradeoff

A separate CPU 4 run with GNU time around each executable measured
peak resident memory in KiB. The empty-cache build rose from 635104 to
717556 KiB (13%). Two cached processes went from 161028 and 159688
to 167128 and 167188 KiB. Waiting longer between sweeps allows dead
old objects to remain resident. The 128 MiB promotion ceiling limits
when the next trace is requested. It does not bound total memory.

## Reproduction

Use the [Babel setup](babel.md) with release builds and the same
pinned sources. Apply instrumentation only in a disposable archive.
Use this revision's probe scripts for both revisions. Omit both
`--allocations` arguments for the collection timing experiment.

```sh
lab=$(mktemp -d "$PWD/build/gc.XXXXXXXX")
git archive HEAD | tar -x -C "$lab"
python3 bench/fasl/instrument.py "$lab" --collections --allocations
(cd "$lab" && compiler/bootstrap/build-asdf-repl.sh)
taskset -c 5 python3 bench/fasl/profile.py "$lab" --babel \
  --collections "$lab/gc.csv" --allocations "$lab/cons.csv" >"$lab/phases.csv"
python3 bench/fasl/collections_report.py both="$lab/gc.csv"
```

## Paired timings

Each comparison starts from the same compact metadata binary built
from 76d54de. Use [the paired protocol](babel.md#compact-metadata).
Measurements ran on Linux 7.3.4-200.fc44.x86_64 with the performance
governor. Concurrent tests on separate cores affected absolute times.
Compare within each pair. These runs have no hardware counters and
do not establish SBCL parity.

The [hash-only comparison](babel-hash-pairs.csv) on CPU 3 changed
median cached load from 2865 to 2599 ms. The median paired ratio
was 0.8987 with a 95% bootstrap interval of [0.8954, 0.9134].

The [allocation probe](babel-allocation.csv) counts fresh cons cells
when the mutator publishes the allocation frontier and charges their
bytes to the innermost active Lisp marker. It also includes the final
allocation interval before shutdown. Of 326,698,832 bytes in a cached
process, 245,927,120 (75%) were allocated during metadata decoding.
The T1 emitter accounted for 393,923,152 bytes during the build.
These are allocation volumes, independent of survival.

Release binary SHA-256 values in order of previous, sparse and both

```
0da84dd940002288a2d26358a7b05807059c5f8a2915e541c218ae294d23701c
eab91c37405a3be2b99aeff57226a5f283c86ec3d5b852ca3003463d0935bcee
ec64d69195972238e5ec357272c3616e7a12007a48ac95c7b6f2842df6e8573f
```

The [combined comparison](babel-gc-pairs.csv) on CPU 6 reduced
median load from 3441 to 2821 ms. Median paired ratio was 0.8116
[0.8094, 0.8377] over 21 pairs. Including first use gave 0.8119
[0.8098, 0.8381]. The two setup builds took 59.83 and 40.71 s.
These are single observations, including all dependency loads.

After the concurrent tests finished, a separate [CPU 3 check](babel-gc.csv)
with `babel.py` measured 25.47 s for one empty-cache build and a median
1.975 s for five fresh cached loads (1.956–2.019 s). Use the randomized
pairs above for estimating the effect of the changes.

## Direct arithmetic in result position

Taking the address of CL:+ or CL:- installs a callable adapter with a
rest argument. Once its slot existed, a later direct call in return
or saved-values position used that adapter. In primary-value position
the same source lowered to Core arithmetic. The front end now uses
the arithmetic path in all three contexts, preserving explicit
NOTINLINE calls and function designators.

This also explains why a probe around the decoder's UINT body changed
allocation. Wrapping its final sum in PROG1 moved that sum into primary
value position. As a control, replacing the four-way sum with nested
binary sums on the previous compiler saved exactly 94,702,048 bytes
over 2,959,439 reads. The outer sum still called the adapter but built
two fewer 16-byte conses per read. The shipped decoder source is
unchanged.

With the original 4 MiB cons semispace, compare the [previous probe](babel-allocation.csv)
and [updated probe](babel-arithmetic-allocation.csv). Each measures the
whole process, including the UTF-8 checks. All three cached trials
agreed on the following counts.

| Cached load | 1cb71f3 | Direct arithmetic |
|---|---:|---:|
| Decoder cons bytes | 245,927,120 | 52,037,136 |
| Total cons bytes | 326,698,832 | 126,175,808 |
| Collections | 82 | 34 |

[Uninstrumented paired runs](babel-arithmetic-pairs.csv) used the
[paired protocol](babel.md#compact-metadata) on CPU 3 against 1cb71f3.
Other cores ran validation and the nursery experiment concurrently.
Across 21 pairs the median cached request fell from 2167.808 to
1965.550 ms. The median paired ratio was 0.9075 with a bootstrap
95% interval of [0.8924, 0.9123]. Including first use gave 0.9076
[0.8929, 0.9122]. Setup builds took 27.37 and 26.44 s, one sample
each. The earlier idle 1975 ms observation is a different run.

### Nursery sensitivity

With direct arithmetic enabled, vary the minimum cons semispace in
ConsSpace::compiler in a disposable build. Leave the separate object
threshold at 8 MiB. Run the allocation and collection probes above
on CPU 5 with each size. The experiment selected the minimum through
a temporary environment override in the instrumented executable.
[Collector samples](babel-nursery.csv) and [whole-process times](babel-nursery-wall.csv)
include one build and three cached loads per size, in ascending size
order. These exploratory measurements overlap other work on separate
CPUs. Cached times are medians.

| Cons semispace | Cached collections | Cached GC | Cached process | Build GC p95 |
|---|---:|---:|---:|---:|
| 4 MiB | 34 | 362 ms | 2095 ms | 60 ms |
| 32 MiB | 10 | 229 ms | 2040 ms | 122 ms |
| 64 MiB | 9 | 211 ms | 2095 ms | 118 ms |

Keep the default for now. Larger semispaces reduced collector time
but increased build pause times. The three samples per size give
little evidence of an end-to-end win.

## Remembering survivor edges during forwarding

When a fresh object moves, every reference to its original address
must keep the destination card marked if the owner is old. The next
minor collection promotes that object. The collector can therefore use
the source generation on both first visits and forwarding hits. This
avoids looking up the destination of each scanned old slot.

On Linux x86-64 CPU 3, [21 cached Babel pairs](babel-forward-pairs.csv)
against a8cf06d gave medians of 720 and 711 ms. The median paired ratio
was 0.9917 with a 95% bootstrap interval of 0.9786–0.9981. Including
the UTF-8 check gave 725 and 715 ms. Other tests ran concurrently.

The [CPU 5 probe](babel-forward-collections.csv) used both allocation
and collection instrumentation. Median GC time across three cached
processes fell from 180 to 170 ms. Each collected 11 times. Median
worklist tracing fell from 134 to 125 ms. The single cold build in
each probe collected 163 times and spent 3.28 and 2.94 s in GC.
These phase comparisons are unpaired.

## Mixing aligned object addresses

Variable-size allocation, slot writes and collection all look up
objects by tagged address. The fresh, survivor, old and forwarding
maps now mix a single machine word with the SplitMix64 finalizer.
The change is confined to addresses assigned by the runtime. The
distribution test checks the low eight and high seven bits for
allocations spaced 16, 64 and 4096 bytes apart.

Against 2ffa91c, [21 cached Babel pairs](babel-address-pairs.csv)
on Linux x86-64 CPU 3 gave medians of 723 and 629 ms. The median
paired ratio was 0.8846 with a 95% interval of 0.8701–0.8915. First
use including the UTF-8 check fell from 728 to 633 ms. Both caches
contained 15,045,781 bytes. All samples are included, including a
slow first pair during concurrent testing.

In the [CPU 5 collection probe](babel-address-collections.csv) with
allocation instrumentation enabled, median cached collector time
fell from 170 to 114 ms across three processes. Each collected 11
times and promoted 72,698 cons cells. Worklist tracing fell from
125 to 78 ms. The two single clean builds collected 163 times each,
including five major collections. GC took 2.94 and 2.07 seconds.
These unpaired probes use elapsed time and include other activity
on the machine. See also the [exclusive timings](babel-address-phases.csv).

## Tracing slot buffers by card

The collector computes the layout bounds once, skips fixnums and marks
each old card at most once per scan. The worklist holds the copied
buffer until scanning finishes. The destination map receives it once.
This enlarges worklist entries, so initial capacity is limited to the
smaller of root count and allocated cons count. A broad object graph
can still grow the worklist beyond that estimate.

Each Linux x86-64 CPU 3 comparison below used 21 randomized pairs of
fresh processes with the pinned Babel sources. Ratios summarize
within-pair times. Intervals are 95% bootstrap intervals for the median.

| Change | Cached ASDF medians, ms | Paired ratio | Interval |
|---|---:|---:|---:|
| [Cards vs 75661ab](babel-scan-cards.csv) | 484.5 → 472.5 | 0.9947 | 0.9786–0.9998 |
| [Worklist vs cards](babel-scan-worklist.csv) | 499.5 → 496.8 | 0.9913 | 0.9760–1.0183 |
| [Both vs 75661ab](babel-scan-pairs.csv) | 489.4 → 470.8 | 0.9646 | 0.9567–0.9718 |

Including the first UTF-8 round trip in the combined comparison gave
493.4 and 474.8 ms, ratio 0.9647 (0.9571–0.9722). Other tests ran
concurrently during the individual comparisons. The worklist result
alone is inconclusive. Use the direct comparison for the combined
effect. All three builds matched all 51 FASLs after excluding the
build fingerprint in a separate CPU 6 run.

[Collector samples](babel-scan-collections.csv) use the CPU 5 protocol
above with allocation instrumentation. The cached columns give medians
over three processes. Each collected eight times, promoted 72,075 cons
cells and required no full trace. Clean columns are single observations.

| Version | Cached trace | Cached GC | Clean GC | Clean pause p95 |
|---|---:|---:|---:|---:|
| 75661ab | 68.2 ms | 99.6 ms | 2.13 s | 33.8 ms |
| Cards | 48.9 ms | 77.0 ms | 1.68 s | 26.3 ms |
| Both | 44.7 ms | 72.1 ms | 1.71 s | 24.9 ms |

The first combined probe used a three-character longer executable
path and allocated six more cons cells in the other phase. Repeating
with the same binary at a matched path length restored identical
allocation counts. Both runs are included. These unpaired profiles
do not establish a compilation speedup.

GNU time on CPU 6 measured peak RSS in KiB for one clean process
followed by three cached ones per binary, in the order shown.

| Version | Clean | Cached |
|---|---:|---|
| 75661ab | 480704 | 133984, 135764, 134240 |
| Cards | 476964 | 133436, 134384, 134960 |
| Both | 477816 | 133836, 133692, 133716 |

## Forwarding in the evacuated block

Compare 6ac7b81 with forwarding in the first two words of each
evacuated headered object on Linux x86-64. Conses retain their side
array. Every live source stays allocated until the last hash update.
The collector uses the same generation and promotion policy.

Use loader_pair.py --babel on CPU 3 with the original pinned ports.
Each cached process reuses all 51 files with unchanged timestamps and
checks both UTF-8 directions. The two initial comparisons include
parity. For a longer independent run change only range(22) to range(64)
in a disposable copy of loader_pair.py. Sample zero builds the caches.
Use loader_report.py for paired median ratios and 95% bootstrap intervals.

| Cached Babel | Before, ms | After, ms | Ratio and interval |
|---|---:|---:|---:|
| [21 pairs](babel-gcblock-pairs.csv) | 353.52 | 345.44 | 0.9863 (0.9706–1.0095) |
| [21 more pairs](babel-gcblock-repeat.csv) | 350.76 | 341.36 | 0.9934 (0.9682–1.0035) |
| [63 pairs](babel-gcblock-long.csv) | 326.72 | 321.35 | 0.9856 (0.9768–0.9882) |
| 63 pairs through first use | 329.39 | 324.02 | 0.9859 (0.9768–0.9887) |

[Five pairs](babel-gcblock-rss.csv) on CPU 4 using babel_rss.py
gave cached peak RSS medians of 129,140 and 125,524 KiB. Clean peak
RSS fell from 261,316 to 259,688 KiB. Clean compile and load took
8.68 and 8.57 s, paired ratio 0.992 (range 0.968–1.020). The clean
timings are inconclusive. Other builds and tests ran on separate CPUs.

Use instrument.py --request --collections --load-only in isolated
archives on CPU 5, then profile.py --babel --request --collections
and collections_report.py. The [before](babel-gcblock-before.csv)
and [after](babel-gcblock-after.csv) processes each collected six
times on a cache hit, all minor. Median total collector time across
three processes fell from 75.29 to 63.91 ms and worklist tracing
from 49.87 to 39.74 ms. These include the first-use collection.
Within LOAD-SYSTEM alone the [baseline](babel-gcblock-before-time.csv)
and [revised](babel-gcblock-after-time.csv) phase timers recorded
five collections taking 51.04 and 43.00 ms at the median. Single
clean processes collected 120 times including one major, taking
952 and 910 ms in total. These separate diagnostic runs explain
where time goes. Use paired release results for the overall effect.

In a [separate CPU 3 comparison](babel-gcblock-cpu3.csv), babel.py
gave cached medians of 319.29 ms for EGCL and 148.75 ms for SBCL
over five processes each. Through first use the medians were 321.97
and 149.54 ms. Single clean requests took 8.05 and 1.47 seconds.

## Releasing fresh objects in allocation order

Compare 5a2c98f with a dense vector of fresh object owners on Linux
x86-64. The address map now stores a vector index. Moving a descriptor
during vector growth leaves the underlying allocation at its original
address. A minor collection clears the index and drops the owners in
allocation order once all forwarding and hash updates have finished.
This still allocates one backing buffer per object. Survivors, promoted
objects, mapped storage and conses retain their existing representations.

Use this revision's instrument.py --request --collections --census in
disposable copies of each source tree. Run profile.py on CPU 6 with
--babel --request --collections and --census. In collections_report.py
the fresh and survivor durations are components of finish_ns. The
remaining finish time includes census instrumentation. Counts refer
to source objects released, including objects copied or promoted.
The collector timer excludes external root enumeration. Sum phases
per process before taking medians for the three cached requests. Clean
columns come from a single process per version.

| Metric | [Before](babel-dense-before-gc.csv) | [After](babel-dense-after-gc.csv) |
|---|---:|---:|
| Cached collections, all minor | 5 | 5 |
| Cached fresh objects | 251,814 | 251,814 |
| Release fresh objects, ms | 18.31 | 5.82 |
| Replace survivors, ms | 1.07 | 1.10 |
| All cleanup, ms | 20.37 | 8.09 |
| Worklist tracing, ms | 14.60 | 17.24 |
| Total collector, ms | 38.84 | 30.60 |
| Clean collections including one major | 119 | 119 |
| Clean fresh objects | 4,003,090 | 4,003,090 |
| Clean fresh release, ms | 361.48 | 125.38 |
| Clean trace, ms | 334.38 | 366.36 |
| Clean pause p95, ms | 19.43 | 15.93 |
| Longest clean pause, ms | 99.16 | 106.68 |

The [before](babel-dense-before-time.csv) and [after](babel-dense-after-time.csv)
request timers recorded 39.96 and 31.78 ms of cached GC, and 1013
and 843 ms of clean GC. The new index adds an indirection. Tracing
was slower in these samples. Other phases also varied, including
clean T1 emission (3746 and 3987 ms), form processing (1364 and
1483 ms), encoding (567 and 611 ms) and output (34 and 35 ms).
Use uninstrumented pairs for end-to-end comparisons.

Run loader_pair.py --babel on CPU 3 and loader_report.py as above.
The first two runs overlapped build and test jobs on other CPUs.
Use --pairs 63 for the longer run after those jobs complete. Sample
zero creates separate caches from the original pinned ports. Every
cached process checks unchanged timestamps for all 51 files and
both UTF-8 conversions. Intervals are bootstrap 95% intervals for
the paired median ratio.

| Cached Babel | Before, ms | After, ms | Ratio and interval |
|---|---:|---:|---:|
| [21 pairs](babel-dense-pairs.csv) | 309.98 | 306.82 | 0.9837 (0.9554–1.0035) |
| [21 more pairs](babel-dense-repeat.csv) | 302.23 | 299.51 | 0.9822 (0.9628–1.0027) |
| [63 pairs](babel-dense-long.csv) | 291.08 | 286.50 | 0.9851 (0.9708–0.9882) |
| 63 pairs through first use | 293.56 | 288.96 | 0.9848 (0.9704–0.9886) |

The two shorter runs include parity. The longer run shows a small
improvement. Retain all observations, including a 779 ms candidate
load in pair 48 and a 753 ms baseline load in pair 49.

[Five pairs](babel-dense-rss.csv) with babel_rss.py on CPU 4 gave
clean request medians of 7.80 and 7.59 seconds, paired ratio 0.9736
(range 0.9568–0.9907). Cached peak RSS medians were 119,156 and
118,724 KiB. Clean peaks were 252,188 and 252,456 KiB. With the
mapping order fixed as described in babel.md, [build_pair.py](babel-dense-clean.csv)
matched all 51 files after compiler fingerprint normalization.

In a [separate CPU 3 comparison](babel-dense-cpu3.csv) using babel.py,
cached medians were 291.90 ms for EGCL and 152.62 ms for SBCL. Single
clean requests including dependencies took 7.57 and 1.54 seconds.

## Address lookup for assigned identity hashes

Compare 27b22657d and the same runtime using the collector's address
map for the weak identity table. The address mixer selects where to
look for a stored identity. It does not change the serial that supplies
the Lisp hash. The two compiler cores contained byte-identical tables
of 12,803 encoded object and hash pairs. The build fingerprints and
checksums differ.

[Lookup samples](identity-lookup.csv) use the same
`identity_lookup_after_promotion` test source linked against each
release library. Run it with
`cargo test --release --test heap identity_lookup_after_promotion -- --ignored --nocapture`.
On Linux x86-64 CPU 3, run 21 pairs in fresh processes, ordering each
with Python Random(690) sampling before and after without replacement.
After assigning hashes and checking them again after two collections,
each run performs 4,194,304 lookups per size. The timer includes
ConsSpace's public key validation and the sum used to check results.
Intervals use the loader report's 10,000 paired bootstrap resamples.

| Promoted cons keys | Before ns/lookup | After ns/lookup | Median after/before (95% interval) |
|---:|---:|---:|---:|
| 1,024 | 12.08 | 5.67 | 0.4693 (0.4648–0.4739) |
| 65,536 | 17.19 | 10.01 | 0.5819 (0.5713–0.5843) |

[Seven paired Babel builds](babel-identity-build.csv) followed the
same CPU and ordering procedure with a fresh home per binary per
block. Median clean build and load time was 5,939 versus 5,885 ms,
paired ratio 0.9751 (0.9436–1.0557). A separate
[21-pair cached run](babel-identity-cached.csv) with
`loader_pair.py --babel` gave a load ratio of 0.9937
(0.8746–1.0111) and 0.9944 (0.8757–1.0114) with the UTF-8 check.
Each cache kept all 51 FASLs unchanged. Neither comparison
establishes an end-to-end timing change.

Four more pairs alternated order on CPU 3 using the empty-cache
procedure in `request_samples.py`. Count samples from user cycles
in `ConsSpace::ensure_hash` during LOAD-SYSTEM, including both
new assignments and repeat lookups. Its aggregate count fell from
5,041 to 4,502 (10.7%). All user samples fell from 188,638 to 186,247.
This measures where cycles were spent, independently of wall time.

| Pair | First | Total before | Total after | Helper before | Helper after |
|---|---|---:|---:|---:|---:|
| 1 | Before | 47,902 | 46,222 | 1,321 | 1,064 |
| 2 | After | 46,756 | 46,606 | 1,266 | 1,122 |
| 3 | Before | 47,305 | 46,376 | 1,248 | 1,130 |
| 4 | After | 46,675 | 47,043 | 1,206 | 1,186 |

## Scheduling a full trace after promotion

A diagnostic clean Babel load [before](gc-before-validation.csv) and
[after](gc-after-validation.csv) the macro validator change in 32f9eee9f
explains the extra collection. Linux x86-64, CPU 3, original ports,
fresh homes. The temporary probe recorded the cons frontier, survivor
count, fresh variable-sized bytes, cumulative promotions and major
request on entry to ConsSpace::collect. Times in ns split sweeping,
setup and roots, cards, evacuation, hash relocation and cleanup.
Instrumentation can change allocation and timing.

Before the change, 40 cons and 10 object nursery fills triggered
collections. Afterwards, 41 cons and nine object fills did so. The
last minor crossed the 32 MiB promotion threshold. A further poll
saw 34,358,432 promoted bytes, zero new object bytes and a cons
frontier equal to the 38,544 survivors. It swept for 39 ms and
promoted all 38,544 conses without any intervening allocation.

The compiler now checks that budget at the next collection. This
can retain dead old objects longer if allocation stops. Explicit
requests, capacity preflight and noncompiler heaps are unchanged.

[Seven randomized pairs](promotion-debt.csv) per case used
promotion_debt.py BEFORE SCHEDULE on CPU 5. BEFORE is 32f9eee9f.
SCHEDULE changes only when the compiler requests a sweep. Each
process used a fresh cache, checked all 51 files and verified UTF-8.
The second case keeps recording through a million additional cons
allocations so the postponed sweep is included. The movement count
sums gc-moved event values, including objects moved more than once.

| Workload | Collections | Object moves | Median GC ms | Median longest pause ms |
|---|---:|---:|---:|---:|
| Babel before | 51 | 1,236,971 | 322.0 | 46.7 |
| Babel scheduled | 50 | 1,197,413 | 267.7 | 14.5 |
| Continued before | 55 | 1,291,549 | 334.3 | 45.8 |
| Continued scheduled | 54 | 1,241,801 | 337.4 | 54.0 |

For Babel alone the paired GC time ratio was 0.865 (0.651–0.904).
Including later allocation it was 1.017 (0.939–1.071). One traversal
is avoided, but the full trace still costs time. [11 unrecorded
triples](babel-promotion-debt.csv) using babel_compare.py BEFORE
SCHEDULE on CPU 3 gave a clean request ratio of 0.923 (0.868–0.998)
and cached ratio of 0.712 (0.635–1.095). Runs overlapped builds and
other benchmarks. Ratios are medians of after/before pairs with 95%
percentile intervals from 10,000 bootstrap resamples, seed 2026.

## Address hashing during a full trace

The mark set contains only tagged addresses resolved by the heap.
It can use the same address mixer as the collector's other maps.
The keys and equality remain unchanged. User hash tables and the
identity hashes observed by Lisp are independent of the mark set.

[Full trace benchmark](mark.rs) compares the scheduling change alone
with scheduling and the address mixer. Build both releases with make.
Compile the same driver against each release from its checkout, using
the release rlib in the dependency directory D.

```sh
D=target/release/deps
rustc --edition=2024 -O -L dependency="$D" \
  --extern egcl_runtime="$(ls "$D"/libegcl_runtime-*.rlib)" \
  bench/fasl/mark.rs -o build/mark
```

With Python Random(2026), sample the two executables without
replacement for each of [15 pairs](mark.csv) on CPU 3. The graph
contains a rooted vector and 65,536 instances that each point back
to it. After promotion and a warm full collection, each run reports
mean ns over ten full collections and verifies every back edge.
Median time fell from 5.56 to 3.77 ms, paired ratio 0.686
(0.681–0.698). This isolates a densely connected graph.

[Incremental Babel test](mark-incremental.csv) used promotion_debt.py
SCHEDULE COMBINED --pairs 9 on CPU 5 with concurrent builds. With
continued allocation, the paired longest pause ratio was 0.912
(0.638–1.324), total GC ratio 1.033 (0.999–1.074) and elapsed
ratio 1.091 (1.012–1.158). The elapsed slowdown exceeded the
observed GC change.

An [independent repeat](mark-repeat.csv) used the same trial function
with continued allocation only, 15 pairs on CPU 5, Random(713) and
no concurrent builds or tests from this experiment. SCHEDULE was
rebuilt in a separate directory and COMBINED in the working tree.
Object move totals varied slightly across builds. The paired longest
pause ratio was 0.907 (0.663–0.937), total GC 0.987 (0.922–1.032)
and elapsed 0.983 (0.877–1.084). The earlier elapsed slowdown did
not reproduce. The variation cautions against claiming an overall
speedup from GC time alone.

[Both changes against 32f9eee9f](mark-continued.csv) used nine pairs
on CPU 5, with other builds and tests running. Median longest pause
during Babel fell from 58.8 to 14.4 ms. With continued allocation it
fell from 47.4 to 39.3 ms, paired ratio 0.828 (0.551–0.860). Total
GC time in that longer case was 329 versus 315 ms, ratio 0.957
(0.831–1.024). Collection counts were 55 versus 54.

[Unrecorded Babel](babel-mark.csv) used babel_compare.py BEFORE COMBINED
on CPU 3, again with concurrent activity. The 11 triples gave medians
of 3459, 3415 and 2300 ms for a clean request on BEFORE, COMBINED and
SBCL respectively. Cached medians were 298, 306 and 179 ms. Both
paired intervals include 1, clean 0.938 (0.907–1.013) and cached
0.946 (0.803–1.261). The interval method is unchanged.
