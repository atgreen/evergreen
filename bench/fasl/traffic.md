# Where automatic T2 runs

Use a Linux x86-64 host with precise retired instruction sampling, perf,
GNU objdump and the pinned Babel ports from tests/asdf/README.md.
Select cores and an event for the same PMU. On this hybrid host cores
3 and 4 belong to cpu_core. On a single PMU try the default instructions:upp.

```sh
python3 bench/fasl/test_traffic.py
compiler/bootstrap/build-cold.sh --bundle --profile --preload tests/asdf/loop-worker.lisp
for period in 200003 199999 201007; do
  taskset -c 3,4 python3 bench/fasl/traffic.py target/release/egcl \
    --adaptive --event cpu_core/instructions/upp --period "$period" >"build/traffic-$period.csv"
done
```

Each phase starts a fresh process with an empty PATH. Cold builds Babel,
warm reuses the same 51 FASLs and checks sizes and timestamps. Both
verify a UTF-8 round trip outside the sample window. Compiler runs four
COMPILE-FILE calls on compiler/assign.lisp using the resident compiler.
Only the requesting thread is measured, from ASDF readiness through the
reply. This excludes background compilation, startup and shutdown.

Each CSV row counts sampled instruction addresses for a tier-qualified
symbol, combining bodies with the same name. Unmapped includes runtime
and any code outside jitdump. Overlapping or reused ranges with different
code or names invalidate the run. Ordering of perf events is immaterial.
Undecoded counts mapped samples off decoded instruction boundaries.
Stack columns count explicit MOV-family transfers through RBP or RSP
with a simple displacement. They include argument and GC traffic and
exclude implicit accesses like PUSH and RET. Register moves include
extensions. These are instruction shares. They cannot establish elapsed
time, exact spill counts or how much faster promotion would be.

## Adaptive baseline at e38621df1

Medians of the three runs above. Named means T1 plus T2. All mapped
samples decoded. T2 shares include executed T2 bodies regardless of
when they were installed.

| Request | All samples | Named samples | T2 / all | T2 / named | Stack moves / named |
| --- | ---: | ---: | ---: | ---: | ---: |
| Cold Babel | 254174 | 164803 | 5.35% | 8.24% | 30.65% |
| Cached Babel | 21877 | 13969 | 1.67% | 2.61% | 30.01% |
| Resident compiler | 81182 | 54493 | 5.41% | 8.07% | 31.07% |

T1 EGCL-HASH::%FIND-ENTRY accounted for about 42% stack moves within
its own samples in both cold Babel and the resident compiler. Inspect
its promotion decisions and generated calls before tuning the allocator.

## Reading a hash table without computing deletion state (eg2-vmxp)

The fixed-arity %GETHASH-UNLOCKED can promote automatically. Strong
reads return the value and presence while the search still has the
page and offset. Only updates, removal and weak reads need %FIND-ENTRY.
The shared bucket walk expands during bootstrap.

Build both revisions with the profiled bundle command above. BEFORE
is 7a2d104d3. Use two performance cores and a private image per build.

```sh
taskset -c 1,2 python3 bench/fasl/hash_lookup.py --adaptive --pairs 9 BEFORE AFTER
taskset -c 1,2 python3 bench/fasl/hash_lookup.py --adaptive --pairs 3 sbcl AFTER
```

Each process fills an EQL table with 4096 fixnum keys, then warms up
with 30 batches of 1,048,576 hits. Check the EGCL perf map for T2
installation of the caller and a probe before timing. Each row reports
the median of five checked batches per case, alternating which case
runs first across pairs. The function requests speed 3 and safety 1
with no type declarations. The time includes the Lisp loop and REPL
request. Warmup and process startup are excluded.

| Request | Before (ms) | After (ms) | Median paired ratio | 95% bootstrap interval |
| --- | ---: | ---: | ---: | ---: |
| Hits | 39.84 | 36.18 | 0.909 | 0.894–0.924 |
| Misses | 38.69 | 38.08 | 0.977 | 0.958–1.006 |

The [nine pairs](hash-adaptive.csv) include a slow outlier. Resample
paired ratios 10,000 times with replacement (Python Random seed 178),
taking percentiles of the medians. The miss result is inconclusive.
In a [separate comparison](hash-adaptive-sbcl.csv) SBCL 2.6.10-1.fc44
took 5.70 ms for hits and 6.28 ms for misses against 36.43 and 38.01 ms
for EGCL. These results cover dense fixnums on Linux x86-64 only.

## Inlining linked structure readers (eg2-hv72)

Use the same commands as above with 11 EGCL pairs and three SBCL
pairs. Both EGCL builds included the same loop-worker fixtures. The
baseline compiler is b9c880a95. The test checks the caller and probe
tiers before timing. It includes all samples, including a slow first
run after the change.

| Request | Before (ms) | After (ms) | Median paired ratio | 95% bootstrap interval |
| --- | ---: | ---: | ---: | ---: |
| Hits | 36.22 | 33.38 | 0.931 | 0.920–0.953 |
| Misses | 38.12 | 35.05 | 0.924 | 0.907–0.941 |

