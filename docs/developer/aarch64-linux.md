# Linux AArch64 validation

## Matched baseline

Both systems built the sources at
`ab657aa4b4548b9dd9101d0c6375f476a0ebbf9e` on 2026-12-27. The x86-64
build started at its parent, with identical build and test inputs.
The only changes in that commit were workflow instructions.

| Environment | AArch64 | x86-64 |
|---|---|---|
| Host | cfarm31, Cortex-A520 and Cortex-A720 | Intel Core Ultra 7 255H |
| OS | Debian forky/sid | Fedora 44 |
| Kernel | 7.3.9+deb14-arm64 | 7.3.9-200.fc44.x86_64 |
| Page size | 4096 | 4096 |
| Rust | 1.99.1 GNU | 1.101.0 GNU |
| GCC / GNU ld | 16.2.0 / 2.47.50.20261212 | 16.2.1 / 2.46.1 |
| SBCL | 2.6.4.debian | 2.6.11-2.fc44 |

Each row below is a separate invocation with the bundled release-mode
executable and the default tiering, heap and GC settings. The two
systems have different CPU speeds and reference Lisp versions. This
comparison measures correctness only.

| Command | AArch64 | x86-64 |
|---|---|---|
| `compiler/bootstrap/build-cold.sh --bundle` | pass | pass |
| `cargo test --release --locked --offline --lib --bin egcl-bootstrap --test abi --test heap` | 229 pass, 3 ignored | 258 pass, 3 ignored |
| `tests/library/run.sh` | 219 pass, 5 differ | 224 pass |
| `tests/threads/run.sh` | 34 pass | 35 pass |
| `python3 tests/asdf/disassemble.py` | 2 listings | 3 listings |
| `python3 tests/asdf/heap-limit.py` | pass | pass |
| `python3 tests/asdf/stdin-debugger.py` | pass | pass |
| `python3 tests/asdf/repl.py` | failed allocation assertion at line 840 | pass |
| `python3 tests/ffi/scalars.py` | 66 pass | 66 pass |
| `python3 tests/ffi/aggregates.py` | 22 pass | 22 pass |
| `python3 tests/ffi/embedded.py` | pass | pass |
| `python3 tests/ffi/callbacks.py` | unsupported, skipped | 38 pass |
| `python3 tests/sockets/sockets.py` | 98 checks and result-position probe passed | same |
| `tests/ports/run.sh` | 22 pass, restored callback unavailable | 23 pass |

