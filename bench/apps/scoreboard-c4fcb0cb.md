# Where the extra instructions go on main

20 December 2026 · [Scoreboard method](scoreboard.md) · [Hardware counts and estimates](scoreboard-c4fcb0cb.csv) · [192 individual runs](scoreboard-c4fcb0cb-trials.csv) · [Speed chart](README.md)

**CL-JSON retired 21.70 billion instructions in EGCL and 8.84 billion
in SBCL.** Native helpers account for an estimated 7.10 billion of the
12.86 billion difference. Generated code spent another 2.26 billion on
comparisons and conditional branches and 1.93 billion on stack moves.
Both encoding and decoding need work. No measured warm request took a
speculative exit on the recording thread.

## Retired instructions by location

All counts below are millions per checked workload. The first two columns
are hardware medians. The remaining counts estimate EGCL minus SBCL.
Negative numbers mean less work in EGCL. Unknown includes unresolved
addresses and undecodable instructions. Rounding is to one decimal here.
The integer partitions in the CSV sum to the measured totals.

| Warm program | EGCL | SBCL | Ratio | Native | Stack | Tests | Frames | Other | Unknown |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| fib | 231.9 | 311.3 | 0.74× | 1.5 | -7.0 | 75.5 | -100.7 | 38.1 | -86.8 |
| tak | 486.6 | 494.4 | 0.98× | 2.6 | 129.3 | 90.2 | -125.2 | -41.9 | -62.8 |
| sort | 4,445.9 | 2,584.5 | 1.72× | 27.1 | 722.1 | 1,045.1 | -312.2 | 397.7 | -18.4 |
| hash | 1,617.4 | 854.4 | 1.89× | 602.3 | 182.0 | 88.3 | 10.9 | -108.0 | -12.4 |
| babel | 2,190.5 | 712.5 | 3.07× | 12.1 | 240.7 | 318.7 | -0.8 | 907.3 | 0.0 |
| ppcre | 6,559.0 | 2,162.5 | 3.03× | 2,122.9 | 737.9 | 783.5 | 153.5 | 603.7 | -4.9 |
| json | 21,695.6 | 8,839.1 | 2.45× | 7,103.1 | 1,925.9 | 2,259.9 | 594.5 | 934.1 | 39.0 |
| brightness | 166.0 | 6,179.0 | 0.03× | -1,387.6 | -1,529.8 | -539.5 | -1,293.8 | -1,262.3 | 0.0 |
| mix | 288.3 | 881.8 | 0.33× | 21.1 | 2.6 | -534.8 | 0.9 | -83.2 | 0.0 |
| floats | 1,106.4 | 33.6 | 32.89× | 1,003.8 | 8.1 | 23.2 | 28.2 | 9.5 | 0.0 |
| log | 2,537.2 | 617.8 | 4.11× | 645.8 | 424.3 | 403.4 | 46.0 | 400.0 | 0.0 |
| compression | 5,104.7 | 805.6 | 6.34× | 215.9 | 933.5 | 1,172.0 | 486.1 | 1,493.6 | -2.0 |

| Cold program | EGCL | SBCL | Ratio | Native | Stack | Tests | Frames | Other | Unknown |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| idle | 875.8 | 7.4 | 118.19× | 735.4 | 38.9 | 39.4 | 14.5 | 43.0 | -2.8 |
| compile-alexandria | 4,614.9 | 2,536.0 | 1.82× | 799.4 | 803.2 | 448.9 | -27.5 | 54.9 | 0.0 |
| compile-ironclad | 150,858.7 | 314,038.1 | 0.48× | 50,646.6 | -4,801.7 | -54,937.0 | -43,886.6 | -110,382.5 | 181.7 |
| compile-ppcre | 7,259.0 | 6,465.3 | 1.12× | 742.3 | 880.4 | 163.0 | -444.9 | -550.1 | 3.0 |

The largest ratio among warmed programs is the float recurrence. EGCL
retires about 1.00 billion extra instructions in native code alone,
including about 350 million in arithmetic and 248 million in pair
decoding. Compression and Babel look different. In both, the excess
is predominantly in generated instructions.

## CL-JSON by phase

| Phase | EGCL instructions, millions | SBCL instructions, millions | EGCL calls, millions | SBCL calls, millions |
|---|---:|---:|---:|---:|
| Build records | 448 | 262 | 6.70 | 4.26 |
| Encode | 10,759 | 4,384 | 132.15 | 73.23 |
| Decode | 9,920 | 4,232 | 126.60 | 69.19 |
| Check IDs | 63 | 37 | 0.68 | 0.75 |

This diagnostic split the original body into four calls on CPU 1,
keeping the intermediate result in a special variable across each
boundary. After 24 full requests and five practice rounds, each phase
ran five times in order. Each round checked 20,000 IDs for a sum of
199,990,000. The extra REPL boundaries and different GC points make
the sums differ from the separate whole-request medians.

