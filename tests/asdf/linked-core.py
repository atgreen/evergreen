# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Re-emit every profiled saved body in EGCL with no compiler sources."""
from pathlib import Path
import struct
import subprocess
import tempfile

here = Path(__file__).resolve().parent
binary = here.parents[1] / "target/release/egcl"
image = binary.read_bytes()
start, magic = struct.unpack_from("<Q8s", image, -16)
assert magic == b"EGCLREP1"
magic, _, _, length, _ = struct.unpack_from("<8s4Q", image, start)
assert magic == b"EGUNIT02"
unit = image[start + 40:start + 40 + length]
count, = struct.unpack_from("<I", unit)
assert count > 0

with tempfile.TemporaryDirectory() as directory:
    p = subprocess.run([binary], cwd=directory, env=dict(PATH="/nonexistent", HOME=directory),
                       text=True, input=(here / "linked-core.lisp").read_text(),
                       capture_output=True, timeout=180, check=True)
    assert p.stdout.splitlines() == ["NIL", "NIL", "NIL", str(count)], (p.stdout, p.stderr[:500])
    data = (Path(directory) / "reemit.bin").read_bytes()

# Each object contains its definition ID. Match the complete framed bytes
# in order, skipping the pools and per-body names of the containing unit.
pos = offset = 0
for definition in range(1, count + 1):
    size, = struct.unpack_from("<I", data, pos)
    end = pos + 4 + size
    assert size and end <= len(data)
    found = unit.find(data[pos:end], offset)
    assert found != -1, definition
    offset = found + end - pos
    pos = end
assert offset == len(unit) and pos == len(data)
print(f"Re-emitted {count} linked T1 objects byte for byte from saved Core.")