The [EGCL pairs](hash-readers.csv) measure the same 1,048,576 lookups
per batch. In a [separate comparison](hash-readers-sbcl.csv) optimized
SBCL 2.6.10-1.fc44 took 5.74 and 6.22 ms versus EGCL at 33.75 and
35.89 ms. The [generated reader guard](../../docs/developer/tiering.md#guarded-structure-reads-in-linked-x86-64-t2-eg2-hv72)
still uses the call site's normal register assignment and argument
moves. A small four-pair Babel check gave mixed results, with paired
median ratios of 0.962 cold and 1.036 cached. Both builds passed the
UTF-8 and unchanged-cache checks.

### Dense-frame primary results (eg2-y9nd)

With the same profiled loop-worker fixture on Linux x86-64, objdump of
automatically promoted %GETHASH-UNLOCKED shows seven store/reload pairs
replaced by register moves. Code size fell from 2,790 to 2,719 bytes and
static RBP-relative memory references fell from 180 to 166. The 79
initialized local slots still dominate the prologue. A separate perf
sample did not establish a reduction in dynamic stack traffic.

Run `taskset -c 4 python3 bench/fasl/hash_lookup.py BEFORE AFTER --adaptive --pairs 13`
with a44b51830 as BEFORE. The [paired results](hash-results.csv) include
every run. Each process reports the median of five warmed batches of
1,048,576 lookups. Intervals use 10,000 bootstrap resamples of the
paired ratios (seed 12345).

| Request | Before (ms) | After (ms) | Median paired ratio | 95% interval |
| --- | ---: | ---: | ---: | ---: |
| Hits | 33.55 | 33.19 | 0.991 | 0.968–1.003 |
| Misses | 35.23 | 35.03 | 0.986 | 0.965–0.995 |

The hit interval spans parity. The miss difference is small relative to
known placement effects. In [five separate pairs](hash-results-sbcl.csv)
with SBCL as BEFORE and the same speed 3, safety 1 kernel, SBCL took
5.57 and 6.13 ms against EGCL's 33.15 and 34.93 ms.

### Wide maps for calls and loop polls (eg2-nrit)

The automatic T2 %GETHASH-UNLOCKED frame has 82 words. Its highest
live home across a call is 53. The bucket loop also has a poll, and
the weak path receives a packet of values. Describing both the active
poll and the suspended calls lets the collector skip unused slots.
The prologue loses 40 clearing stores for 79 locals. The full body
shrinks from 2,719 to 2,441 bytes. A single perf sample run per build
over 16,777,216 hits (period 50,021 retired instructions, CPU 4) found
36,150 then 22,856 samples on frame accesses in this function. These
are sampled IPs, not exact operation counts.

Repeat the dense-frame experiment above with 2b58015c5 as BEFORE,
the same loop-worker preload in both binaries, and adaptive promotion.
[Thirteen fresh pairs](hash-loop-maps.csv) gave these results per
1,048,576 lookups. Intervals bootstrap the paired ratios as above.

| Request | Before (ms) | After (ms) | Median paired ratio | 95% interval |
| --- | ---: | ---: | ---: | ---: |
| Hits | 32.81 | 28.56 | 0.869 | 0.858–0.876 |
| Misses | 34.94 | 30.81 | 0.883 | 0.874–0.886 |

A separate run before finalizing loader validation gave ratios of
0.893 and 0.909. [Five pairs with optimized SBCL](hash-loop-maps-sbcl.csv)
used the same command with `sbcl` as BEFORE and `--pairs 5`. SBCL
2.6.10-1.fc44 took 5.57 and 6.08 ms versus EGCL's 28.77 and 31.01 ms.
This workload measures dense fixnum keys. Weak and synchronized tables
were checked separately for correctness.

### Optional entry promotion (eg2-dq08c)

Use the same adaptive command, CPU, 13 pairs and estimator as the
wide-map comparison. Both bundles preload the same loop-worker
fixtures, with 1f8bdbdb8 as BEFORE. The saved %GETHASH wrapper takes
two required arguments and an optional default. A separate jitdump
showed its T2 entry checking counts 2 and 3, saving the raw count
and guarding the original %TABLE-SYNCHRONIZED reader before loading
the field. The timing harness verifies promotion of the caller and
bucket probe. It does not require a particular wrapper tier.

| Request | Before (ms) | After (ms) | Median paired ratio | 95% interval |
| --- | ---: | ---: | ---: | ---: |
| Hits | 28.67 | 27.96 | 0.972 | 0.967–0.987 |
| Misses | 31.04 | 30.46 | 0.989 | 0.974–0.998 |

These [paired differences](hash-optional.csv) are small enough for
code placement to matter. [Five pairs with speed 3 SBCL](hash-optional-sbcl.csv)
gave medians of 5.56 and 6.18 ms for SBCL and 28.06 and 30.89 ms
for EGCL. Separate checks exercised weak and synchronized tables
with both the wrapper and bucket probe installed in T2.

### Optional and forwarding root maps (eg2-btnpr)

Repeat the adaptive comparison above against 66a8ad361 with identical
loop-worker preloads. Separate jitdumps showed the promoted %GETHASH
wrapper shrinking from 431 to 362 bytes. It skips seven local clears
and selects the optional argument with CMOVA before storing it once.

| Request | Before (ms) | After (ms) | Median paired ratio | 95% interval |
| --- | ---: | ---: | ---: | ---: |
| Hits | 27.83 | 27.41 | 0.984 | 0.978–0.996 |
| Misses | 30.25 | 29.67 | 0.983 | 0.975–0.989 |

[Thirteen fresh pairs](hash-optional-maps.csv) measure the combined
change including any code placement effects. In [five separate pairs
with optimized SBCL](hash-optional-maps-sbcl.csv), SBCL took 5.55 and
6.12 ms per 1,048,576 lookups versus EGCL's 27.16 and 29.38 ms.

### Optional count comparisons (eg2-cr0a1)

Against 3bc279be, the same [13 adaptive pairs](hash-count.csv)
gave hit and miss ratios of 1.002 (0.988–1.011) and 0.991 (0.986–1.007).
Neither interval establishes a speedup. [Five pairs against optimized
SBCL](hash-count-sbcl.csv) gave hit and miss medians of 5.58 and 6.10 ms
for SBCL and 27.39 and 30.09 ms for EGCL. The measured build preceded
the rest-drain recognition fix. The promoted %GETHASH wrapper was
byte-identical after that fix. It shrank from 362 to 334 bytes by
replacing the ordered type-checked comparison and a jump with one
equality branch over the default.

### Native fixnum key hashing (eg2-ckj6f)

Use the same adaptive hash_lookup.py comparison and loop-worker preload,
with 498c4eede as BEFORE. Each row measures 1,048,576 lookups of dense
integer keys, split into hits (0–4095) and misses (4096–8191). Both
versions keep the table in Lisp. T1 and T2 now mix a tagged fixnum with
two shift/XOR/multiply rounds and keep the upper 32 bits of the second
product. Other key types still enter the runtime.

[Thirteen pairs](hash-fixnum.csv) on CPU 4 gave the following medians
and bootstrap intervals for the paired ratios.

| Request | Before (ms) | After (ms) | Median paired ratio | 95% interval |
| --- | ---: | ---: | ---: | ---: |
| Hits | 27.28 | 19.28 | 0.708 | 0.701–0.718 |
| Misses | 30.10 | 19.81 | 0.658 | 0.647–0.664 |

[Five separate pairs with optimized SBCL](hash-fixnum-sbcl.csv)
gave SBCL medians of 5.58 and 6.12 ms versus 19.14 and 19.83 ms for EGCL.

To separate hash choice from helper overhead, [nine earlier pairs
on 707b4902](hash-fixnum-helper.csv) used the same integer mixer on
both sides, first via the Rust helper and then inline. Hit and miss
ratios were 0.925 (0.918–0.953) and 0.886 (0.867–0.899). The helper
control therefore includes the new bucket distribution. The original
and new hashes give nearly identical chain lengths here. Counting
entries in 4,096 buckets using the low 12 bits of each untagged hash,
the sum of n(n+1)/2 over bucket sizes goes from 6,128 to 6,133 hit
visits. Summing bucket sizes for the missing keys gives 4,169 to 4,081
visits. Both have a maximum chain length of six. This comparison says
nothing about speedups for strings or heap objects.

### Live roots across key hashing (eg2-ch6hg)

Repeat the adaptive comparison with 4a19935f as BEFORE. Separate JIT
dumps showed %HASH shrinking from 517 to 481 bytes. Six paired zero
stores and one scalar zero store disappeared. The [first 13 pairs](hash-key-maps.csv)
gave hit and miss ratios of 0.936 and 0.976, with slower control times
than the preceding experiment. For the [second 13 pairs](hash-key-repeat.csv)
add `--require-t2 EGCL-HASH::%HASH --require-t2 EGCL-HASH::%GETHASH`
to check both promotions in every process before timing.

| Request | Before (ms) | After (ms) | Median paired ratio | 95% interval |
| --- | ---: | ---: | ---: | ---: |
| Hits | 19.50 | 18.92 | 0.972 | 0.957–0.991 |
| Misses | 19.75 | 19.92 | 1.009 | 0.985–1.019 |

The repeat favors hits, with no clear difference for misses. Placement
can affect differences of this size. [Five optimized SBCL pairs](hash-key-sbcl.csv)
in the first run gave 5.53 and 6.11 ms for SBCL versus 18.63 and 19.66 ms
for EGCL.

### Register LOGAND (eg2-jbgnk)

Repeat the stricter adaptive comparison against d76e8dda2, requiring
both %HASH and %GETHASH. In the two-operation BIT-AND fixture, the
successful path drops from 18 instructions and six frame accesses to
14 and two. In the promoted %GETHASH-UNLOCKED body the first mask no
longer stores and immediately reloads its result. Including cold paths,
the body grew from 2,441 to 2,465 bytes.

| Request | Before (ms) | After (ms) | Median paired ratio | 95% interval |
| --- | ---: | ---: | ---: | ---: |
| Hits | 18.85 | 17.54 | 0.931 | 0.927–0.939 |
| Misses | 19.75 | 19.56 | 0.986 | 0.979–1.002 |

[Thirteen pairs](hash-logand.csv) favor hits. The interval for misses
includes parity. Code placement can affect the comparison. In [five
pairs against optimized SBCL](hash-logand-sbcl.csv), SBCL took 5.57 and
6.12 ms versus 17.26 and 19.36 ms for EGCL.

## Sharing an entry layout check across structure readers (eg2-7itdn)

Build both sides with the same `tests/asdf/loop-worker.lisp` fixture
and `compiler/bootstrap/build-cold.sh --bundle --profile --preload tests/asdf/loop-worker.lisp`.
The control uses 589e9354c. The linked SUM-ROW adds the two tagged fields
of a READER-RECORD at speed 3, safety 1. For SBCL 2.6.10 use the same
structure, SUM-ROW and policy. Run the following in CL-USER.

```lisp
(defparameter *rec* (loop-worker::make-reader-record :pad 8 :item 9))
(defun sum-many (x n)
  (declare (optimize (speed 3) (safety 1)))
  (let ((sum 0))
    (dotimes (i n sum) (incf sum (loop-worker::sum-row x)))))
(sum-many *rec* 1048576) ; 17825792
```

On Linux x86-64, pinned to CPU 4, repeat the call 40 times before
measuring. Require FUNCTION-TIER 2 for both functions on adaptive EGCL.
Use the median of the last nine of 20 more request round trips per
process. The [13 fresh triples](reader-layouts.csv) record randomized
order with c for control, p for patched and s for SBCL. Keep outliers.
Median times were 2.746, 2.511 and 2.438 ms respectively. Median paired
patched/control was 0.919 (95% bootstrap interval 0.902–0.928) and
patched/SBCL was 1.029 (1.019–1.037). The new SUM-ROW has one layout
comparison instead of two. Its cold recovery increases total code size
from 310 to 337 bytes.

In the [hash comparison](hash-layouts.csv) with the same control revision
and matching fixtures without SUM-ROW, %GETHASH-UNLOCKED had five layout
comparisons before and one after, shrinking from 2465 to 2441 bytes.
Using hash_lookup.py with adaptive promotion and requiring both %HASH
and %GETHASH, hit and miss ratios were 0.995 (0.981–1.006) and 1.000
(0.991–1.013). Neither establishes a lookup speedup.

## Importing linked readers into interactive T2 code (eg2-16eb3)

Repeat the SUM-ROW protocol above against 7a827faf9. This time define
both functions at the REPL before warming up and check both reach T2
before taking samples. Use the fixture's READER-RECORD for EGCL and
an equivalent two-slot DEFSTRUCT for SBCL 2.6.10.

```lisp
(defun dynamic-row (x)
  (declare (optimize (speed 3) (safety 1)))
  (+ (loop-worker::reader-record-pad x)
     (loop-worker::reader-record-item x)))
(defun sum-many (x n)
  (declare (optimize (speed 3) (safety 1)))
  (let ((sum 0))
    (dotimes (i n sum) (incf sum (dynamic-row x)))))
```

[Thirteen randomized triples](imported-readers.csv) gave medians of
3.685 ms before, 2.536 ms after and 2.443 ms on SBCL. Median paired
after/before was 0.681 (95% bootstrap interval 0.678–0.694), after/SBCL
1.039 (1.024–1.046). DYNAMIC-ROW grew from 317 to 475 bytes including
fallbacks. Its fast path checks one layout and two callable identities,
then reads the fields without calling either accessor. The same code
shape is tested for FASL callers. These timings cover REPL callers
accessing an image-defined structure only.

## User-defined structure readers (eg2-5frrr)

Build the two profiled loop-worker bundles as above. With 96edd63b1
as the control, [the driver](dynamic_readers.py) defines the structure
and both functions in CL-USER in each fresh process. Run from the repo
root with two paths to the resulting executables.

```sh
taskset -c 4 python3 bench/fasl/dynamic_readers.py BEFORE AFTER
```

Each process warms up with 40 requests, then runs 20 more and reports
the median of the last nine. Check both EGCL functions are in T2
before and after timing. Check every sum equals 17825792. The caller
and callee use speed 3 and safety 1 on all three implementations.

[Thirteen triples](dynamic-readers.csv) in randomized order (c control,
p patched, s SBCL 2.6.10) gave medians of 4.880, 2.701 and 2.444 ms
per 1048576 calls on Linux x86-64. Median paired patched/control was
0.544 (95% bootstrap interval 0.536–0.566), patched/SBCL 1.106
(1.085–1.128). All samples including scheduling outliers are retained.
These intervals resample ratios within the same builds and do not
account for code placement changes across builds.

DYNAMIC-ROW grew from 317 to 475 bytes with recovery and mapped calls.
The installed hot path compares layout 0x40000000 once, checks each
reader binding separately and loads the two fields at displacements
3 and 11 from the tagged receiver. This measures repeated reads of a
single instance. FASL relocation, new subclasses and redefinition
are separate correctness tests in tests/asdf/loop-worker.py.

## Required receivers with optional arguments (eg2-lhek4)

Run the same REPL-defined pair with an optional bias defaulting to
zero in DYNAMIC-ROW. Check an explicit bias of five once before warmup.
Omit it for the timed loop. Both programs still read both fields and
check the final sum. The control and candidate used 007c12a54 before
the independent heap update in #1303.

```sh
taskset -c 4 python3 bench/fasl/dynamic_readers.py --optional BEFORE AFTER
```

[Thirteen fresh triples](optional-readers.csv) gave medians of 3.296 ms
before, 3.110 ms after and 3.102 ms on SBCL 2.6.10 for 1048576 calls.
Median paired patched/control was 0.943 (95% bootstrap interval
0.918–0.958), patched/SBCL 0.997 (0.984–1.014). The comparison with
SBCL is inconclusive. The new code tests the required receiver once
before any default runs. The optional value itself is never assumed
present. Tests exercise register and stack receivers, explicit NIL
and an omitted default that collects and increments a counter.

JIT disassembly of DYNAMIC-ROW showed two layout comparisons at offsets
0x96 and 0xf7 before, one at 0x5a after. The field loads remain at
displacements 3 and 11. The full function grew from 632 to 695 bytes
including its cold exit.

### Choose the GETHASH lookup function at construction

Each table gains one traced function slot at the end of its layout. Its
test, weakness and synchronization policy do not change. Synchronized
tables still check at lookup time whether other threads are running.
Strong private EQ and EQL tables can use the primitive key hash directly.
Compiler overlays retain the parent's lookup function. Rebuild the image
with its compiler and use the matching FASL cache.

On a Core Ultra 7 255H, Linux x86-64, use the same profiled loop-worker
preload on both builds as above. Run from the repository root.

```sh
taskset -c 4 python3 bench/fasl/hash_lookup.py --adaptive --pairs 13 \
  --dispatch-triples BEFORE AFTER
```

The recorded run in hash-dispatch.csv randomized all three fresh
processes together in each round (seed 690). Each used 43 untimed hit
batches followed by five alternating hit/miss batches of 1,048,576
lookups over 4,096 EQL fixnum keys. The starting side alternated by
round. Require RUN-LOOKUPS and %GETHASH in the T2 map, plus %HASH and
%GETHASH-UNLOCKED before, %GETHASH-SIMPLE after. SBCL 2.6.10 used speed
3 and safety 1. Times are medians of process medians in milliseconds.

| Probe | Before | After | SBCL | Paired after/before (95% interval) |
|---|---:|---:|---:|---:|
| Hit | 17.281 | 14.649 | 5.564 | 0.848 (0.840–0.863) |
| Miss | 19.611 | 18.235 | 6.092 | 0.932 (0.930–0.935) |

Intervals use 10,000 bootstrap resamples of the 13 paired ratios with
seed 12345. An earlier trial checking the table policy on each call
took 19.286/21.865 ms against 17.355/19.652 ms for its control.

The promoted wrapper grew from 334 to 521 bytes. Its guarded slot load
at 0xd6 leads to an indirect tail jump at 0x17b after spilling the
operands around a poll. The new 2,179-byte simple probe replaces the
2,441-byte unlocked probe on this path. Static call sites in those
two probes number 17 and 20 respectively, including cold paths.

In a separate check, nine randomized pairs of standalone bundles loaded
Pure-TLS from /tmp on CPU 4. ASDF reported 219 source-file loads and
zero compilations per process using separate warm caches. Median
LOAD-SYSTEM times were 3.201 and 3.239 s. The paired ratio was 1.006
(0.975–1.037). Profiled bundles gave 1.016 (0.943–1.038). Neither
comparison establishes a change in load time.

### Call through a structure field in the promoted caller

Using the same machine and procedure as hash-dispatch.csv, compare
3d1810e5 with this change. Preload the same loop-worker.lisp fixture
on both sides. The recorded run also required %GETHASH in the control
T2 map. After inlining, the wrapper itself may stay cold.

```sh
taskset -c 4 python3 bench/fasl/hash_lookup.py --adaptive --pairs 13 \
  --with-sbcl --require-t2 EGCL-HASH::%GETHASH-SIMPLE BEFORE AFTER
```

| Probe | Before (ms) | After (ms) | SBCL (ms) | Paired after/before (95% interval) |
|---|---:|---:|---:|---:|
| Hit | 14.736 | 13.914 | 5.558 | 0.933 (0.927–0.948) |
| Miss | 18.577 | 17.352 | 6.095 | 0.941 (0.925–0.954) |

Raw rounds are in hash-forward.csv. RUN-LOOKUPS grew from 668 to 784
bytes. Its promoted code checks the wrapper and reader bindings, tests
RSI for the table layout, then loads the callable at displacement 0x5b.
A successful tag check skips the named load and jumps to the same CALL
as the fallback. This removes the wrapper frame, argument copies and
tail transfer for hits and misses. The loop still polls. These dense
integer probes do not measure startup or library loading.

### Fixnum key patterns and a rejected one-multiply hash

The dense benchmark hides the effect of integer spacing on collisions.
For a separate test, precompute the keys in a simple vector. Each sample
does 65,536 EQL probes, including SVREF. Check the sum for every batch.
The driver warms with 200 hit batches and requires both RUN-LOOKUPS and
%GETHASH-SIMPLE in the EGCL T2 map. Each of nine rounds runs all three
binaries in randomized order and takes the median of seven batches per
direction. The first direction alternates. SBCL uses speed 3 and safety 1.

```sh
taskset -c 4 python3 bench/fasl/hash_patterns.py BEFORE AFTER
taskset -c 4 python3 bench/fasl/hash_lookup.py --adaptive --pairs 13 \
  --with-sbcl --require-t2 EGCL-HASH::%GETHASH-SIMPLE BEFORE AFTER
```

In hash-patterns.csv and hash-product.csv, before is 2ca9e50c4 and after
is an experimental build with this replacement for the runtime and
native fixnum mixer. Here x is the unsigned tagged word and p is a full
128-bit unsigned product. Opposite mask parity prevents swapping the
two factors by changing the tagged key.

```text
p = (x XOR 0xa0761d6478bd642f) * (x XOR 0xe7037ed1a0b428da)
hash = ((p >> 32) XOR (p >> 64)) AND 0xffffffff
result = (hash + 1) << 1
```

On the same Core Ultra 7 255H, x86-64 Linux, the experimental code
shortened %GETHASH-SIMPLE by 17 bytes. In the original dense test
(1,048,576 probes) the paired hit ratio was 0.970 (95% bootstrap
interval 0.942–0.977) and the miss ratio was 1.004 (0.987–1.022).
The precomputed key test shows why the original mixer stays in place.
Entries below are median hit / miss times in milliseconds.

| Key formula | Size | EGCL | Experiment | SBCL 2.6.10 |
|---|---:|---:|---:|---:|
| i | 4096 | 1.706 / 1.938 | 1.695 / 1.947 | 0.279 / 0.323 |
| -1 - i | 4096 | 1.710 / 1.956 | 1.634 / 1.872 | 0.277 / 0.324 |
| 64 × i | 4096 | 1.689 / 1.909 | 1.627 / 1.861 | 0.263 / 0.289 |
| Odd multiplier modulo 2⁶² | 4096 | 1.702 / 1.914 | 1.698 / 1.877 | 0.535 / 0.607 |
| (2²⁰ − 1) × i | 4096 | 1.720 / 1.923 | 1.672 / 1.883 | 0.290 / 0.363 |
| 2⁴⁸ × i | 256 | 1.367 / 1.364 | 1.393 / 1.547 | 7.286 / 15.016 |
| 2⁴⁸ × i | 1024 | 1.516 / 1.726 | 1.432 / 1.593 | 28.893 / 57.330 |
| 2⁴⁸ × i | 4096 | 1.715 / 1.955 | 1.661 / 1.581 | 114.518 / 229.928 |

For 2⁴⁸ spacing, the experimental miss ratio at 256 entries was 1.154
(1.075–1.188), reversing direction at larger sizes. Intervals use the
same paired resampling as hash-dispatch.csv. On this SBCL build the
high-bit pattern occupied exactly one bucket at each size. The 4096
dense keys occupied 2945. That explains the outlier and limits how far
it generalizes. To check occupancy in SBCL, after filling the table h
evaluate `(count-if #'plusp (sb-impl::hash-table-index-vector h))`.

### Constant right shifts in x86-64 T2

In the promoted %GETHASH-SIMPLE, two shifts by 10 used CL for the
count and checked it at runtime. T2 now puts 10 in the instruction.
When the input dies in the result register, the shift can stay there.
For example, `sar $0xa,%rbx` followed by `and $-2,%rbx` restores the
fixnum tag. The hash function itself is unchanged.

[Raw samples](hash-shift.csv) use hash_lookup.py measure with adaptive
mode on CPU 4, 4096 dense EQL keys and 1,048,576 probes per batch.
Each of 15 rounds randomizes the four processes (Python Random seed
690), alternating the first probe type by round. Each process warms up
with 43 hit batches then reports the median of five batches per type.
Both RUN-LOOKUPS and %GETHASH-SIMPLE had to promote in EGCL.

| Build | Code bytes for %GETHASH-SIMPLE | Hits ms | Misses ms |
|---|---:|---:|---:|
| Before (4c84a3ade tree) | 2179 | 13.233 | 16.903 |
| Immediate via RAX scratch | 2150 | 13.111 | 14.279 |
| Immediate with register reuse | 2154 | 12.397 | 14.303 |
| SBCL 2.6.10 speed 3 safety 1 | — | 5.553 | 6.083 |

Table entries are medians. For each comparison, take the median of
within-round time ratios and bootstrap those ratios 10,000 times
(Random seed 12345, percentile 95% intervals). Final/before is 0.919
[0.902, 0.943] for hits and 0.850 [0.834, 0.854] for misses.
Final/scratch is 0.921 [0.889, 0.990] and 0.983 [0.949, 1.010].
The additional effect on misses remains uncertain. These measurements
include code placement effects and cover this kernel only.

### Constant LOGAND masks in generic x86-64 T2 code

Repeating the preceding experiment with three builds and the same seeds
([raw samples](hash-mask.csv)), the promoted %GETHASH-SIMPLE shrank
from 2154 to 2134 bytes. Both masks of 1023 now use `and $0x7fe,reg`.
Only the bignum or error path needs a separate copy of that operand.
The assignment test with three masked inputs and an empty register bank
now uses three spill slots instead of four.

| Build | Hits ms | Misses ms |
|---|---:|---:|
| Before (PR #1311) | 12.241 | 13.985 |
| Immediate masks | 12.141 | 13.806 |
| SBCL 2.6.10 speed 3 safety 1 | 5.563 | 6.072 |

Paired median ratios of 0.998 [0.977, 1.037] for hits and 0.995
[0.963, 1.024] for misses show no clear timing change.

### Passing arguments directly to an ordinary call

With two profiled x86-64 builds (before is 5921a03d0), run
`taskset -c 4 python3 bench/fasl/call_prefix.py BEFORE AFTER`.
The [raw call samples](call-prefix.csv) cover 15 rounds in randomized
order, 190 warmups per process, then the median of nine batches of
1,048,576 calls. Both EGCL functions must reach T2 through the
background worker. Each batch checks the sum of the first arguments.
SBCL 2.6.10 and EGCL both use speed 3, safety 1 without type declarations.
Disassembly confirms the NOTINLINE call survives in both implementations.
This measures the whole loop including arithmetic and call setup.

The promoted caller shrank from 535 to 508 bytes. Three stores and
three reloads of private argument slots became two register moves
and a literal load directly into RDX. The callee stayed at 105 bytes.
Retaining the stores and forwarding only the reloads gave no clear
improvement in a separate trial (ratio 1.012 [0.976, 1.095]).

| Workload (ms) | Before | After | SBCL | After / before, paired 95% interval |
|---|---:|---:|---:|---:|
| Three-argument call | 2.425 | 2.230 | 2.443 | 0.895 [0.866, 0.954] |
| Dense EQL hit | 12.364 | 12.760 | 5.581 | 1.023 [0.993, 1.048] |
| Dense EQL miss | 14.398 | 14.404 | 6.083 | 1.003 [0.992, 1.016] |

The paired call-loop ratio against SBCL was 0.893 [0.853, 0.944].
The [hash comparison](hash-prefix.csv) repeats the mask experiment
above, including the same bootstrap procedure for all ratios. It
shows no clear speedup and leaves open a small regression on hits.
These are shared-machine timings with no code alignment sweep.

### Bounding masked indices across integer helper calls

[Raw samples](hash-bounds.csv) use the same dense EQL driver, CPU 4,
warmup, randomized process order, and paired bootstrap as above.
All EGCL builds require automatic promotion of both functions. The
before-1315 build uses 5921a03d0, main uses db945f5bb, and bounded
adds fixnum facts after successful generic integer operations. The
intervening change to thread tests affects neither executable.

To isolate the small miss regression, the quad experiment (16 rounds,
seed 690) enabled the argument optimization only in functions without
a KEY-CALL (caller), only in those with one (callee), both or neither.
The installed caller/probe sizes were 757/2134, 784/2112, 757/2112
and 784/2134 bytes respectively. Caller alone relative to neither
gave 0.980 [0.971, 0.998] hits and 1.001 [0.980, 1.025] misses.
Both relative to caller alone gave 1.024 [1.003, 1.045] hits and
1.016 [1.010, 1.048] misses. The probe changed in a rarely taken
comparison path, moving subsequent instructions by 22 bytes.

The fact experiment (17 rounds, seed 690) compared bounded against
main, before-1315 and SBCL 2.6.10 (speed 3, safety 1). Bounded took
12.249/13.899 ms for hits/misses versus SBCL's 5.571/6.098 ms.
Paired bounded/main ratios were 0.991 [0.956, 0.999] for hits and
0.976 [0.960, 1.002] for misses. Other builds ran on CPU 6 during
parts of these two experiments.

The pad repeat (20 rounds, seed 2037) included an experimental main
build with 22 NOPs before the optimized comparison argument shuffle.
Disassembly confirmed that subsequent instructions returned to their
original offsets. No padding or workload switches ship in the compiler.

| Comparison | Hit time ratio | Miss time ratio |
|---|---:|---:|
| Main / before-1315 | 1.019 [1.000, 1.029] | 1.027 [1.005, 1.031] |
| Padded / main | 0.985 [0.965, 1.000] | 0.986 [0.973, 1.008] |
| Bounded / main | 0.971 [0.950, 1.001] | 0.953 [0.937, 0.994] |
| Bounded / before-1315 | 1.005 [0.962, 1.022] | 0.970 [0.966, 0.978] |

The placement control is inconclusive. Bounded removed two TEST/JNE
pairs while retaining both unsigned bounds checks, shrinking the probe
to 2092 bytes. Misses recovered on this machine. The measured result
includes the new layout as well as the removed instructions.

### Positive hash results and immediate shifts

The unary KEY-CALL plan 0 returns 1 through 2³² for both inline
fixnums and heap keys. In the promoted %GETHASH-SIMPLE this fact
removes a redundant hash tag test and the integer helper paths for
shifting and masking the bucket index. The latter cannot be a bignum
even when the capacity mask is not known. A known right shift can
also use its assigned output register, removing moves through RAX.
The installed probe shrinks from 2092 to 1894 to 1888 bytes. The
caller stays at 757 bytes.

[Samples](hash-range.csv) repeat the dense EQL experiment above on CPU 4.
Main is 73bc0151f. In the range run (17 rounds, seed 690), adding the
hash interval alone gave paired ratios of 0.982 [0.960, 0.996] for hits
and 0.997 [0.974, 1.034] for misses relative to main. The reg run
(19 rounds, seed 2037) compares direct register use with both builds.

| Build | Hits ms | Misses ms |
|---|---:|---:|
| Main | 12.392 | 13.927 |
| Hash interval | 12.338 | 14.413 |
| Hash interval and direct shift | 12.180 | 14.018 |
| SBCL 2.6.10 speed 3 safety 1 | 5.582 | 6.092 |

Direct/main paired ratios were 0.979 [0.958, 0.991] on hits and
1.004 [0.976, 1.031] on misses. Direct/range ratios of 0.969
[0.960, 1.010] and 0.995 [0.940, 1.017] leave the separate timing
effect of the register change unresolved. Layout changed with code size.
SBCL's installed GETHASH/EQL-HASH was 1037 bytes and read the bucket
head with a 32-bit indexed load. EGCL still selects a page before
reading the head from a tagged vector.

### Keep a value live through a guarded structure read

The automatic T2 reader test in tests/asdf/loop-worker.py retains the
result of SVREF across a second, redefinable operation. On x86-64 a
successful guard now skips both the store of RBX to [RBP-56] and the
reload. A replacement reader can collect, so the call still needs both
instructions. The verified primary result move occurs on both paths,
adding three bytes to RETAINED-ARG (281 to 284). Three such sites in
%GETHASH-SIMPLE grow the body from 1888 to 1903 bytes.

The focused timing loop used the preloaded READER-RECORD (PAD, ITEM)
in EGCL and the same DEFSTRUCT in SBCL, with speed 3 and safety 1.

```lisp
(defun retained-arg (x v)
  (let* ((before (svref v 0)) (item (reader-record-item x)))
    (values before item)))

(defun run-readers (x v n)
  (declare (notinline retained-arg))
  (let ((s 0))
    (dotimes (i n s)
      (multiple-value-bind (a b) (retained-arg x v)
        (incf s (+ a b))))))
```

[Samples](reader-live.csv) use CPU 4, 15 randomized rounds per workload
(seed 690), main 42832ac68 and SBCL 2.6.10. For the reader each process
ran at least 12 warmups, waiting for both EGCL functions to promote,
then took the median of nine batches of 1048576 calls with ITEM 9 and
#(1), checking 10485760. The hash rows repeat the dense EQL protocol
above. Final eligibility checks preserved the measured reader and hash
probe instructions after normalizing relocations.

| Median ms | Main | Transfer | SBCL | Paired transfer/main (95% bootstrap) |
|---|---:|---:|---:|---:|
| Reader | 2.895 | 2.876 | 2.663 | 0.986 [0.968, 0.992] |
| EQL hit | 11.785 | 11.621 | 5.553 | 0.986 [0.969, 1.024] |
| EQL miss | 13.889 | 13.600 | 6.066 | 0.987 [0.967, 1.014] |

The reader effect is small and code placement changed. Both hash
intervals include parity. These runs establish no application speedup.

### Reuse generic dispatch entries during FASL loading

The [Pure-TLS probe](pure-tls.lisp) times ASDF:LOAD-SYSTEM inside a
fresh process, excluding startup. It separately totals the inclusive
time in CL-SOURCE-FILE load actions and counts compile actions. A warm
ASDF cache can still leave EGCL compiling dispatchers for DEFGENERIC
and DEFMETHOD while installing definitions.

Build main (061508553) and the candidate with make -B on x86-64 Linux.
With the same OCICL configuration in /tmp, run each binary once to
populate its own XDG_CACHE_HOME. Repeat with the same cache, retaining
only successful zero-compile runs. SBCL used its existing warm cache.
Both implementations resolved pure-tls-9c733ea and ironclad-cc43462.
Their dependency graphs differ, so the SBCL timing is contextual.

```sh
cd /tmp
XDG_CACHE_HOME="$cache" taskset -c 4 "$binary" < "$repo/bench/fasl/pure-tls.lisp"
taskset -c 4 sbcl --noinform < "$repo/bench/fasl/pure-tls.lisp"
```

[Raw microseconds](pure-tls.csv), 11 rounds on CPU 4, each ordered by
Python Random(1011).sample over main, cached, sbcl with one generator
for the experiment. Medians in seconds follow.

| Build | LOAD-SYSTEM | Load actions | Files | Compiles |
|---|---:|---:|---:|---:|
| Main | 2.794 | 2.351 | 219 | 0 |
| Cached dispatch | 1.797 | 1.352 | 219 | 0 |
| SBCL 2.6.10 | 0.424 | 0.271 | 266 | 0 |

Paired cached/main median ratios were 0.640 [0.630, 0.674] overall
and 0.573 [0.561, 0.611] for load actions (95% percentile bootstrap,
10000 resamples of paired ratios, seed 12345). In separate diagnostic
runs timing INSTALL-HELPER-GENERIC under the 103 Ironclad file loads,
325 installations fell from 635 to 13 ms. LIVE-GENERIC-ENTRY ran
325 times before and once after. Other shapes had already been cached.
Every generic still installs its own callable with independent counters,
method state and receiver profile. No FASL format change is required.
