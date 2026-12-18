# Character access on Linux x86-64

Run from the repository root after `make`. Choose two available CPUs.

```sh
taskset -c 4,5 python3 bench/characters/run.py
taskset -c 4,5 python3 bench/characters/run.py --inspect
```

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
performs both a peek and a read.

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
        if "::SCAN-" in name or name.endswith(("::FETCH-CHARACTER", "::%READ-CHAR")):
            path = out / f"{mode}-{name}-{address:x}.bin"
            path.write_bytes(data)
            subprocess.run(["objdump", "-D", "-b", "binary", "-m", "i386:x86-64",
                            f"--adjust-vma={address}", path], check=True)
PY
```

These are diagnostic loops. Use the unchanged application suite to
measure end-to-end effects.
