# Character access on Linux x86-64

## Matched JSON comparison at e0cb96ed

![Fresh process times against the original baseline and SBCL](json-e0cb96ed.svg)

CL-JSON took **75.0% less time** than eeef5066 by median, falling
from 17.0302 to 4.2569 s. SBCL took 1.4232 s. This closes 81.8% of
the original gap. EGCL still took 2.99× as long and needs to save
1.4105 s to reach twice SBCL’s time. Median process CPU fell from
17.94 to 5.01 s versus 1.42 s on SBCL. Retained memory grew from
348.3 to 360.6 MiB versus 35.0 MiB on SBCL.

Independent YASON time fell from 3.8830 to 0.4120 s, an 89.4%
reduction. SBCL took 0.0610 s, leaving a 6.75× gap. EGCL beat its
baseline in all [13 groups](json-e0cb96ed.csv). Median paired savings
were 75.2% for CL-JSON (95% interval 74.3–75.5%) and 89.7% for YASON
(88.2–90.5%). These are percentile intervals from 10,000 bootstrap
resamples of within-group ratios with seed 5066.

The comparison used fresh processes on a shared Linux x86-64 host.
CL-JSON used bench/apps/paired.py with seven randomized groups on
CPUs 4–5. YASON used bench/dispatch/yason.lisp on CPUs 8–9, alternating
the listed order and its reverse for six groups. YASON recorded elapsed
time only. The SBCL application suite ran concurrently on CPUs 0–1.
The original binary matched the SHA-256 recorded for the previous
c07a5414 comparison. Both EGCL builds used their default tier settings.

## Matched JSON comparison at c07a5414

![Elapsed medians and individual measurements](json-c07a5414.svg)

CL-JSON fell from 11.1803 to 3.3988 seconds against eeef5066. That
saves 69.6% and closes 75.6% of the original gap. At 0.8922 seconds
for SBCL, EGCL still took 3.81× as long. Reaching 2× requires saving
another 1.6143 seconds. Median retained memory rose from 348.5 to
356.7 MiB, versus 35.0 MiB for SBCL.

The independent YASON workload fell from 2.5139 to 0.2279 seconds,
a 90.9% reduction. That closes 92.2% of the gap, leaving EGCL at
6.80× SBCL's 0.0335 seconds. Both workloads improved in every
[paired group](json-c07a5414.csv). These results cover all changes
since eeef5066. Compare within groups because host load varied.