The ignored Rust tests are the JIT debugger fixture and two manual
heap benchmarks. Thread totals include all 18 Lisp cases, lock probes,
concurrent allocation in 18 processes and four diagnostic tests. Only
x86-64 runs the short PROGV lock probe. The x86-64 disassembly test also
checks automatic promotion. All five library differences matched when
the same ARM executable was compared with x86-64 SBCL using the
[second reference procedure](targets.md#checking-differences-from-the-aarch64-sbcl-reference).

## Double-vector allocation

On cfarm31, compare the original T1 path and the change merged in
`c40be8322a54661e2dea6a5d1e4ea65837e55236`. Use the DOT and AXPY
definitions in `tests/asdf/double-chunks.py`, naming DOT `dot-after`.
Append the following form and run each binary with
`taskset -c 8 ./egcl --no-init <dot.lisp`. Each call allocates fresh
inputs before sampling. Clock 5 counts allocated bytes. Here the final
element read follows the last clock sample. The Python regression test
includes that read in its allocation budget.

```lisp
(defun measure (n)
  (let* ((x (make-array n :element-type 'double-float :initial-element 1.5d0))
         (y (make-array n :element-type 'double-float :initial-element 0.25d0))
         (start (egcl-prim:clock 5)) (a (dot-after x y))
         (mid (egcl-prim:clock 5)) (b (axpy 2d0 x y)) (end (egcl-prim:clock 5)))
    (list n a (aref b (1- n)) (- mid start) (- end mid))))
(mapcar #'measure '(1 256 4097 4097 4097))
```

Six fresh runs in order were baseline, candidate, candidate, baseline,
baseline, candidate. Every run of each version gave the same counts
for both functions, including all three 4097-element repetitions.

| Elements | Baseline bytes per function | Candidate bytes per function |
|---|---:|---:|
| 1 | 80 | 16 |
| 256 | 16400 | 16 |
| 4097 | 262224 | 16 |

The 4097-element results stayed at 1536.375d0 and 3.25d0. The regression
test measured 48 bytes combined. This measurement makes no elapsed-time claim.

## Rebuilding without a host Lisp

Run `tests/selfhost/rebuild.sh` on Linux AArch64. On cfarm31, before
setting the target architecture in the stage-zero compiler, the initial
image contained 5706 definitions and the first rebuild contained 5707.
The initial reader skipped `%DECODE-ARM64-LINE` under `#+arm64`. The
two Evergreen builds agreed with each other, so comparing only those
two would have missed the problem.

With the stage-zero fix, the SBCL build and both host-free rebuilds
matched byte for byte. The rebuilt compiler compiled fresh source,
and adding a definition changed the build fingerprint.

## Native compiler and runtime checks after the baseline

All of these runs used cfarm31. The preview counts combine runs at
different revisions. The complete preview suite is now enabled in CI.

| Check | Result |
|---|---|
| `tests/ffi/callbacks.py` and `tests/image/run.sh` | 38 scalar callback checks and all three saved image checks passed, including callback restoration. |
| `tests/ports/run.sh` | All 23 passed after callback support. |
| `make test-selfhost` | All 25 modules matched SBCL in both T1 and allocated T2. |
| `make release` | The restored compiler, ASDF and CAR reported T2. Fresh code reported T1 and returned 42. LENGTH reported the original datum and SEQUENCE. The release image also passed callbacks, image restoration and `tests/asdf/repl.py`. |
| `cargo test --release --locked --offline --test preview` | 98 passed with nine filtered in the baseline run. FORMAT, symbol designators and target identity passed in a separate run. Six ASDF tests failed on missing preview nickname helpers and all six passed after the fix in `2edc1c73`. |

### ANSI tests

On the regular build, use the ANSI checkout pinned in `tests/ansi.py`
at `941290a6151b1c0e5ede819739fe5f46d4b3d6b6`. These commands use
the CI settings for LOOP and underflow.

```sh
make build
python3 tests/ansi.py -j 2 --expanded --loop-final-index last --trap-underflow
python3 tests/ansi.py --compile --combined --loop-final-index last --trap-underflow
```

Before frame packing, isolated chapters passed 21,953 of 21,954 tests.
MAKE-ARRAY.28 exhausted the default 8 MiB stack while reading 4,095
nested lists. Constructing the array from an existing list succeeded.
The reader also succeeded with a 16 MiB stack. Reusing temporary homes
fixed the 8 MiB case while retaining dense root maps.

The retest used `55c24f63a4273195e83cafd90f534ae2fa75e3a6` with
the compiler changes merged in `b8feaff1`. All 24 isolated chapters
completed with **21,954 passed and zero failed**.

The combined run also went from 21,953 passes and the same single failure
to **21,954 passed and zero failed**. SSH disconnected during the retest.
The original process continued on cfarm31. Its combined log recorded
`ANSI-COUNT 21954`, no failures or unexpected successes, and
`ANSI-RESULT 21954 0`. The wrapper exit status was unavailable.

A fresh native cfarm31 bundle at `291c485d` repeated both commands
above with the same pinned suite, SBCL 2.6.4 and Rust 1.99.1. All 24
isolated chapters and the combined compiled run each passed 21,954
tests with zero failures. Both runners exited successfully. This run
includes Grove support (Timber active), shared leaf pages, NEON
widening and bounded slices, and promoted byte and halfword stores.

## Startup with a warm filesystem cache

Use the regular bundled build from the ANSI retest above. For a matching
source tree, check out `55c24f63` and apply the compiler portion of
`b8feaff1` before running `make build`. Use stock settings for the
compiler, heap and GC. On cfarm31 the command was equivalent to

```sh
python3 bench/startup/lisp.py 8 target/release/egcl "$(command -v sbcl)"
```

The probe pins each child to one CPU, runs one unrecorded warmup per
Lisp and then alternates launch order over 16 measured pairs. Each
process evaluates `(+ 3 4)` with init files disabled. EGCL prints
the value of the command-line expression. SBCL uses FORMAT to print
the result explicitly. The probe checks stdout, stderr and exit status.
Elapsed time includes startup, evaluation, printing and process exit.
The two implementations load different images, and the EGCL binary
includes ASDF. These are end-to-end command timings.
The table gives medians and full ranges in milliseconds.

| Host and CPU | EGCL | SBCL | Median minor faults, EGCL / SBCL |
|---|---:|---:|---:|
| [cfarm31 CPU 8](../../bench/startup/linux-arm64-lisp.csv) | 376.17 (363.98–386.23) | 12.67 (9.78–17.44) | 18,869 / 1,048.5 |
| [cfarm31 CPU 8 during ANSI](../../bench/startup/linux-arm64-lisp-concurrent.csv) | 367.28 (353.35–385.39) | 10.87 (9.40–13.48) | 18,989 / 1,047.5 |
| [Intel Core Ultra 7 255H CPU 2](../../bench/startup/linux-x86-64-lisp.csv) | 255.99 (252.42–258.24) | 8.67 (7.55–9.54) | 25,776 / 851 |

The median of the 16 within-pair EGCL/SBCL elapsed time ratios was
29.74 on cfarm31 after ANSI exited and 29.54 on the Intel host.
Both hosts show a large startup gap. The measurements include the cost
of loading different Lisp environments and cannot isolate the cost of
the backend. The concurrent ARM run overlapped the combined ANSI test.
Neither host was reserved for these measurements. The ranges describe
variation across processes in a single session on each host.

## Character output in a profiled image

The 17,000-character UIOP quoting case in `tests/asdf/auto.py` exceeded
its 30-second limit on cfarm31. Each PRINC looked up the column by
scanning the existing line before checking for a pretty printer. With
background compilation enabled, 8,192 characters took 8.75605 seconds
and 16,383 took 34.80239 seconds on that host. Computing the column only
when a pretty printer needs it removed the repeated scans.

| Host | Background, 17,000 characters before | After, median of three |
|---|---:|---:|
| cfarm31 AArch64 | timed out at 35 seconds | 0.19179 s |
| Linux x86-64 | 18.66608 s | 0.14006 s |

The [raw runs](../../bench/characters/princ-linux.csv) are diagnostic
wall times on the hosts above. The AArch64 baseline used `4016eeb7`.
The x86-64 baseline used the earlier profiled build with the `03e7d5cd`
compiler changes. The revised runs used the printing fix on `4016eeb7`.
The earlier x86-64 build predates the parallel worker timeout fix.
This test uses one Lisp application thread. CPU affinity was unrestricted
within each account, with default heap and GC settings and no hardware
counters. A single baseline run and shared machines limit precision.

```sh
compiler/bootstrap/build-cold.sh --bundle --profile --preload tests/asdf/loop-worker.lisp
python3 bench/characters/princ.py target/release/egcl --repeat 3
python3 tests/asdf/auto.py
```

Each mode starts a fresh process per repetition. The zero-length warmup
includes startup. The remaining inputs run in increasing size order
and share profile history. Each timed request ends when the REPL returns
the input length plus two quotes. Mode `0` disables promotion. A timeout
ends that process and leaves later sizes unmeasured.

## Saved compiler checks

Using the [profiled bundle commands](tiering.md#saved-asdf-application-profiles)
on Linux at `06f1c12f` with the AArch64 frame-limit check under test,
`ssa.py --select` selected both targets for each saved definition.
Each host emitted its native stack code and preflighted the resulting
objects through the loader without installing them.

| Host | Definitions | x64 sites | AArch64 sites | Native object bytes |
|---|---:|---:|---:|---:|
| cfarm31 AArch64 | 11,952 | 189,423 | 189,386 | 38,189,540 |
| Linux x86-64 | 12,352 | 201,620 | 201,593 | 38,805,672 |

The compiler images include different target-specific definitions.
On cfarm31 the SSA verifier visited 468,694 blocks, including functions
with up to 1,013 homes. Range analysis found 7,591 loops and 1,939
safe arithmetic sites. Both hosts produced the same operand samples
and passed forced T2 compilation on cold and warm ASDF loads.

On the same profiled images, `ssa.py --assign` allocated registers and
preflighted each native object. Neither image had a frame-limit decline.

| Host | Verified bodies | Wide frames | Register fragments | Native object bytes |
|---|---:|---:|---:|---:|
| cfarm31 AArch64 | 11,952 | 1,437 | 659,746 | 37,638,348 |
| Linux x86-64 | 12,352 | 1,527 | 1,015,217 | 36,504,269 |

A separate function with 1,000 live variables fits in T1 but exceeds
the frame limit after spill allocation. Both emitters reported
`:frame-limit` and the T1 body returned 500500 before the attempted
compilation and 501500 for the next input afterward.

## Helper promotion and recovery

On Linux at `e5ebe55d` with the frame-limit check under test, fresh
ordinary bundles on both hosts passed
`python3 tests/asdf/default-promotion.py --guards`. The test exercises
worker restart, arithmetic and array specialization, and recovery after
a type or layout change. Seven misses keep the optimized version active.
The eighth retires it. Reheating the function with a different array
layout tests whether the worker can specialize it again. The full
`default-promotion.py` probe passed on x86-64. On cfarm31 it reached
`check_primary_inlining` and failed because calls to `live-primary`
still incremented the selected method's invocation count.

The same fresh builds passed heap exhaustion recovery, eight library
cases covering structures, inline errors, class redefinition and
sequence scans, and the following runtime checks.

| Check | cfarm31 AArch64 | Linux x86-64 |
|---|---|---|
| Rust library, bootstrap, ABI and heap | 229 passed, 3 ignored | 258 passed, 3 ignored |
| Threads | 34 passed, including 18-process allocation stress | 6 selected tests passed |

The six common thread cases were allocation, atomic places, worker
calls, code installation, fiber roots and stack exhaustion.

## Primary method dispatch

After the fixed-arity inlining change in `e716f43c` and the optional
forwarding change, fresh Linux bundles on cfarm31 and x86-64 passed
`python3 tests/asdf/default-promotion.py --primary` both during input and
at REPL boundaries. The checks use method invocation counts to detect
unnecessary calls and verify multiple values, method replacement and
unbinding the forwarding target. Both hosts passed 25 selected CLOS,
MOP and optional argument library tests. Diagnostics matched 11,954
code records on ARM64 and 12,344 on x86-64.

The full promotion suite passed on x86-64. The next failure on cfarm31
was a timeout waiting for a T2 record for
`EGCL-STREAMS::%GET-OUTPUT-STREAM-STRING` in `check_saved_streams`.

## Short strings and stream promotion

The front end previously replaced short string copies with NIL on
AArch64. Without the slice operation the bootstrap omitted the stream
extraction helper from its saved promotion candidates. With the shared
runtime copy helper enabled, `python3 tests/asdf/default-promotion.py
--streams` passed on both Linux hosts. On cfarm31 the test verifies
the copy call in T1 and T2, bounds both frames, and checks the results
across collections and with automatic optimization disabled. All 12
distinct library cases matching `*string*`, `*stream*` and `sequence-*`
passed on each host. Heap exhaustion recovery passed on cfarm31.

The full promotion probe on cfarm31 advanced through input streams and
shifts to the allocation bound for `(apply #'+ i l)` in
`check_saved_arithmetic`.

## Linked arithmetic rest lists

With frame-local rest lists in linked AArch64 T2, the allocation
counter in `python3 tests/asdf/default-promotion.py --streams` measured
**0 bytes** across 10,000 four-argument calls to `(apply #'+ i l)` on
each Linux host. At `2a948156` cfarm31 had failed the bound of 160,000
bytes for the same loop. This measures allocation after promotion.
The test also checks bignum folds with 7, 12, 13 and 20 arguments,
overflow and type errors. Both promotion modes passed on both hosts.

On cfarm31 the same bundle passed heap exhaustion recovery, five
library tests (rest lists, restart values, apply/join, spread calls and
integers) and three thread tests (allocation, worker calls and fiber
roots). The full promotion probe reached the x86 instruction check in
`check_inline_cell` for `LIVE-CELL`. AArch64 symbol access still needs
independent verification.

## Resident symbol reads

On top of `fe304979`, the AArch64 emitter now probes the thread's
movable symbol cache. Both the keyword adoption flag and the global
value use acquire loads. On a miss or an unbound marker, the original
mapped call handles the read. The worker receives the immutable reader
slot for both live and boundary promotion.

Fresh Linux bundles on cfarm31 and x86-64 passed
`python3 tests/asdf/default-promotion.py --saved` with promotion enabled
and disabled. This includes the earlier stream and arithmetic checks.
It checks code for a live reader and a reloaded reader, local bindings
across full GC and nonlocal exits, and visibility of a worker's global
write after joining. Both hosts passed six symbol and binding library
cases, three thread tests, heap exhaustion recovery, source-free FASL
and primary dispatch. The basic thread and code installation tests
also passed on cfarm31. The full promotion suite passed on x86-64
and timed out awaiting T2 for `%RASSOC-EQ` on cfarm31.

## Association list searches

At `c9e9ccb3` the full promotion probe timed out waiting for
`%RASSOC-EQ`. With the bounded AArch64 search enabled, the saved
function now reaches T2. Fresh builds on both Linux hosts passed
`python3 tests/asdf/default-promotion.py --saved`, seven list, string
and sequence library cases, allocation, atomic places, fiber roots
and heap exhaustion recovery. The search checks include matches at
positions 64 and 65, dotted tails, pair identity and mutation across
GC. Diagnostics on cfarm31 matched 11,960 code records.

The full probe passed on x86-64. On cfarm31 it passed the radix sort
checks with promotion enabled, then failed the binding guard count for
`live-wrapper`. The counter looks for x86 instructions. The corresponding
AArch64 inlining and redefinition behavior still needs verification.

## Named call guards

The AArch64 guard installer in `9f5e59f4` passed 186 release library
tests on cfarm31 and 215 on x86-64, with two ignored per host.
The compiler uses the guard for short unary wrappers over fixnum
addition and subtraction. It can check a second binding inside the
first callee. Only effect-free arithmetic is eligible. A failed check
or overflow takes the original call with the untouched argument.

On both Linux hosts `python3 tests/asdf/default-promotion.py --bindings`
checked one and two binding guards, no guards under NOTINLINE, active
and REPL boundary promotion, overflow in either step, GC, unbinding,
redefinition and multiple values. Both hosts passed the primary,
operand guard and native FASL probes. On cfarm31 heap recovery and
the worker call, fiber root and code installation tests also passed.

Full promotion passed on x86-64. On cfarm31 the next failure was the
x86 instruction check for `LAST-ITEM` in `check_string_layout`.

## Short octet reductions

At `287ed21da35fafcac183b98819adc00c95201596`, both Linux hosts passed
the saved radix sort and full-width string recovery checks. The next
failure on cfarm31 was the missing packed sum in T1. The NEON change
shares the x86 loop recognizer. Both tiers now accumulate up to 256
bytes between polls and fall back before a possible fixnum overflow.
A narrower declaration retains all scalar interval checks.

To reproduce the T1 measurement with the ordinary release bundle, use
the same `bench/octet-sum.lisp` input at both revisions.

```sh
taskset -c 0 env -i HOME="$PWD" EGCL_AUTO_T2=0 target/release/egcl --no-init < bench/octet-sum.lisp
```

Each batch sums a hot 4,097-byte vector 1,024 times. The timer in
the Lisp process excludes compilation, startup and printing. The first
two batches are warmups. Every batch returned 1,069,729,792 and tier
1. The table gives wall time in microseconds on CPU 0 of the hosts
above, with default heap and GC settings.

| Host and build | Warmup | Seven batches | Median |
|---|---|---|---|
| cfarm31 before | 68587, 68524 | 68710, 68689, 68691, 68683, 68697, 68712, 68686 | 68691 |
| cfarm31 NEON | 396, 395 | 395, 395, 395, 395, 394, 394, 431 | 395 |
| x86-64 before | 235, 213 | 205, 202, 200, 184, 188, 187, 188 | 188 |
| x86-64 shared recognizer | 197, 174 | 175, 185, 180, 179, 179, 180, 195 | 180 |

The cfarm31 median improved by about 174 times on this specific
reduction. These are single-process samples on shared machines with
other tests running during the baseline. No hardware counters were
collected. The small x86 difference is inconclusive.

Both hosts passed `default-promotion.py --saved` including code checks
for T1 and T2, nonuniform bytes at 12 lengths, overflow and narrower
declarations. Double-vector, operand guard and helper OSR checks passed
on both. Four library cases, three thread tests and heap exhaustion
recovery passed on cfarm31. Full promotion passed on x86-64. On
cfarm31 it advanced to the missing binding guard in `EMIT-ONE`.

### Guarded character streams

On top of `2592bc73`, both clean Linux bundles passed
`tests/asdf/default-promotion.py --saved` and `--bindings`. The latter
now checks the installed T2 code for one binding guard in each of
`EMIT-ONE` and `TAKE-ONE`. It exercises a 100,000-character copy,
a non-BMP slice ending before the backing string does, multiple values,
EOF, closed streams, a modified readtable and full GC. Compact strings
and custom stream handling still use the ordinary Lisp path.

The full promotion run passed on x86-64. On cfarm31 it passed the
stream checks and the large function, then found a missing guard for
`SEND-TAG`, whose callee ignores the second argument.

### Live calls and structure fields

The two-argument wrapper in `SEND-TAG` now supplies a target sample.
Its arithmetic guard preserves the ignored argument on redefinition.
After `bc0df016`, the ARM64 compiler also uses the owner's pinned
accessors to specialize repeated reads and fixnum writes. A structure
miss restores the original call's inputs before returning to T1.

Fresh cfarm31 and x86-64 Linux bundles passed
`python3 tests/asdf/default-promotion.py --bindings`. This includes
ratios, overflow, redefinition, a wide field at displacement 131,
descendant layout retry, full GC and an out-of-range second write that
must leave the first increment committed exactly once. Full promotion
passed on x86-64 and reached the shared size check for `SAVE-REFILL`
on cfarm31.

### Consecutive structure writes

After `22410cb9` the cfarm31 code for `SAVE-REFILL` went from three
layout loads and three size comparisons to one of each, retaining
three binding checks and three old-value checks. This is an instruction
count observation, with no timing claim. Both Linux hosts passed
`default-promotion.py --bindings`, including two different receivers,
partial updates and setter redefinition. Five structure library cases,
three thread cases and heap exhaustion recovery passed on cfarm31.
Full promotion passed on x86-64 and reached the variable right shift
in `CONSUME-STATE` on ARM64.

### Variable shifts

After `137ca3a2` both Linux bundles passed 70 variable shift cases
before and after promotion, invalid inputs, and instruction checks for
bounded shifts in `CONSUME-STATE` and `PACK-OCTETS`. ARM64 checks
unproven counts before the hardware masks them and checks a left
shift for overflow by shifting its result back. An unsuccessful probe
returns to the general Lisp operation with both original arguments.

The cfarm31 run passed three integer library tests, saved promotion,
three thread cases and heap recovery. Full promotion passed on x86-64
and reached the x86 instruction check for `STORE-SUM` on cfarm31.

### Structure writes with a mapped fallback

After `c51b033a`, writers without a proven field interval retain the
ordinary mapped setter for pointer transitions. The guarded path
requires fixnums on both sides of the store. On both hosts the
`--bindings` suite passed through `STORE-SUM` and `UPDATE-BOX`,
including collection between pointer and integer updates, overflow,
fractional results, invalid receivers and a replacement setter.
The cfarm31 bundle also passed five structure library cases, three
thread tests and heap exhaustion recovery. Full promotion passed on
x86-64. On cfarm31 it finished all structure writer checks and
stopped at the CLOS slot store instruction check for `(SETF PIGMENT)`.

### Promoted CLOS slot writers

Starting at `7f11ce49`, the native promotion run stopped at the
`(SETF PIGMENT)` slot store. The worker now receives literal indices,
a counter index and the image instance layout. Generated ARM64 code
loads one immutable writer line with acquire ordering and checks the
live methods, signature, class, obsolescence token and slot bounds
before changing either counter or the slot.

Clean Linux bundles on cfarm31 and x86-64 passed
`default-promotion.py --bindings` (including class migration after full
GC), `--primary`, 15 selected library cases, three thread cases and
heap exhaustion recovery. A cfarm31 probe with the integer bucket
second reported 24,000 integers and one cons after two 12,000-write
loops. A wrong-arity call left the slot intact. These tests used Timber.
Full promotion passed on x86-64 and reached the interior scan code
check on cfarm31.

### Experimental Grove collector

Starting from `fb6cdad7`, native Linux builds on cfarm31 and x86-64
passed all 11 Grove unit tests, two runs of `tests/asdf/grove.py`,
and binding and saved-image promotion with `EGCL_GC=grove-verify`
and a 1 GiB heap limit. The pressure test checks aliasing and cycles
across evacuation and exercises promoted pointer and integer stores.
With the same limit, `python3 bench/g1.py --runs 1 --aliases` on
cfarm31 reported five epochs and 1,257 moves in each of Grove and
Grove verification mode. Timber remains the default.

### Widening octets to characters

Starting at `8ea29b3d`, the promoted interior scan test stopped at
the x86 code check. Both backends now use the same symbolic trip and
cursor liveness checks. The ARM worker widens eight adjacent octets
into a writable full-width string, optionally adding a power of two
to high-bit bytes. Each group checks the poll request and reserves
the scalar proof's lookahead for every lane. The original loop handles
tails, other representations, bounds errors and unsupported expressions.

Feed `taskset -c 0 target/release/egcl --no-init < bench/widen-bytes.lisp`
to a clean `compiler/bootstrap/build-cold.sh --bundle` build with default
heap and Timber. After two 12,000-call warmups and two full batches,
each measurement converts 65,536 bytes 32 times. All batches reported
Tier 2 and last character code 511. Elapsed microseconds follow.

| Linux machine and build | Seven consecutive batches | Median |
| --- | --- | ---: |
| cfarm31 CPU 0, scalar | 106212 106193 106178 106148 106157 106167 106157 | 106167 |
| cfarm31 CPU 0, NEON | 557 556 578 556 556 555 556 | 556 |
| Core Ultra 7 255H CPU 0, x86-64 | 2241 2251 2244 2266 2248 2248 2249 | 2248 |

The two cfarm31 builds used CPU 0 (MIDR 0x410fd811), Rust 1.99.1
and SBCL 2.6.4. The roughly 191-fold median improvement is specific to
this loop. These are single runs on shared machines without hardware
counters. The x86-64 sample overlapped the promotion suite.

### Bounded octet comparisons

At `b4e85871` the cfarm31 promotion suite reached the packed byte
comparison check. Both workers now require the same proof of adjacent
octet reads, unit increments and a bounded count. ARM compares sixteen
lanes, packs mismatch bits in address order and caps the result at
the earlier of the stop and the count limit. Entry guards leave all
argument homes intact for the scalar fallback, including wrapping scans.

Run `taskset -c 0 target/release/egcl --no-init < bench/scan-bytes.lisp`
with the same machines and bundle settings as above. A 12,000-call
warmup and two batches precede seven timed batches of 50,000 calls.
Each returned 2,650,000. Times in microseconds include call overhead.

| CPU 0 | Seven batches | Median |
| --- | --- | ---: |
| cfarm31 scalar | 59102 59145 59120 59148 59130 59107 59155 | 59130 |
| cfarm31 NEON, late promotion | 120713 2620 2614 2611 2620 2616 2610 | 2616 |
| cfarm31 NEON, repeat | 1853 1797 1805 1796 1800 1797 1801 | 1800 |
| x86-64 | 483 468 485 469 569 468 474 | 474 |

The first NEON run still reported Tier 1 after warmup and overlapped
another regression test. The repeat, baseline and x86-64 run reached
Tier 2 during warmup. A third ARM run with one extra warmup batch
reported Tier 2 before timing and measured 1834 1796 5829 1796 4976
1817 1797. Shared-host noise and asynchronous promotion limit precision.
The ARM repeat median was about 33 times faster than its scalar
baseline and still about 3.8 times the x86-64 elapsed time.

### Bounded slice sums

From `708b1a2a`, ARM now uses the existing NEON reduction for terminal
octet slices of up to 512 bytes. The guard checks both declared index
ranges, including the last increment, and the physical vector length.
The separate scalar tail reads at most 15 bytes. On cfarm31 a 512-byte
all-255 input summed to 130,560. After full GC all 513 counts agreed
with a scalar reference on varying data, and stride two retained its
range error.

With the same CPU 0 bundle setup, run
`taskset -c 0 target/release/egcl --no-init < bench/bounded-slice.lisp`.
After 12,000 short calls and two batches, each batch makes 50,000
62-byte sums and returns 9,300,000. Elapsed microseconds follow.

| Machine | Seven batches |
| --- | --- |
| cfarm31 scalar | 43476 43429 43433 43416 43420 43416 43416 |
| cfarm31 NEON, first build | 2834 2819 2816 2819 2821 2819 2813 |
| cfarm31 NEON, shared guards | 132623 64697 2786 2792 2786 2786 2787 |
| cfarm31 shared guards, repeat | 2805 2785 2794 2789 2782 2789 2795 |
| cfarm31 same process, seven more | 2786 2799 2788 2783 2789 2787 2784 |
| x86-64 | 19821 3644 3510 3515 3547 3597 3584 |

The first shared-guard run reached Tier 2 during the second timed
batch. On repetition the median was 2,789 microseconds versus 43,420
before. Timings include the caller, with asynchronous promotion and
concurrent tests on shared hosts. No hardware counters were collected.

### Profiled byte and halfword stores

Starting from `e6ac3632`, inspecting the installed ARM table sum
showed both indexed halfword loads. A tagged fixnum already gives the
required byte displacement. The store case needed layout samples,
selection and support in the assigned emitter. Every value, layout and
index guard precedes the single packed write. The failure path resumes
the original operation.

Run `taskset -c 0 target/release/egcl --no-init < bench/bump-words.lisp`
with the same CPU 0 bundle settings. After two 12,000-call warmups
and two full batches, each timed batch performs 10,000 calls of 128
updates. All seven batches reported Tier 2 and first-lane values
45247 8639 37567 959 29887 58815 22207. Times in microseconds follow.

| Machine | Seven batches | Median |
| --- | --- | ---: |
| cfarm31 before | 27662 22332 22347 22326 22323 22327 22319 | 22327 |
| cfarm31 guarded stores | 26089 21249 21215 21204 21201 21197 21198 | 21204 |
| Core Ultra 7 255H | 2051 1856 2684 1674 1646 1638 1635 | 1674 |

These runs overlapped other tests on shared hosts. The observed ARM
difference is small relative to the gap with x86-64. A development
build that failed to promote was excluded. Its emitter rejected the
selected store opcode. The regression now requires both Tier 2 and the
indexed store instruction.

### Checked block folding

At `291c485d` the full ARM promotion test reached the block helper
check for `FOLD-BYTES`. Both backends now share the symbolic check of
the two-word recurrence. The ARM caller verifies the endpoint before
entering the helper, saves volatile registers and updates any live
stack copies of changed registers. A rejected table, parallel execution
or a pending poll falls through to the original loop. The helper
examines the current table on each block and processes at most 32,768
bytes per call.

With the same CPU 0 setup, run
`taskset -c 0 target/release/egcl --no-init < bench/fold-bytes.lisp`.
After two 12,000-call warmups and two full batches, each timed batch
folds 70,000 bytes 50 times. All batches returned 65,450 at Tier 2.
Elapsed microseconds follow.

| Machine | Seven batches | Median |
| --- | --- | ---: |
| cfarm31 scalar | 117536 117482 117476 117525 117481 117490 117490 | 117490 |
| cfarm31 block helper | 2066 2046 2055 2045 2052 2045 2055 | 2052 |
| Core Ultra 7 255H | 348 345 347 339 345 340 338 | 345 |

These single shared-host runs suggest a 57-fold ARM speedup for this
table. The ARM median remained about six times the x86-64 median.
No counters were collected. A separate correctness run compared both
return values to a scalar reference at 18 input lengths, tested a
changed table and checked that the final index assertion still fired.

### Checked index calls

Run `taskset -c 0 target/release/egcl --no-init <bench/fill-indices.lisp`
on the same native release bundles with default Timber. The script waits
for Tier 2 and discards two batches before timing seven batches of 10,000
64-element fills. Each returned 7 at index 63. Times are microseconds.

| Machine | Seven batches | Median |
| --- | --- | ---: |
| cfarm31 with ordinary call | 38246 31651 31630 31623 32019 32244 32246 | 32019 |
| cfarm31 with guarded select | 31089 24595 24592 24599 24618 24590 24594 | 24595 |
| Core Ultra 7 255H | 5016 3152 2177 2199 2179 2189 2175 | 2189 |

The first ARM build recognized the callee but missed the call because
the index passed through a copy. Sampling the unary call in the loop
reduced median time by 23%. There is still an elevenfold gap between
these machines. Early batches varied on both shared hosts and no
counters were collected.

### Variable shifts across zero

Run `taskset -c 0 target/release/egcl --no-init <bench/bit-window.lisp`
with the same native release settings. After Tier 2 and two warmup
batches, all batches of one million calls returned −26,440,250,000.
Elapsed microseconds follow.

| Machine | Seven batches | Median |
| --- | --- | ---: |
| cfarm31 general shift | 24601 24569 24563 24539 24599 24594 24594 | 24594 |
| cfarm31 bounded shift | 21293 21281 21268 21272 21271 21298 21314 | 21281 |
| Core Ultra 7 255H | 5311 4783 4787 4782 4768 4525 4354 | 4782 |

The ARM median fell 13% for this mix of positive and negative counts.
The loop includes call and accumulation costs. These are single runs
on shared machines without hardware counters. The x86-64 median was
about 4.5 times faster.

### Guarded arithmetic with literals

Run `taskset -c 0 target/release/egcl --no-init <bench/live-seven.lisp`
with the same release settings. After Tier 2 and two warmup batches,
each million-call batch returned −499,985,500,000. Times in microseconds
include the loop and accumulator.

| Machine | Seven batches | Median |
| --- | --- | ---: |
| cfarm31 before | 15591 15030 14974 14968 14969 14965 14972 | 14972 |
| cfarm31 with immediate addition | 14389 13972 13978 13996 13978 13970 13966 | 13978 |
| Core Ultra 7 255H | 3324 3100 3211 3168 3489 3394 3553 | 3324 |

The ARM median fell 6.6% in this shared-host run, with a remaining
4.2-fold difference between machines. No counters were collected.
The native test checks register reuse across the subtraction and
addition, overflow at each step, and recovery of the original argument.

### Calling a closure with a captured offset

Run `taskset -c 0 target/release/egcl --no-init <bench/walk-offset.lisp`
on the same native release bundles. Each timed batch makes 125,000
eight-step walks after Tier 2 and two warmup batches. All returned
10,500,000. Elapsed microseconds follow.

| Machine | Seven batches | Median |
| --- | --- | ---: |
| cfarm31 before | 25729 25714 25732 25702 25735 25699 29747 | 25729 |
| cfarm31 with guarded capture | 23718 23705 23701 23699 23700 23693 27750 | 23701 |
| Core Ultra 7 255H | 4634 4649 4663 4649 4661 4644 4628 | 4649 |

This single shared-host comparison suggests an 8% reduction on ARM.
The last ARM sample in each run was slower than the other six. The
remaining gap between machines was about fivefold. No counters were
collected. The closure and mutable cell are read on every hit.

### Full automatic promotion

After the primary-method checks in `63b9c0d0`, the complete cfarm31
run reached the final retry check. A short multiply followed by addition
stayed at Tier 2 after eight floating-point calls. Including products
in arithmetic-chain sampling restored the expected tiers 2, 1, 2, 2.
With that change, `python3 tests/asdf/default-promotion.py` passed on
both native Linux machines. This includes the REPL and compiled-file
checks, saved executable, failed worker startup and retry without an
input boundary. Native Linux ARM CI now runs the full test as well as
the focused modes.

### Borrowed pairs across live OSR

With the profiled loop-worker bundle based on `9c1bd44b` and guarded
stack borrowing, cfarm31 passed both modes of `tests/asdf/live-osr.py`.
The default case allocated zero heap bytes for the pair and switched
tiers after 278,528 of 100 million backedges. The globally retained
pair allocated 16 bytes and switched after 344,064. Both checks include
moving GC. The counts depend on scheduling.

The shared reader tests in `tests/asdf/shared_pair.py` passed on cfarm31
in background and adaptive modes and on native x86-64 in background
mode. AArch64 needs an input boundary for the owner to check the reader
and pin its binding. A separate single-input warmup stayed in Tier 1
and allocated 16 bytes. Live jobs without that proof cannot lend.
