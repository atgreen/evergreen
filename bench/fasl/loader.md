# Alexandria loader profile

Use the pinned [Alexandria setup](alexandria.md). The saved ASDF
application had enabled the compiler after linking with the ordinary
program allocation policy. Heap restoration inherited that policy.
The resident compiler now gets the same minimum 4 MiB cons semispaces
and 8 MiB object thresholds as cold compilation. The 1 GiB old cons
reservation is unchanged. Programs without the compiler keep the
smaller nursery. More temporary storage can remain live between polls.

The Lisp changes use counted iteration for sequences with known bounds
and closed integer tests for Adler-32. The existing T1 compiler emits
these directly. Metadata decoding checks a whole integer field once
before reading it. FASL framing, the Adler-32 digest, object preflight,
retained Core and the order of load actions are unchanged.

## Direct load

| Wall time | Before | After | Paired ratio with 95% interval |
|---|---:|---:|---:|
| FASL load | 4634.710 ms | 790.130 ms | 0.1702 [0.1698, 0.1719] |
| Load plus check | 4636.624 ms | 790.869 ms | 0.1703 [0.1699, 0.1720] |

The single setup build took 32.24 s before and 6.39 s after.
Each produced 3,166,311 bytes of FASLs.

The [paired trials](loader-pairs.csv) used two fixed copies of the
ordinary release executable on CPU 3. Both built the same 22 files
into private directories on tmpfs, then loaded their own artifacts
in 21 fresh processes per build. Pair order used seed 2026. Timings
use Python perf_counter_ns around each request and exclude startup
and shutdown. Each process checked factorial and binomial coefficient.
The load plus check measurement includes both calls and a second
REPL request. Report the median of paired after/before ratios and
the 95% percentile interval from 10,000 bootstrap resamples.

Both executables used the working tree at 846d415 with the same
pending resident T2 work. The following SHA-256 values identify the
original and updated builds in order.

```
3f4e96ac932115ff8fd05cc30fdbea0b897162b5c60523a18efb876cee6f7cca
d2b0d196ce1ef7ea804fd46d2de4f35f3e37f1d4af1c1b7776a0690b1502a1f6
```

Intel Core Ultra 7 255H, Linux 7.3.4-200.fc44.x86_64, performance
governor, release builds without forced tiering. Other tests and
builds overlapped some trials on this shared host. Hardware counters,
peak RSS and allocation byte totals were not collected. These results
cover Alexandria only. The SBCL release parity gate remains open.

## Attribution

| Median exclusive time in ms, three fresh processes | Before | After |
|---|---:|---:|
| GC inside LOAD | 2931.97 | 95.65 |
| GC outside LOAD | 52.72 | 0 |
| Slow polls outside collection | 145.76 | 3.50 |
| Reading payloads | 409.74 | 244.51 |
| Adler-32 | 426.48 | 17.12 |
| Section copies | 104.79 | 111.51 |
| Metadata decoding | 637.62 | 243.85 |
| Literal materialization | 32.98 | 34.00 |
| Object preflight | 21.77 | 20.81 |
| Core checks | 12.84 | 13.24 |
| Link resolution | 2.60 | 2.55 |
| Installation including verification and publication | 39.66 | 28.39 |

During the interleaved build, the original loader spent 9.14 s on
716 collections inside LOAD, compared with 2.93 s on 729 collections
in a fresh process. Each collection was much more expensive during
the build. With both changes, the interleaved loader spent 135 ms
on 11 collections and the fresh loader spent 96 ms on nine.
The interleaved figures are single observations. The before and
after probes used CPUs 4 and 5 respectively.

A separate three-run [ASDF check](loader-asdf.csv) on CPU 5 gave
6.846 s cold and 912 ms cached, compared with [earlier medians](alexandria.md)
of 36.549 s and 5.646 s. The earlier ASDF samples used CPU 3.
These are separate from the paired direct measurements.

The [probe data](loader-phases.csv) uses exclusive wall timers in
disposable builds. Each probe compiles and loads once, then launches
three fresh load processes. Each row records nanoseconds and entries.
The wall row includes process startup and teardown. The other timers
start on first instrumentation and end before the report. The load
timer covers residual loader work. Actions exclude nested timers.
Install includes REPL forms. Slow poll excludes collection itself.
GC is charged by where the poll ran, including when earlier work
allocated objects that triggered that collection.

## Reproduction

Save the two executables under separate names before running the
comparison. For each profile, export the revision under test into
a new directory and apply the timers there. Only the probe binaries
recognize timing markers via the native installation adapter.

```sh
taskset -c 3 python3 bench/fasl/loader_pair.py build/before build/after >build/pairs.csv
python3 bench/fasl/loader_report.py build/pairs.csv
lab=$(mktemp -d "$PWD/build/loader.XXXXXXXX")
git archive HEAD | tar -x -C "$lab"
python3 bench/fasl/instrument.py "$lab"
(cd "$lab" && compiler/bootstrap/build-asdf-repl.sh)
taskset -c 4 python3 bench/fasl/profile.py "$lab" >build/phases.csv
```