Use bench/apps/paired.py with --runs 7 on CPUs 0 and 1. On CPUs 8
and 9, run the [YASON workload](../dispatch/README.md#transfer-to-yason)
in six groups alternating eeef5066, c07a5414, SBCL with the reverse.
Each observation used a fresh process. The chart reports percentile
intervals from 10,000 bootstrap resamples of paired ratios (seed 5066).

## Matched JSON comparison at 9a925807

![Original, current and SBCL JSON elapsed times](json-9a925807.svg)

In [seven randomized CL-JSON groups and six alternating YASON groups](json-9a925807.csv)
EGCL beat eeef5066 in every pair. CL-JSON fell from 10.3260 s to
3.2437 s, saving 68.6% and closing 75.0% of the gap to SBCL 2.6.11.
At 0.8771 s for SBCL, EGCL still took 3.70× as long. Reaching 2×
requires saving another 1.4895 s. Median retained memory increased
from 346.6 to 354.2 MiB compared with 35.0 MiB for SBCL.

YASON fell from 1.7931 s to 0.9903 s, saving 44.8%. SBCL took
0.0215 s, leaving a 46.1× ratio. The chart shows the observed spread
and bootstrap intervals for paired time ratios. Both workloads ran
in fresh processes on CPUs 0 and 1 on a shared host. Use
bench/apps/paired.py with --runs 7 and the checked
[YASON integer and string workload](../dispatch/README.md#transfer-to-yason).
Alternate the order eeef5066, 9a925807, SBCL with its reverse.
These are cumulative changes across the branch.


Run from the repository root after `make`. Choose two available CPUs.

```sh
taskset -c 4,5 python3 bench/characters/run.py
taskset -c 4,5 python3 bench/characters/run.py --inspect
```

Pass `--egcl PATH` to select a different build.
Each row gives the engine, characters per string, calls per sample,
operation and median nanoseconds per character. The harness times five
samples after one untimed pass per shape. It checks the sum of character
codes against an independent calculation and verifies final stream
position and EOF. Each stream scan includes construction and final checks
once per string. Varying length at fixed call count exposes that cost.
Compare the two 1,024-character cases to check sensitivity to call count.
SBCL's clock can round short samples to zero. Use the long case for
comparisons, repeat in fresh processes and retain the raw ticks.

The three engines are default EGCL, EGCL with automatic T2 disabled and
SBCL with speed 3 and safety 1. The loops use ordinary untyped Lisp.
`call` and `handler` request NOTINLINE to expose the cost of a named
call. Check the actual instructions in both engines before attributing
a time difference to call overhead. `special` reads an existing binding,
`outer` establishes one per string and `bind` establishes one per
character. `funcall` includes a special lookup of the handler. `peek`
performs both a peek and a read. `skip` uses the whitespace-skipping
mode of PEEK-CHAR used by CL-JSON. The input has no whitespace, so
each probe must classify the next character and leave it in place.

Raw measurements and tier observations after each shape are in
`build/characters/*.log`. Promotion can occur during a sample. A tier
observed at the end does not establish where every iteration ran.
The separate inspection run writes SBCL disassembly to `sbcl.inspect`
and EGCL jitdumps and tier logs to the same directory. Inspect installed
EGCL bodies with the existing jitdump reader and GNU objdump.

```sh
PYTHONPATH=bench/fasl python3 - <<'PY'
from pathlib import Path
from traffic import bodies
import subprocess

out = Path("build/characters")
for mode in ("auto", "t1"):
    _, code = bodies((out / (mode + ".dump")).read_bytes())
    for address, (name, data) in code.items():
        if "::SCAN-" in name or name.endswith(("::FETCH-CHARACTER", "::%READ-CHAR", "::%PEEK-CHAR")):
            path = out / f"{mode}-{name}-{address:x}.bin"
            path.write_bytes(data)
            subprocess.run(["objdump", "-D", "-b", "binary", "-m", "i386:x86-64",
                            f"--adjust-vma={address}", path], check=True)
PY
```

These are diagnostic loops. Use the unchanged application suite to
measure end-to-end effects.

## Accounting for stream costs

In an x86-64 Linux diagnostic run at c67724e7, a private copy of
CL-JSON counted calls to READ-CHAR and PEEK-CHAR in decoder.lisp by
wrapping those forms in PROGN with a counter increment. The checked
five-round workload made 6,801,975 reads and 2,500,010 whitespace
peeks. The original sources were used for timing.

In alternating scans of 1,024 characters, READ-CHAR fell from roughly
47 to 26 ns. A whitespace peek followed by a read fell from 161 to
63 ns. Subtract the read from the combined probe to avoid counting
it twice. The predicted saving was about 0.34 seconds.

Four alternating application pairs on CPUs 4 and 5 gave these seconds
with automatic tiering, using eeef5066 code as the baseline.

| Pair | Before | After |
| --- | ---: | ---: |
| 1 | 14.909 | 14.833 |
| 2 | 15.029 | 14.842 |
| 3 | 14.989 | 14.323 |
| 4 | 14.884 | 14.311 |

The difference of medians was 0.37 seconds. This is preliminary
evidence on a shared machine with other tests running. Frequency,
input mix and interactions with the rest of the application can
change the result. Compare within this run only.

## Copying strings and draining output streams

Run [copies.lisp](copies.lisp) after building the bundle.

```sh
taskset -c 4,5 target/release/egcl <bench/characters/copies.lisp
EGCL_AUTO_T2=0 taskset -c 4,5 target/release/egcl <bench/characters/copies.lisp
taskset -c 4,5 sbcl --noinform --non-interactive \
  --eval '(declaim (optimize (speed 3) (safety 1)))' --load bench/characters/copies.lisp
```

Each row reports the operation, string length, repetitions, ticks and
ticks per second. STREAM includes both WRITE-STRING and extraction.
REPLACE reuses the destination. The source ends in a non-BMP character.
Both operations check the result outside the timer. Divide elapsed
nanoseconds by length times repetitions. Discard the first sample
and take the median of five per process.

The table compares 7a3e756c and the bounded character copy primitive
on a shared Intel Core Ultra 7 255H running Linux x86-64. Each pair of
numbers gives the first and second processes, reversing engine order.
SBCL 2.6.10 ran once between them. Its timer rounded some short samples
to zero, so small differences near one tick are inconclusive.

| Operation | Length | Auto before | Auto after | T1 before | T1 after | SBCL |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| STREAM | 16 | 27.00 / 26.71 | 22.60 / 22.75 | 26.59 / 26.68 | 22.59 / 22.60 | 3.00 |
| STREAM | 1024 | 11.89 / 11.96 | 1.93 / 1.96 | 11.87 / 11.82 | 1.89 / 1.82 | 1.91 |
| REPLACE | 16 | 16.24 / 16.32 | 7.19 / 7.18 | 16.21 / 16.21 | 6.85 / 6.95 | 1.00 |
| REPLACE | 1024 | 9.33 / 9.42 | 0.17 / 0.17 | 9.34 / 9.34 | 0.17 / 0.17 | 0.24 |

In a separate instrumented build, subtracting setup-only counts left
909,402 successful block copies in five CL-JSON rounds. These copied
7,987,366 characters in blocks under 32 characters, 6,505,681 in
blocks of 32 to 511 and 19,802,365 in larger blocks. A STREAM cycle
copies its input twice. Applying half its 10 ns per character saving
to the 19.8 million large-block characters predicts about 0.10 seconds
from those blocks alone. A REPLACE call copies its input once.
The counters combine those paths so the estimate is approximate.
YASON copied only 480,324 characters, almost all in short blocks.

Application times in seconds used automatic promotion, fresh processes
and alternating order. CL-JSON used CPUs 0 and 1, and YASON used
CPUs 2 and 3. Other validation ran concurrently.

| Run | JSON before | JSON after | JSON SBCL | YASON before | YASON after |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1 | 15.1822 | 14.6670 | 1.6876 | 2.4427 | 2.3484 |
| 2 | 14.6447 | 14.6711 | 1.7071 | 2.4126 | 2.4157 |
| 3 | 15.0251 | 14.7767 | 1.6728 | 2.3858 | 2.4589 |
| 4 | 14.9530 | 15.4547 | 1.6662 | 2.3758 | 2.3740 |

CL-JSON fell from 14.989 to 14.724 seconds by median (1.8%).
The median paired saving was 0.111 seconds. Both applications split
two wins and two losses. YASON moved from 2.399 to 2.395 seconds.
The focused copy gains are clear. The shared host limits confidence
in the application effect. CL-JSON still took 8.76 times the SBCL
median of 1.680 seconds. In an earlier four-pair experiment before
the scheduler fix and multi-block REPLACE, CL-JSON fell 1.2% and
YASON rose 0.3%.

## Fresh sequence slices

The 86f349ee profile contained 87 sampled calls to pop_value under
BENCH-APP::RUN. Of these, 23 showed SUBSEQ as the innermost Lisp
caller. SUBSEQ used REPLACE with four extra keyword arguments even
though it knew both bounds and had just allocated the destination.

At 33180ea8 SUBSEQ takes the checked span directly. Lists allocate
only the result cells. Flat strings use the existing character copy
primitive and long copies keep the existing 4,096-character blocks.
Other vectors use indexed reads and writes. REPLACE stays unchanged.

Run the checks on both builds. Require SLICES-PASSED and LIST-SLICES-PASSED.

```sh
target/release/egcl <bench/characters/slices.lisp
sbcl --noinform --no-sysinit --no-userinit --script bench/characters/slices.lisp
```

Each column below gives median milliseconds for the last five of
six samples in each process. Run order was baseline, candidate,
SBCL, candidate, baseline on CPUs 6 and 7 of a shared Linux x86-64
machine. Automatic EGCL promotion was enabled.

| Copies | Length | 86f349ee | 33180ea8 | SBCL 2.6.10 |
| --- | ---: | ---: | ---: | ---: |
| 100,000 strings | 4 | 50.390 / 50.824 | 29.064 / 30.146 | 9 |
| 100,000 strings | 12 | 53.803 / 54.279 | 40.510 / 38.794 | 12 |
| 10,000 lists | 16 | 18.964 / 15.454 | 26.167 / 13.245 | 1 |

List allocation fell from 4,000,000 to 2,560,000 bytes per sample.
List elapsed times split. A prototype sharing the inner REPLACE loop
had reduced substring times but added a call on the public REPLACE
path. Its 62,500 short replacements took 9.929 and 9.437 ms versus
9.440 and 9.404 ms before. We discarded that version.

The final application comparison uses seconds in fresh processes,
alternating order starting with the baseline, candidate and SBCL.
CL-JSON used CPUs 0 and 1. YASON used CPUs 2 and 3. Other validation
jobs ran concurrently.

| Workload | Pair | 86f349ee | 33180ea8 | SBCL |
| --- | ---: | ---: | ---: | ---: |
| CL-JSON | 1 | 15.3094 | 15.0793 | 2.1672 |
| CL-JSON | 2 | 13.8015 | 13.2206 | 2.1246 |
| CL-JSON | 3 | 19.6483 | 14.3007 | 1.7815 |
| CL-JSON | 4 | 13.9207 | 13.4437 | 1.7578 |
| YASON integers | 1 | 3.7229 | 2.5207 | 0.0460 |
| YASON integers | 2 | 2.4311 | 2.4536 | 0.0460 |
| YASON integers | 3 | 2.3835 | 3.2998 | 0.0840 |
| YASON integers | 4 | 3.1933 | 2.7653 | 0.1000 |
| YASON decimals | 1 | 1.1988 | 1.0986 | 0.0580 |
| YASON decimals | 2 | 0.9968 | 1.0673 | 0.0520 |
| YASON decimals | 3 | 1.0051 | 1.0330 | 0.0510 |
| YASON decimals | 4 | 1.0463 | 1.0320 | 0.0530 |

| Workload | Faster pairs | Before | After | SBCL | After / SBCL | Gap closed |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| CL-JSON | 4/4 | 14.6150 | 13.8722 | 1.9531 | 7.10× | +5.87% |
| YASON integers | 2/4 | 2.8122 | 2.6430 | 0.0650 | 40.66× | +6.16% |
| YASON decimals | 2/4 | 1.0257 | 1.0502 | 0.0525 | 20.00× | -2.51% |

CL-JSON improved in all four pairs. The median paired saving was
0.529 seconds. The difference of medians was 0.743 seconds. The
19.65-second baseline and variable SBCL times show substantial
load variation. Separate TIME runs allocated 1,876,081,744 bytes
on both builds. YASON split both comparisons. Its median process
CPU time moved from 2.485 to 2.472 seconds for integers and from
1.062 to 1.072 seconds for decimals. Neither supports a clear win.

Before the change, 23 of the 2,908 stacks containing RUN had
pop_value with SUBSEQ as the innermost Lisp caller. Projecting
that share onto the baseline median gives about 0.12 seconds in
that helper alone. This excludes keyword dispatch and repeated
bounds checks. Afterward, none of 4,761 RUN stacks showed this
combination and 59 still showed pop_value elsewhere. The profile
confirms the targeted path disappeared from the samples. Incomplete
stack walks and shared load limit attribution of the remaining gain.

## WRITE-CHAR and the string output buffer

SBCL 2.6.10 on Linux x86-64 has a 306-byte WRITE-CHAR dispatcher.
Disassembling the actual character output function of a warmed
string stream shows a 148-byte routine. When there is room, it
updates the two counters and writes the character directly. Its
one call obtains a new buffer on the full path.

```lisp
(disassemble 'write-char)
(let ((s (make-string-output-stream)))
  (write-char #\A s)
  (disassemble (sb-impl::string-output-stream-cout s)))
```

In e6c01cd6, the T2 %WRITE-CHAR recorded during CL-JSON has
3,419 bytes including checks, fallback streams and error paths.
Calls at 0xe8, 0x119, 0x166 and 0x19f read the target, closed
flag, chunks and size. The default sparse archive omitted their
definitions. Commit 3c3732cd retains the definitions without
adding entry counters. T2 emits four guarded field loads with
the original calls available on misses. Code grows to 3,631
bytes. The predicate, buffer management and setters still cost
work. Function sizes alone cannot predict the speedup.

Run `target/release/egcl < bench/characters/write.lisp` with
EGCL_PERF_JITDUMP set to a fresh file per process. Repeat with
EGCL_AUTO_T2=0 for the T1 control. SBCL uses --noinform
--no-userinit --no-sysinit --non-interactive --load. The test
warms the stream, then measures five rounds of 1,048,576 writes
per case including draining the stream and checking each length.
The last buffer contents and empty stream are checked in each
round. Results below are median elapsed / CPU ns per character
on shared CPUs 2 and 3. SBCL entries show elapsed only.

| Build in run order | ASCII 256 | Greek lambda 256 | ASCII 8 |
| --- | ---: | ---: | ---: |
| Before | 51.97 / 50.82 | 61.37 / 50.34 | 65.93 / 64.64 |
| After | 52.80 / 46.24 | 52.42 / 45.49 | 61.78 / 60.21 |
| After | 51.14 / 45.70 | 52.33 / 45.17 | 65.16 / 59.84 |
| Before | 66.25 / 50.74 | 61.63 / 50.55 | 73.16 / 65.00 |
| SBCL | 8.58 | 8.58 | 9.54 |
| Before T1 only | 86.90 / 61.31 | 67.88 / 60.74 | 86.67 / 75.06 |
| After T1 only | 67.02 / 57.26 | 82.76 / 57.02 | 81.57 / 72.53 |

T2 CPU time fell about 9–10% for 256-character batches. T1 also
varied by several percent despite having no new inline loads.
The remaining elapsed gap for long batches is roughly sixfold.

Four fresh process pairs per workload alternated order, with the
original first. Each build won two elapsed pairs in every workload.
CL-JSON used CPUs 0 and 1 and process CPU ticks around GO and
BENCH-DONE. YASON used CPUs 2 and 3 and Lisp TIME. Medians in seconds.

| Application | Before elapsed | After elapsed | Before CPU | After CPU | SBCL elapsed |
| --- | ---: | ---: | ---: | ---: | ---: |
| CL-JSON | 14.8856 | 14.3095 | 13.420 | 13.275 | — |
| YASON integers | 3.2652 | 3.2612 | 2.497 | 2.462 | 0.0625 |
| YASON decimals | 1.2263 | 1.2570 | 1.070 | 1.067 | 0.0630 |

CL-JSON used less CPU in all four pairs. The 1.1% median CPU
saving is much smaller than the isolated loop improvement. This
two-build CL-JSON check did not include SBCL. Shared host variation
precludes a firm application elapsed-time claim.

### Guarded structure writes and cumulative checkpoint

The x86-64 linked T2 body of %WRITE-CHAR grew from 3,631 to 4,186
bytes between 3c3732cd and d989c990. Three more callable guards
cover direct field stores with GC barriers. In write.lisp on CPUs 2
and 3, the two runs before the change took 45.59 and 45.99 CPU ns
per ASCII character in batches of 256. The two runs after took 42.58
and 42.54. Elapsed medians went the other way, from 49.36 and 53.51
to 55.76 and 56.05 ns. SBCL took 6.68 elapsed ns. Order was before,
after, after, before. %REMHASH-UNLOCKED also gained two guards.
A separate insert/remove loop showed mixed results across CPU pairs.

The setter change alone produced no clear application gain. In four
alternating pairs CL-JSON median elapsed time rose from 15.6834 to
16.5099 seconds and process CPU time went from 13.38 to 13.40.
YASON integer CPU time went from 2.450 to 2.479 seconds and decimal
CPU time stayed at 1.072 seconds.

[Combined changes since eeef5066](json-goal.svg) measured separately
in fresh processes with default tiering. Each row reports median seconds
over four runs per build, reversing the three-build order every run.
Other validation jobs shared this Linux x86-64 machine. CL-JSON used
CPUs 2 and 3 with process ticks around GO through BENCH-DONE. YASON
used Lisp TIME on CPUs 8 and 9 for integers and strings and 10 and 11
for decimals. Compare only within rows.

| Workload | eeef5066 elapsed | d989c990 elapsed | SBCL 2.6.10 elapsed | eeef5066 CPU | d989c990 CPU |
| --- | ---: | ---: | ---: | ---: | ---: |
| CL-JSON | 22.2902 | 14.1455 | 1.8809 | 21.295 | 13.340 |
| YASON integers and strings | 7.6061 | 6.3094 | 0.1575 | 5.098 | 4.140 |
| YASON decimals | 5.8908 | 3.3799 | 0.1540 | 3.131 | 1.864 |

All twelve elapsed comparisons favored d989c990. CL-JSON used 36.5%
less elapsed time, still 3.0004 seconds above the halfway target and
7.5 times SBCL. In a separate 499 Hz user CPU profile of d989c990,
2,775 stacks included BENCH-APP::RUN. Of those, 190 included
%OBSERVE-RECEIVER, 117 included %APPLICABLE-METHODS and 159 included
%WRITE-CHAR. These inclusive counts can overlap and exclude samples
where unwinding did not reach RUN.

### Class lookup and stream checks during FORMAT

Two consecutive changes affected the cost of printing JSON numbers.
All comparisons below used Linux x86-64 on a busy shared machine,
four fresh process pairs reversing order each time, default tiering,
and medians. CPU includes background workers. CL-JSON measured
process ticks between GO and BENCH-DONE on CPUs 0 and 1. YASON used
Lisp TIME on CPUs 2 and 3 for integers and strings.

First, e7a880a9 indexed the initial primitive class identities used by
receiver profiling. Rebinding a name invalidates its slot. Compared
with bfeda7a6, CPU for 1.2 million mixed generic calls fell from
265.8 to 204.2 ms. CL-JSON CPU fell from 12.740 to 12.540 seconds.
Elapsed fell from 15.958 to 14.757 seconds with two wins per build.
The x86-64 T1 body of %OBSERVE-RECEIVER grew from 17,160 to 17,568
bytes. The direct FIND-CLASS child disappeared from its sampled stacks.

A 499 Hz user CPU profile of e7a880a9 still showed OPEN-STREAM-P
in 283 of 5,646 stacks containing BENCH-APP::RUN. Most went through
WRITE-JSON-NUMBER, FORMAT and %MID-LINE. The two FORMAT paths each
check line position. In a separate count, 10,000 calls to
`(format s "~d" 42)` on a warmed string output stream advanced
`(egcl-ext:generic-receiver-profile-count 'open-stream-p)` by 10,000.
Checking the built-in output stream's closed flag directly reduced
that delta to zero. Both runs emitted another 20,000 characters.

The sampled share suggested up to 0.63 CPU seconds could be saved.
The observed CL-JSON median CPU saving was 0.49 seconds. No stack
among 5,276 sampled RUN stacks contained OPEN-STREAM-P afterward.
The sample proportions exclude stacks where unwinding missed RUN.

| Workload | Before elapsed | After elapsed | Before CPU | After CPU |
| --- | ---: | ---: | ---: | ---: |
| CL-JSON (s) | 14.015 | 14.337 | 12.515 | 12.025 |
| YASON (s) | 2.853 | 3.219 | 2.443 | 2.233 |
| FORMAT lines (ms) | 462.44 | 298.23 | 185.92 | 117.97 |

Both applications used less CPU in every pair. CL-JSON elapsed
improved in three pairs and YASON in one. Neither median elapsed
time improved. YASON allocated 354,967,968 bytes per sample, down
30,720,000 bytes. FORMAT lines allocated 34,480,064 bytes, down
5,120,000. Run the checked line-position probe with

```sh
target/release/egcl <bench/characters/format-lines.lisp
sbcl --noinform --no-userinit --no-sysinit --script bench/characters/format-lines.lisp
```

It warms 50,000 calls then checks all characters in five timed
20,000-call samples. EGCL results use the median of the four process
medians on CPUs 4 and 5. A separate SBCL 2.6.10 process had a 4 ms
elapsed median with samples ranging from 2 to 10 ms.

### Cumulative checkpoint at ef5ba028

[Elapsed time chart](json-ef5ba028.svg) · [All 36 measurements in run order](json-ef5ba028.csv)

Each workload ran in four groups of fresh processes. The first group
ran eeef5066, ef5ba028 and SBCL 2.6.10 in that order. The order reversed
each group. Both EGCL builds used default tiering. The host was running
concurrent validation jobs. All twelve elapsed comparisons favored
ef5ba028 over eeef5066. Medians are in seconds.

| Workload | eeef5066 elapsed | ef5ba028 elapsed | SBCL elapsed | eeef5066 CPU | ef5ba028 CPU |
| --- | ---: | ---: | ---: | ---: | ---: |
| CL-JSON | 26.8338 | 14.1677 | 2.2465 | 21.500 | 11.950 |
| YASON integers and strings | 9.7601 | 6.9489 | 0.1585 | 5.181 | 3.725 |
| YASON decimals | 6.1861 | 3.0980 | 0.1580 | 3.137 | 1.579 |

CL-JSON used CPUs 2 and 3. Process ticks around GO through BENCH-DONE
give a 44.4% CPU reduction. Elapsed time fell 47.2%, leaving 0.751 s
to reach half the original time. EGCL still took 6.3 times as long as
SBCL. The original elapsed times varied from 23.85 to 28.85 seconds,
so repeat the comparison on a quiet host before claiming the milestone.
YASON used Lisp TIME on CPUs 8 and 9 for integers and strings and
10 and 11 for decimals. The CSV leaves SBCL YASON CPU times blank
because the timing harness extracted only elapsed time for those runs.

### String output through 4e2bc06a

[All process medians in run order](write-4e2bc06a.csv) cover two
separate comparisons on CPUs 0 and 1. Each used four groups of fresh
processes in alternating order. Run `bench/characters/write.lisp` on
standard input for EGCL and with `--script` for SBCL. Each process
warms the loop, checks the contents and drain behavior, and times five
batches of 1,048,576 characters per shape. The table gives median
nanoseconds per ASCII character in batches of 256. Host frequency
varied markedly between runs. Compare within each row only.

| Change | Before | After | SBCL 2.6.11 | Faster pairs |
| --- | ---: | ---: | ---: | ---: |
| Record each chunk's start once (d7c4320a to ab373a14) | 36.67 | 24.97 | 5.25 | 4/4 |
| Inline a guarded structure test (a820bff2 to 4e2bc06a) | 11.05 | 10.15 | 2.86 | 3/4 |

SBCL's 309-byte WRITE-CHAR dispatcher reaches a 145-byte string
output routine that writes the character and advances counters
without a call on its common path. EGCL's installed T2 WRITE-CHAR
used to call the 191-byte T1 predicate %OUTPUT-P at offset 0xac.
At 4e2bc06a the binding check starts at 0xa0. The tag and layout
checks at 0xb4 and 0xbf let a match skip the call at 0xe7. The
entire body grew from 3,957 to 4,016 bytes including cold paths.

Two runs per build with `perf stat -e cpu_core/instructions/u`
counted the whole write probe including startup. Recording absolute
chunk starts reduced retired instructions from 17.09/16.93 billion
to 12.79/12.81 billion. Looking up line state on demand at 786751ad
reduced that to 11.75/11.74 billion. The separate FORMAT lines probe
rose from 9.747 to 9.771 billion. YASON integers rose from 1.74 to
1.78 seconds and CL-JSON improved in two of four pairs for that
change. In the later predicate comparison the write probe fell from
11.96/11.97 to 11.61/11.64 billion instructions. CL-JSON cycles
improved in one of two pairs. These small comparisons establish
less work for the writer. They leave the individual application
effects uncertain.

### Cumulative checkpoint at 4e2bc06a

[Elapsed time chart](json-4e2bc06a.svg) · [All 81 measurements in run order](json-4e2bc06a.csv)

The median time for five CL-JSON round trips fell **50.6%**, from
10.5283 to 5.1982 seconds. There is little margin. Across the 21
matched groups the median reduction was **49.3%**, with a 95%
bootstrap interval of 47.1–50.7%. CPU time fell 47.0% from 10.88
to 5.77 seconds. The elapsed result closes 54.7% of the original
difference with SBCL 2.6.11 (0.7843 seconds). Reaching twice SBCL's
time would require another 3.63 seconds off this run.

The independent YASON integer and string encoder improved in all six
groups. The elapsed medians fell from 1.5040 to 1.0870 seconds (27.7%)
and CPU medians from 1.6005 to 1.1972 seconds. The paired reduction
was 27.7% with a wide bootstrap interval of 6.6–41.2%. SBCL took
0.018 seconds, leaving a 60.4× gap. SBCL CPU and memory data for
YASON were unavailable. Blank cells in the CSV represent missing data.

These measurements used an Intel Core Ultra 7 255H on Linux x86-64
with CPUs 2 and 3, rebuilt default EGCL binaries and SBCL 2.6.11-2.fc44.
We held back the heavy validation jobs during this run. Each group
used three fresh processes. CL-JSON randomized order with seed 5066.
YASON reversed order each group and timed the three encodes in
`bench/dispatch/yason.lisp` with Lisp TIME (YASON 0c84b29a and
trivial-gray-streams e3c67554). Intervals resample whole time ratios
10,000 times with replacement. Reproduce the CL-JSON comparison with
the two executables and a new output directory.

```sh
taskset -c 2,3 python3 bench/apps/paired.py "$original" "$candidate" "$new_directory"
```

A separate three-run check with validation active gave 4.744 and
0.744 seconds for EGCL and SBCL. Both phase diagnostics passed.

### Where the writer spends instructions

[Four alternating groups](write-phases-4e2bc06a.csv) at 4e2bc06a on
CPUs 0 and 1 split the append and drain phases. These are application
thread user instructions per character on Intel performance cores.

| Phase | EGCL | SBCL 2.6.11 |
| --- | ---: | ---: |
| Visit streams with zero writes | 0.75 | 0.24 |
| Append, including growth | 358.64 | 82.65 |
| Drain | 57.08 | 1.97 |

Appending accounts for 83% of the extra instructions. The empty control
is shown on the same denominator and has not been subtracted. This
probe warms and reuses 4,096 streams, writes 256 characters to each,
then drains all streams. Retaining all outputs until the content check
changes cache and GC behavior compared with draining a single stream
repeatedly. Do not use these counts to apportion the earlier timings.

```sh
taskset -c 0,1 python3 bench/characters/write-phases.py "$new_directory"
```

The Lisp code waits inside one invocation so the REPL does not compile
a new form between phases. Each count includes the synchronization
overhead. The CSV divides all counts by 1,048,576. The output directory
also contains the original perf stat files and Lisp logs.

In SBCL's string callback the first three loads fetch the index, buffer
and total size. A capacity check branches to buffer growth. In the
common case it increments both counters and writes the character.
EGCL's T2 writer first checks the predicate and four accessor bindings.
For example, at offsets 0x128 and 0x18e it checks the same layout 0x57
before reading target and closed. The stream argument is optional and
the compiler shares checks only for required arguments. EGCL also
loads the current chunk from a list, subtracts its start and checks the
buffer length. Updating the total size checks the setter binding and
layout. The tagged integer skips marking the GC card. Installing a new
chunk is a separate store on the growth path.

### Sharing a layout check and writing directly to a buffer

[Phase chart](writer-f01d8da1.svg) · [All 72 counter rows](writer-f01d8da1.csv)

The three four-group comparisons used the probe above. The first two
used CPUs 0 and 1 and the last used 2 and 3. Each SBCL comparison
gave the same instruction counts to two decimals. These are medians
per character. Tiny variations in wrapper overhead are included.

| Implementation | Append | Drain | Sum |
| --- | ---: | ---: | ---: |
| EGCL 4e2bc06a | 358.64 | 57.08 | 415.72 |
| EGCL a1fcf6e9 | 334.34 | 57.14 | 391.49 |
| EGCL f01d8da1 | 251.51 | 51.40 | 302.90 |
| SBCL 2.6.11 | 82.65 | 1.97 | 84.62 |

At a1fcf6e9 the installed T2 writer checks the saved stream at entry.
The full argument count skips the default initializer. A zero placeholder
for an omitted argument takes the T1 exit, which still has the original
count. One layout comparison at offset 0x94 covers the predicate, field
reads and stores. The seven binding checks remain. At f01d8da1 the
stream holds the current simple string, capacity and cursor directly.
Growth moved into a separate routine. SBCL still uses fewer checks and
reaches its character store with much less register and stack traffic.

Two paired whole-process write probes at a1fcf6e9 and f01d8da1 retired
11.34/11.32 and 9.59/9.45 billion instructions. Cycles fell from
2.09/2.09 to 1.90/1.85 billion. ASCII elapsed medians at width 256 rose
from 9.78 to 12.59 ns on CPUs 2 and 3. Process medians in group order
were 18.86, 9.65, 9.50, 9.90 before and 8.23, 16.94, 17.05, 8.19 after.
Clock speed varied sharply during concurrent validation.

CL-JSON retired 62.61/63.09 billion instructions before and 61.80/61.99
after. Four alternating elapsed pairs split for both CL-JSON (5.66 to
5.69 seconds) and YASON integers (1.16 to 1.19). A diagnostic round
allocated 15.21 MB more in total. The smaller writer has a measurable
cost for short-lived streams. These data support a reduction in work
for repeated writes. The application timings remain inconclusive.

### CL-JSON work by change through ccbf2560

[Instruction and cycle chart](work-ccbf2560.svg) · [All 20 counter rows](work-ccbf2560.csv)

Character comparisons saved the most cycles of the five changes.
In READ-JSON-NUMBER-TOKEN a range test executes once per digit.
In PARSE-NUMBER the parser also compares characters ignoring case.
With dcd7ebec, 43 of 4,276 CPU samples included CHAR<=, 68 included
CHAR-EQUAL and 28 included CHAR=. Of all samples, 789 had just a leaf
and thread name and 19 had an unmapped leaf. These caller counts can
miss work when unwinding stops early.

Run the separate mixed-character probe with

```sh
target/release/egcl <bench/characters/relations.lisp
sbcl --noinform --no-userinit --no-sysinit --non-interactive \
  --load bench/characters/relations.lisp \
  --eval "(mapc #'disassemble '(in-range same-case exact))"
```

After 40,000 warmup iterations, two million iterations allocated
128,000,000 bytes at dcd7ebec and zero at cd3346e9 and SBCL 2.6.11.
One instrumented run per EGCL build took 221 and 57 ms, respectively.
SBCL took 16 ms. Those single timings are illustrative. SBCL's 51-byte
IN-RANGE checks the tag and compares the code with both limits. EGCL
originally called the 563-byte T1 CHAR<= wrapper and constructed two
cons cells. The compiler now checks codes directly and reuses the
middle code. The caller grew from 306 to 829 T1 bytes. In the JSON
diagnostic, decode allocation per round fell from 129,257,056 to
112,828,944 bytes and encode saved another 1,280,000 bytes.

| Build | Record creation (bytes) | Encode (bytes) | Decode (bytes) |
| --- | ---: | ---: | ---: |
| f01d8da1 | 21,904,016 | 197,026,720 | 129,257,056 |
| b508d3eb | 19,664,016 | 192,851,024 | 129,257,056 |
| dcd7ebec | 19,664,016 | 153,331,024 | 129,257,056 |
| cd3346e9 | 19,664,016 | 152,051,024 | 112,828,944 |
| ccf3b64a | 19,664,016 | 151,091,344 | 112,828,944 |

These are steady diagnostic rounds. Checking IDs used 640,000 bytes
throughout. At dcd7ebec, literal fixed-point output bypassed the
dynamic parser. A single conversion supplies a fresh string that can
go straight to the destination. The YASON decimal probe's four elapsed
pairs in seconds were 0.885/0.549, 0.778/0.577, 0.752/0.654 and
0.766/0.672. SBCL took 0.111, 0.043, 0.060 and 0.044. Reusing the
decoded sign at ccf3b64a also removed a T2 exit in FLOAT-SIGN.
YASON decimals then won three pairs against cd3346e9, with one
regression from 0.642 to 1.020 seconds under concurrent load.

The chart compares each build with its immediate implementation
predecessor. For each pair, load the standard bench/apps JSON workload
in fresh processes using the default tiering policy. Attach perf stat
to the process after BENCH-READY, then count user-mode core cycles,
instructions, branches and branch misses from just before GO through
BENCH-DONE. The second pair reverses order. Counts include compiler
work. The two pairs help identify work saved while verification runs
on other CPUs. Separate elapsed trials are needed to quantify speed.

### Verified 50% checkpoint at ccbf2560

[Elapsed time chart](json-ccbf2560.svg) · [All 81 samples in run order](json-ccbf2560.csv)

Five CL-JSON round trips took **5.0447 seconds** at ccbf2560, down
54.65% from 11.1230 at eeef5066. The new build was faster in all
21 randomized groups. The median paired reduction was 54.64% with
a 95% bootstrap interval of **52.12–57.02%**. CPU time fell from
11.87 to 5.76 seconds. Median peak RSS increased by 1.6 MiB from
348.1 to 349.7 MiB. SBCL used 132.8 MiB at peak.

SBCL took 0.9218 seconds. EGCL closed 59.58% of the original time
difference and still took **5.47×** as long. Reaching twice SBCL's
time on this workload requires another 3.20 seconds of savings.

The independent YASON integer and string encoder improved in all six
groups. Elapsed medians fell 39.77% from 1.2948 to 0.7799 seconds,
with a paired reduction of 39.95% (95% interval 30.94–44.20%).
CPU medians fell from 1.3681 to 0.8578 seconds. SBCL took 0.021
seconds, leaving a 37.14× gap. SBCL CPU and memory for YASON were
unavailable. Empty CSV fields indicate missing measurements.

The machine, dependencies, affinity, warmup, sampling and bootstrap
procedure match the 4e2bc06a comparison above. We finished the
previous preview tests before starting the new groups. Both workloads
ran without concurrent builds. Machine speed varied between sessions,
so compare each candidate with the controls in its own groups.

### Comparing string keys in blocks

Run [equal.lisp](equal.lisp) through the ordinary REPLs. The six
timed sections alternate between an equality check with a last-character
miss and a successful lookup with a distinct, equal string. Inputs
have four ASCII, nine mixed or 128 non-ASCII characters. Use the
same file with SBCL and disassemble EQUAL and SB-KERNEL:STRING=*.
SBCL reaches memcmp for equal-width spans. At ccbf2560 the installed
T1 EQUAL was 4,100 bytes with 16 static calls. Checking simple strings
once per span reduced it to 3,029 bytes with 13 static calls.

Four fresh alternating groups on Linux x86-64 CPUs 2 and 3 gave these
medians. Times include warmup only where stated.

| Measurement | ccbf2560 | Block comparison | SBCL 2.6.11 |
| --- | ---: | ---: | ---: |
| Process instructions including warmup, billions | 15.10 | 7.28 | 1.84 |
| Process cycles including warmup, billions | 2.70 | 1.58 | 0.28 |
| Four-character EQUAL batch, ms | 62.6 | 37.5 | 18 |
| Four-character lookup batch, ms | 69.5 | 75.2 | 17 |
| Nine-character EQUAL batch, ms | 59.9 | 20.9 | 8 |
| Nine-character lookup batch, ms | 47.9 | 43.5 | 8 |
| 128-character EQUAL batch, ms | 79.7 | 2.7 | 1 |
| 128-character lookup batch, ms | 56.7 | 16.4 | 1 |

The short lookup regressed. The independent hash application improved
in all four pairs, with elapsed seconds of 0.2902/0.2407, 0.2687/0.2417,
0.2642/0.2552 and 0.2621/0.2419. SBCL took 0.0668, 0.0665, 0.0677
and 0.0668 seconds. CL-JSON took 6.2025/5.4380, 5.2327/5.2796,
5.6024/4.3106 and 5.5929/5.2177 seconds. SBCL took 0.8249, 1.1512,
0.9728 and 0.8018 seconds. In two separate CL-JSON counter pairs
cycles fell only from 18.91/19.17 to 18.85/19.06 billion. The timings
are too variable to establish a CL-JSON speedup from this change.

### Signed comparison, shifts and division at c7e12a8a

[Application counters](numeric-c7e12a8a.svg) · [18 observations](numeric-c7e12a8a.csv)

On Linux x86-64, each application ran in fresh processes on CPUs 2 and 3
in the order fb7ac9ea, c7e12a8a, SBCL 2.6.11 and then in reverse.
Perf counted user instructions and cycles from BENCH-READY through
BENCH-DONE. The table compares the arithmetic means of the two groups.
Validation ran on separate cores. These small samples measure work.
Clock variation and concurrent load limit timing conclusions.

| Application | Instructions | Cycles | New instructions / SBCL | New cycles / SBCL |
| --- | ---: | ---: | ---: | ---: |
| CL-JSON | −3.83% | −2.84% | 6.10× | 6.75× |
| CL-PPCRE | −13.69% | −8.55% | 12.75× | 15.87× |
| Babel | −33.23% | −36.73% | 21.90× | 17.64× |

At fb7ac9ea, 997 Hz application profiles put %LESS on 131 of 5,955
CL-JSON stacks, 116 of 2,045 CL-PPCRE stacks and 257 of 1,515 Babel
stacks. Babel had %ASH on 435 stacks. These inclusive counts overlap.
SBCL compares machine integers directly. EGCL's T1 %LESS checked
both signs, subtracted and called %PLUSP. Reusing the existing signed
comparison reduced the body from 1,074 to 411 bytes in 6dd95fde.

In 5a106125 the runtime checks whether the shift fits before building
an arbitrary-precision integer. For a masked six-bit field shifted
left by six, SBCL uses SHL. In 8b7c0849 T1 uses a checked IMUL with
a generic fallback. This grows that caller from 594 to 740 bytes,
but skips the 4,212-byte %ASH on the common path. In isolation CL-PPCRE
retired 1.53% more instructions with flat cycles for this change.

SBCL's generic TRUNCATE contains IDIV. In c7e12a8a EGCL uses IDIV
for signed fixnums and reconstructs the remainder with a product
and subtraction. This removes the recursive %NEGATIVE-DIVIDE routine.
Primitive version 74 requires rebuilding images and FASLs.

### Application work at 7cc66c7b

[Application counters](numeric-7cc66c7b.svg) · [18 observations](numeric-7cc66c7b.csv)

The next two reversed groups used c7e12a8a, 7cc66c7b and SBCL 2.6.11
under the same counter protocol. The changes cover PROGV, integer
shifts and printing, string hashing, stream copies and string spans.

| Application | Instructions | Cycles | New instructions / SBCL | New cycles / SBCL |
| --- | ---: | ---: | ---: | ---: |
| CL-JSON | −4.29% | −3.82% | 5.80× | 6.53× |
| CL-PPCRE | −3.80% | −3.81% | 12.23× | 14.93× |
| Babel | −17.61% | −26.86% | 18.05× | 13.47× |

The allocation probe around the standard CL-JSON RUN at c7e12a8a and
dea29b03 recorded 1,421,123,824 and 1,347,523,264 bytes respectively
in each pair. GC time rose from 864 and 882 ms to 895 and 895 ms.
The short PROGV path saves allocation. Its cycle change was under 1%.

For STRING=, a separate probe used equal substrings at offset two and
a mismatch at the first character, with lengths 6, 21 and 256. It ran
250,000, 100,000 and 10,000 pairs respectively. Counters started after
5,000 warmup pairs at length 6 and covered the application thread.
Across two reversed groups, 78ff0b64 averaged 1,714 million instructions,
the block comparison alone used 1,142 million and 7cc66c7b used 957
million. SBCL used 99 million. Whole-process counts include compiler
startup and verification and overstate the gap for this short probe.
In isolated CL-JSON comparisons, both string span changes increased
instructions by 0.07% each.

### Earlier input promotion, numeric helpers and sparse GC sweeps

[Application counters](numeric-b19580ab.svg) · [18 observations](numeric-b19580ab.csv)

Two reversed groups compared 7cc66c7b, b19580ab and SBCL 2.6.11
using the same application phase counters on CPUs 2 and 3. Validation
was running on other CPUs. These measurements include promotion during
the first run. They do not establish a change in elapsed time.

| Application | Instructions | Cycles | New instructions / SBCL | New cycles / SBCL |
| --- | ---: | ---: | ---: | ---: |
| CL-JSON | +0.39% | +0.47% | 5.82× | 6.41× |
| CL-PPCRE | +0.24% | −0.60% | 12.24× | 14.47× |
| Babel | −7.39% | −9.96% | 16.67× | 11.38× |

Babel benefited most from promoting sustained bit operations. In a
separate comparison of 4b2b0bc5 and d3b699a3, five numeric helpers
reached T2. After two warmup runs, application thread cycles per run
fell from 2.23 billion to 1.89 billion over two groups of three runs.
SBCL used 0.15 billion.

In a ten-decode profile at 956e4774, PEEK-CHAR reached T2 only 212 ms
before the end of a 7.13 s recording. Lowering input heat to 131072
moved the sampled work to T2. Five repeated decodes after two warmups
used 2.38% fewer instructions across two pairs, with split cycle results.
The combined changes above leave CL-JSON slightly more expensive.

### FORMAT, frame loads, MAPCAR, promotion capacity and branches

[Application counters](numeric-1aa11c72.svg) · [18 observations](numeric-1aa11c72.csv)

Two reversed groups on CPUs 2 and 3 compared b19580ab, 1aa11c72
and SBCL 2.6.11 with the same first-run protocol. Other CPUs ran
validation. CL-JSON cycles fell in both groups. CL-PPCRE split, with
28.29 billion instructions in the first new run and 27.29 billion
in the second.

| Application | Instructions | Cycles | New instructions / SBCL | New cycles / SBCL |
| --- | ---: | ---: | ---: | ---: |
| CL-JSON | −4.23% | −5.18% | 5.57× | 6.15× |
| CL-PPCRE | +1.64% | −0.28% | 12.42× | 14.55× |
| Babel | −1.39% | −2.10% | 16.48× | 11.61× |

At c819dcad, the CL-JSON application profile showed 220 samples
in T1 RASSOC-EQ out of 7,763. Eight internal functions filled the
shared promotion slots. Extending that allowance to 16 admitted
RASSOC-EQ in both subsequent comparison runs and cut CL-JSON
cycles by 1.52% in isolation. The final eight slots remain reserved
for applications. At 1aa11c72, T1 RASSOC-EQ accounted for 63 samples
out of 6,908. The runtime control handler led with 282 samples.

SBCL's 78-byte RASSOC-EQ compares its cursor with NIL directly.
The EGCL T1 scan at c819dcad built a Boolean in a stack slot and
tested it again. Lowering negative conditions as branches removed
43 bytes from the 896-byte scan. A separate DOLIST rewrite reduced
it further to 758 bytes but increased cycles across all three
applications, so the measurements above exclude that rewrite.

### Instance allocation, dynamic scopes and T1 reads at be4dd948

[Chart](numeric-be4dd948.svg) · [All 18 counter rows](numeric-be4dd948.csv)

The two groups ran in opposite order on CPUs 0 and 1 with automatic
promotion. Counters start after the application signals readiness.
The table shows means in billions on Linux x86-64. Other validation
ran on separate cores. These counts measure work. Elapsed time and
memory need a separate comparison.

| Application | 1aa11c72 cycles | be4dd948 cycles | Change | Instruction change | Cycles vs SBCL 2.6.11 |
| --- | ---: | ---: | ---: | ---: | ---: |
| CL-JSON | 17.273 | 16.616 | −3.80% | −2.65% | 5.85× |
| CL-PPCRE | 7.720 | 7.621 | −1.28% | −2.43% | 13.93× |
| Babel | 2.002 | 1.997 | −0.22% | −0.53% | 11.33× |

Instance allocation now checks known sizes without reinserting them
and clears only padding before filling a reused block. PROGV still
evaluates both lists. An empty names list needs no control record.
SBCL tests for NIL in the caller. EGCL formerly called a validator
and entered the runtime twice even when there was nothing to bind.

To isolate that case, use the loop in `bench/packages/progv.lisp`
with both lists NIL and the outer value and restoration check set
to 1. Four alternating groups gave median costs of 68.4 ns per
iteration before e52dd5ed, 17.6 ns after and 5.5 ns on SBCL. The
loop includes a special read and addition. SBCL reads a thread slot
and conditionally selects the global word. At 6bf1e107 EGCL T1
checks keyword adoption and the cached symbol identity in the
caller. Each inline site adds 75 bytes. The T2 reader's share of
CL-JSON samples fell from 109/6908 at 1aa11c72 to 44/7420, though
CL-JSON cycles rose 1.07% in the isolated two-pair comparison.
PPCRE cycles fell 0.97% and Babel cycles rose 0.63% in that test.

T1 can now pass a literal directly from RAX to the next operation.
An earlier experiment also forwarded computed values. After callee
redefinition the runtime restored stack slots alone and the caller
read a stale register. The retained version can reconstruct RAX by
repeating a literal load. Copies still read their source normally.

### Buffered writer at 8a7ec072

[Phase chart](writer-8a7ec072.svg) · [All 36 rows](writer-8a7ec072.csv)

The T2 writer used to clear seven local slots on entry. Its generic
fallback looked up a dynamic stream and allocated a one-character
string. Moving that fallback into a helper lets the compiler record
which slots the collector needs at each call. The remaining checks
still cover accessor redefinition, stream state and buffer bounds.
The installed T2 body shrank from 1,734 to 1,367 bytes.

These are medians per character from four groups on CPUs 0 and 1.
Each group ran the earlier EGCL, the candidate and SBCL, reversing
the order on alternate groups. The workload and counters are from
`write-phases.py`, with both EGCL binaries included in every group.

| Build | Append instructions | Drain instructions | Append cycles |
| --- | ---: | ---: | ---: |
| be4dd948 | 248.42 | 40.62 | 36.04 |
| 8a7ec072 | 240.54 | 40.56 | 34.06 |
| SBCL 2.6.11 | 82.65 | 1.97 | 12.62 |

The new writer used 3.2% fewer append instructions. In two reversed
application pairs CL-JSON used 0.88% more cycles, PPCRE 0.04% fewer
and Babel 2.29% fewer. This establishes a smaller cost per append.
The CL-JSON change was inconclusive.

### Integer identities and fixed argument counts at f0b5bac3

[Chart](numeric-f0b5bac3.svg) · [All 18 counter rows](numeric-f0b5bac3.csv)

Two groups on Linux x86-64, CPUs 2 and 3, used fresh processes in
forward and reverse order. Counters cover the first validated request
after setup, including worker threads. Other cores were running tests.
These are means of hardware counts, with no elapsed-time claim.

| Application | 8a7ec072 cycles | f0b5bac3 cycles | Change | Instruction change | Cycles vs SBCL 2.6.11 |
|---|---:|---:|---:|---:|---:|
| CL-JSON | 16.873B | 16.478B | −2.34% | −1.60% | 5.61× |
| CL-PPCRE | 7.586B | 6.898B | −9.07% | −7.96% | 12.92× |
| Babel | 1.939B | 1.488B | −23.25% | −23.58% | 8.48× |

Babel assembles code units from bytes. SBCL's UTF-16LE counter uses
two byte loads, shifts and OR in registers. EGCL was calling a Lisp
shift function and two runtime helpers even for a shift by zero.
The new integer checks handle fixnums directly. In a separate
second-request measurement at ac3622a5 the main thread retired
70.57 million near calls, down from [133.04 million](../apps/thread-8a7ec072.csv).
The initializer change alone still retired 133 million after eight
codecs reached T2. In the CL-PPCRE run, binary character inequality
also bypasses the general distinctness check and its temporary list.

### Stack slot reuse at 23f43fb4

[Paired reductions](frames-23f43fb4.svg) · [All 36 counter rows](frames-23f43fb4.csv)

The default Linux x86-64 image now reuses temporary stack slots in
large T1 functions throughout the compiler and library. Previously
only selected library functions got this treatment during image
generation. The bundle shrank by 591,136 bytes.

Six pairs per application alternated execution order against f0b5bac3.
Each run used a fresh process on CPUs 2 and 3, with user counters for
all threads during the first validated request. Other cores ran tests
and builds. Below are medians of the paired changes.

| Application | Cycles | Instructions |
|---|---:|---:|
| CL-JSON | −3.36% | −1.53% |
| CL-PPCRE | −8.90% | −1.77% |
| Babel | −3.24% | −1.23% |

Cycles fell in all 18 pairs. CL-PPCRE instructions increased in three
pairs by 0.34–1.28%. This series isolates the change against the
preceding compiler. The preceding section contains the SBCL control.

### Guarded field access and precise stack maps at e036784d

[Paired changes](access-e036784d.svg) · [All 60 counter rows](access-e036784d.csv)

The default and release images use different compiler configurations.
Compare each row with its own baseline. Each pair reversed the previous
order on CPUs 2 and 3, with tests and builds on other cores. The two-pair
estimates are preliminary.

In warmed CL-JSON branch traces, calls originating in the release
writer fell from 11.47% to 0.02% of sampled calls. The reader accounted
for 6.30% before and had no sampled calls afterward. Guarded field
access cut median release cycles by 5.97% on CL-JSON and 3.39% on
CL-PPCRE. Babel used 0.64% more cycles across six pairs, including one
12.76% increase. The default already optimized hot readers and writers
after promotion. Its CL-JSON cycle reduction was 1.77%.

Precise stack maps then cut default CL-JSON cycles by another 1.79%.
WRITE-JSON-CHARS shrank from 3,030 to 2,937 bytes. SBCL emitted 446
bytes. READ-JSON-STRING-CHAR still cleared 28 stack words on entry.
These counters isolate individual changes. The last 21-group wall
time comparison against SBCL at ccbf2560 showed a 5.47× gap.

### Matched wall times at e036784d

[JSON timings and uncertainty](json-e036784d.svg) · [All 81 observations](json-e036784d.csv)

Linux x86-64, Intel Core Ultra 7 255H, CPUs 2 and 3, automatic T2.
Each observation used a fresh process. Builds and other EGCL tests
were paused. The host was shared. CL-JSON randomized the order in
each group. YASON reversed order on alternating groups.

| Workload | eeef5066 | e036784d | SBCL 2.6.11 | Reduction | EGCL / SBCL |
|---|---:|---:|---:|---:|---:|
| CL-JSON | 12.0424 s | 3.9664 s | 0.9379 s | 67.06% | 4.23× |
| YASON | 1.5990 s | 0.8207 s | 0.0210 s | 48.68% | 39.08× |

CL-JSON was faster in all 21 groups. The median paired reduction
was 66.86% with a bootstrap 95% interval of 65.80–68.01%. Median CPU
time fell from 12.82 to 4.61 seconds. Median peak RSS grew from
346.3 to 353.4 MiB. The candidate closed 72.73% of the original
time gap. Reaching twice SBCL's time requires another 2.09 seconds
of savings. YASON was faster in all six groups, with a paired
reduction of 46.96% and a bootstrap interval of 39.79–58.04%.

These are cumulative changes against eeef5066. The controls also
changed speed between sessions, so the difference from the earlier
ccbf2560 chart cannot isolate the effect of later commits.

### Local result forwarding at 197e92df

[All six pairs per application](joins-197e92df.svg) · [Counter rows](joins-197e92df.csv)

EGCL used to reserve, fill and restore a multiple-value packet even
when a jump led directly to a single result binding. The compiler
now assigns the primary value directly on those edges. Other paths
can still enter with a saved packet. In the sampled Babel decoder
one such path had three runtime calls at offsets 0xfe7, 0x1005 and
0x6da2. Across 216 T1 codec bodies the number of static packet
preparation sites dropped from 395 to 120.

On CPUs 2 and 3 the default build beat e036784d on user cycles in
all six pairs for both Babel and CL-PPCRE. Median reductions were
1.93% and 0.96%. CL-JSON won four pairs and lost two. Its median
cycles fell 0.57% while instructions rose 0.74%. The commit message
rounded individual percentages before computing the median. The
chart uses the full counts. The last wall time comparison above
still puts CL-JSON at 4.23× SBCL.

### CL-JSON collection frequency

[Time and peak memory](nursery-197e92df.svg) and
[all five groups](nursery-197e92df.csv) compare the standard CL-JSON
workload in fresh processes on CPUs 2 and 3 of a Core Ultra 7 255H.
The timed interval starts after loading and ends at BENCH-DONE.
Peak resident memory includes setup and ends before the idle collection.
Each group includes all five settings in the recorded order.

The default executable is 197e92df. For the two experimental settings,
vary the 4 MiB minimum in ConsSpace::compiler and the 8 MiB
COMPILER_NURSERY budget together, including the Eden capacity and Grove
grace interval derived from that budget. The probe selected these values
at process startup and left promotion budgets unchanged. The two spaces
can trigger collection independently. SBCL 2.6.11 uses a 1 GiB dynamic
space. For the smaller setting, set SB-EXT:BYTES-CONSED-BETWEEN-GCS
to 8388608 after setup. Leave dynamic space unchanged.

EGCL TIME measures pauses in the invoking heap. SBCL uses the change
in SB-EXT:*GC-REAL-TIME* and counts after-GC hooks. A separate EGCL
trace counted pauses across heaps, so the CSV omits that count.
CPU seconds cover all threads. Allocation counters are implementation
specific. Subtracting reported GC leaves a median 3.276 s on default
EGCL versus 0.819 s on default SBCL. Background work can overlap the
timed interval. The 32 + 64 MiB setting ranged from 2.87 to 3.94 s,
so small differences between larger budgets remain uncertain.

### Matched wall times at e7b8832f

[Median times and individual observations](json-e7b8832f.svg) · [All 81 measurements](json-e7b8832f.csv)

Fresh processes on Linux x86-64, Core Ultra 7 255H, CPUs 2 and 3,
automatic T2. These runs reused the eeef5066 binary. Verification
and builds shared the host on CPUs 0 and 1. Compare within groups.
Differences from e036784d do not isolate the effect of any change.

| Workload | eeef5066 | e7b8832f | SBCL 2.6.11 | Reduction | Gap closed | EGCL / SBCL |
|---|---:|---:|---:|---:|---:|---:|
| CL-JSON | 12.2205 s | 4.1308 s | 1.0196 s | 66.20% | 72.22% | 4.05× |
| YASON | 1.8027 s | 0.9070 s | 0.0295 s | 49.68% | 50.51% | 30.75× |

CL-JSON improved in all 21 randomized groups. The median paired
reduction was 66.99% (95% bootstrap interval 64.85–67.59%). Median
CPU fell from 12.99 to 4.79 seconds. Median peak RSS rose by 160 KiB
from 356,328 KiB. Another 2.09 seconds would bring elapsed time to
twice SBCL's. YASON improved in all six alternating groups. The
median paired reduction was 51.30% (95% interval 35.66–63.16%).
See the [matched CL-JSON stacks](../apps/flame-e7b8832f.svg) for
a separate breakdown after warmup.
