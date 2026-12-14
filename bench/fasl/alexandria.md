# Alexandria on Linux x86-64

The largest gap is direct loading of the 22 compiled files. On EGCL,
loading the sources was 1.84 times faster than loading the FASLs.

| Wall time, median of three runs | EGCL | SBCL | EGCL / SBCL |
|---|---:|---:|---:|
| LOAD source files | 2.756 s | 212.2 ms | 13× |
| COMPILE-FILE calls including writes | 23.576 s | 263.0 ms | 90× |
| LOAD dependencies during that build | 11.673 s | 4.28 ms | 2,729× |
| Direct build including those loads | 35.250 s | 267.2 ms | 132× |
| LOAD existing FASLs in a fresh process | 5.065 s | 3.10 ms | 1,635× |
| ASDF LOAD-SYSTEM with empty FASL cache | 36.549 s | 349.2 ms | 105× |
| ASDF LOAD-SYSTEM with populated cache | 5.646 s | 92.2 ms | 61× |

Direct FASL loads ranged from 4.64 to 5.18 s on EGCL and 3.03 to
3.29 ms on SBCL. Direct FASLs totaled 3,166,311 and 306,077 bytes
respectively. One extra run grouped all loads into a single form and
took 5.350 s and 3.36 ms. Repeated REPL requests explain little of
the gap. Attribution within the loader is open in eg2-plb1.

## Reproduction

Use the pinned ports in [the ASDF setup instructions](../../tests/asdf/README.md#babel-in-the-saved-repl).
From the repository root run

```sh
compiler/bootstrap/build-asdf-repl.sh
taskset -c 3 python3 bench/fasl/alexandria.py --mode asdf
taskset -c 4 python3 bench/fasl/alexandria.py --mode direct
taskset -c 5 python3 bench/fasl/alexandria.py --mode source
taskset -c 5 python3 bench/fasl/alexandria.py --mode asdf --impl sbcl-local
```

[Raw samples](alexandria.csv) used a Core Ultra 7 255H, Linux x86-64,
the atgreen Alexandria port ec09d23, SBCL 2.6.10-1.fc44 with default
policy and ASDF 3.3.1, and the EGCL release ASDF 3.3.7 executable built
at 942b127 with local resident T2 work present. The executable SHA-256
was `3f4e96ac932115ff8fd05cc30fdbea0b897162b5c60523a18efb876cee6f7cca`.
The sbcl-local control preloaded the repository's ASDF 3.3.7 and took
357 ms cold and 68.8 ms warm. The separate check run on CPU 2 added
the batch control now included in direct mode. Some modes ran
concurrently on separate performance cores. Treat the small samples
as diagnostic measurements. Release parity has a separate gate.

Each process answered a readiness form before timing. Python measured
wall time from sending a form to receiving its result, excluding startup,
shutdown and subsequent checks. The direct build interleaved compilation
and loading in dependency order and summed each separately. ASDF runs
included discovery and planning. Each pair used a private home on tmpfs
and fresh processes with OS page caches left intact. Cached runs checked
unchanged FASL timestamps. Every process returned 720 and 15 from
Alexandria's factorial and binomial coefficient functions.