[EGCL flamegraph](egcl-json-c4fcb0cb.svg) · [SBCL flamegraph](sbcl-json-c4fcb0cb.svg)

The graphs show two more warmed requests per engine on CPU 2, sampled
with perf user CPU clocks. Read from the bottom up. Width is a fraction
of samples within each engine. Tiny frames below 0.3% are omitted.
The unwinder missed RUN in 725 of 2,362 EGCL samples and 3 of 1,262 SBCL
samples. Those stacks have their own root, with the last six frames
retained. Encoding was the widest recovered child on both systems.
The list encoder appeared in 883 EGCL and 701 SBCL samples.

## Where the calls differ

| CL-JSON call direction | EGCL millions | SBCL millions |
|---|---:|---:|
| Generated to generated | 142.15 | 117.50 |
| Generated to native | 66.66 | 6.54 |
| Native to native | 63.53 | 16.23 |
| Native to generated | 0 sampled | 0.22 |
| At least one unknown end | 2.36 | 6.02 |
| **Total near calls** | **274.70** | **146.50** |

The older estimate of 95 million calls within the runtime came from a
different revision and attribution method. Use 63.53 million as the
starting estimate for comparisons with this runner. EGCL had 4.48
million branch misses against 4.95 million in SBCL despite executing
2.91 billion more branches.

### Handler and restart setup

CL-JSON tries to encode a list as an array inside RESTART-CASE and
HANDLER-BIND. It may signal an error and retry as an association list.
The handler must therefore be available during the first attempt.
The following offsets come from the installed ENCODE-JSON-LIST-GUESSING-ENCODER
bodies, in Intel syntax. These are selected operations from the same
function, with different register conventions.

| EGCL T2 | SBCL |
|---|---|
| +13d `mov edx,1` then +151 `call [r15+0xa0]` for CATCH | +27 `lea r15,[rbp-0x80]` then +2b `mov r14,[r13+0x20]` and +2f `mov [r15],r14` |
| +30e `mov edx,0x11` then +324 `call [r15+0xa0]` for BIND-SYMBOL | +dd `mov r15,[r13+0x10]` then +e1 `add r15,0x10` and +e5 `mov [r13+0x10],r15` |
| More BIND-SYMBOL calls at +765, +809 and +842 | +e9 `mov [r15-0x10],rax`, +ed `mov [r15-8],r14d`, +f1 `mov [r14+r13],rcx` |

SBCL saves the previous binding and slot and writes the new value
directly. EGCL checks the stack guard, reserves a record, identifies
the symbol, handles shadowing and saves the owner and packet depth
for unwinding. The list encoder alone accounts for an estimated
4.10 million control calls. The first candidate is a fast push and
pop for an already resolved binding with space available. The runtime
must still see every live root and preserve unwind order, even when
a handler signals or invokes a restart.

### Hottest runtime functions in CL-JSON

The instruction column estimates each function's **own work** and
places an upper bound on what removing its body could save. Nested
functions have their own rows. The call column estimates incoming
near calls, excluding tail jumps. Caller names are abbreviated.
A dash means no matched call sample. The decisions are hypotheses
to test against application totals. No saving is assumed.

| Function | M instructions | M calls | Leading sampled caller | Treatment to test and fallback |
|---|---:|---:|---|---|
| control | 1,814 | 13.69 | list encoder | Inline simple record pushes and pops. Keep growth, stack guard failures and transfers in the runtime. |
| symbol_cell | 1,055 | 13.69 | %RESIDENT-VALUE | Share a read stub after a slot miss. Leave writes, unbound checks and slow lookup in the runtime. |
| allocate_vector | 596 | 6.95 | %ALLOCATE | Inline fixed layout nursery allocation only with complete initialization. Fall back for large objects and GC. |
| helpers::install | 481 | 5.91 | %COPY-INTO-BUFFER | Inline short checked copies. Keep long spans and packed text in the helper. |
| Chain::read_value | 383 | 12.65 | symbol_cell | Share the symbol read path. Validate shadowing before using the global. |
| aggregate_instance | 273 | — | — | Retain until the allocation and access operations are distinguished. |
| Chain::special | 219 | 0.76 | control | Reuse thread slots for hits. Handle writes and unbound markers centrally. |
| key_operation | 131 | 1.18 | %DIVISION | Retain the generic operation for mixed types. Specialize known fixnum arguments in callers. |
| Evacuation::forward_slot | 120 | 1.95 | collect | Retain GC ownership. Reduce temporary roots and allocations upstream. |
| PackedString::new | 120 | 0.28 | object results | Retain packing. Bypass conversions only when the representation is known. |
| packets::prepare | 115 | 3.48 | DECODE-JSON-STRING | Inline fixed arity setup when space exists. Use a stub for growth. |
| store_slot | 109 | 2.15 | READ-JSON-NUMBER-TOKEN local function | Inline known slots with barriers. Retain slow validation. |
| Table::bind | 109 | 0.42 | Chain::bind_symbol | Share the record push path with control. Preserve the previous binding. |
| packets::pop_value | 98 | 2.92 | T1 lambda | Inline a single value pop. Keep general return packets. |
| ConsSpace::fields_unlocked | 93 | 2.15 | control | Share checked list access. Retain non-list and unusual storage handling. |
| arithmetic | 87 | 0.90 | %EXPT | Inline known numeric operations. Keep overflow and mixed representations in the runtime. |
| Chain::bind_symbol | 87 | 2.36 | control | Share the known slot path. Keep new and movable symbols in the runtime. |
| packets::save_rest | 82 | 0.42 | T1 lambda | Share a small argument stub. Retain arbitrary rest lists and GC handling. |
| Objects::closure | 82 | 0.83 | aggregate_instance_slow | Retain closure allocation. Eliminate only proven nonescaping temporaries. |
| packets::capture | 82 | 5.14 | list encoder local function | Inline common one-value capture. Keep multiple values and transfers in the helper. |

