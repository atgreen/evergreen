# Character access on Linux x86-64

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