### Default search already reaches a worker

For an unshadowed two-argument RASSOC, the compiler macro in
[environment.lisp](../../compiler/bootstrap/environment.lisp) selects
%RASSOC-EQ. The [worker](../../lisp/lists.lisp) sends boxed numbers to
the general EQL path. The sampled T2 worker itself accounts for about
874 million instructions against 429 million in SBCL. Removing a keyword
parser at that call site cannot recover the difference.

A follow-up disassembly with the short-copy trial showed EGCL testing
the entry tag at +15a and again at +16b before reading its CDR. The
first test implements CONSP, the second guards the load. A miss also
stores the entry and NIL to separate stack slots. SBCL checks the entry
tag once at +2b, loads at +32 and compares at +36. The common miss
advances the list at +40 without either stack store. EGCL also polls
for runtime work at the loop head. Retaining the proven tag through
the true branch and identifying which stores are needed at safepoints
are separate opportunities.

## Measurement limits and deoptimization check

The binary came from main at
`c4fcb0cb5323e915b3cf7a02207328f3f02e4448` with SHA-256
`895ff86ee4a93ef7e00837206bf5982967640bd440f6b6d8ef0edb981488d00b`.
Both engines used their default heap and GC settings and the pinned
application dependencies. EGCL used default automatic promotion.
SBCL was 2.6.11-2.fc44. Linux x86-64, Intel Core Ultra 7 255H, perf
7.3.9, CPU 4 without an SMT sibling. All counter pairs used this same
core. The measurement scripts were developed separately and the suite
was collected in groups. The trials give the initial warmup counts.
Compression discarded one pair after 230 warmups, then ran three
additional requests per engine before the accepted series. The earlier
attempts at shorter warmups never qualified.

There were three alternating hardware repetitions and three clean
timings per engine. The CL-JSON timing medians were 5.00 and 2.44 s,
with ranges of 4.93–5.28 and 2.05–3.01 s. The host was busy. These are
repeated requests in warmed processes. The [published speed chart](README.md)
uses separate launches and a different scheduling protocol on the same
revision. Comparing these timings across runs cannot establish a regression.

The CL-JSON location estimates use 3,970 and 1,997 precise instruction
samples, and 3,952 and 1,995 call samples. Sampling and phase variation
limit the precision of small rows. No accepted counter log indicated
multiplexing or reported lost samples. The SBCL executable was stripped.
Native addresses without names stay grouped by library. Early startup,
fib, tak, sort and hash captures lacked the SBCL assembly routine map,
so some addresses remain unknown. A low sample count or no matched
edge cannot prove that a call was absent.

The separate control recorded **eight exits in one event** on a
deliberate speculation failure and zero with stable inputs. All 12
warmed programs recorded zero exits during setup, warmup and the
checked request, with no measured event loss. Both Babel maps contained
the eight hot converters. The T2 count includes library code. T1 bodies
remain, including the outer JSON RUN and DECODE-JSON-FROM-STRING.
Application diagnostics ran separately, so installed counts may differ
from the counter pass.

Cold compilation of Alexandria and CL-PPCRE also recorded zero exits.
Cold Ironclad lost 5,975 events on main. Its exit cell is blank. A
repeat with the independent return counter in `4ce0463f1` recorded
zero exits despite 5,975 dropped rows. Startup has no in-Lisp interval.
These counts cover returning invocations on the requesting Lisp thread.
They cannot exclude activity on other threads. Invalidation and
recompilation totals are unavailable. The raw captures remain under
`build/characters/score-c4fcb0cb` in the performance worktree.
