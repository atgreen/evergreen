# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Trace the common runtime and installed T1/T2 compiler in Linux bundles."""
from hashlib import sha256
from io import BytesIO
from pathlib import Path
from struct import unpack

release = Path(__file__).resolve().parents[2] / "target/release"


def compiler_slots(code):
    # Mirror the symbol table at the start of execute() in native.rs.
    stream = BytesIO(code)

    def word():
        return unpack("<I", stream.read(4))[0]

    bodies, entry, symbols = word(), word(), word()
    assert entry < bodies
    slots = {}
    for _ in range(symbols):
        size = word()
        package = stream.read(size) if size != 0xffffffff else None
        name = stream.read(word()).decode()
        reader, writer = word(), word()
        if package == b"EGCL.XC" and reader:
            slots[name] = reader - 1
    for name in ("EMIT-CORE-T1", "BUILD-ASSIGNED-MACHINE", "EMIT-ASSIGNED-X64", "COMPILE-LINKED-T2"):
        assert 0 <= slots[name] < bodies, name
        print(f"  EGCL.XC::{name} -> body {slots[name]}")


def read_bundle(name, marker):
    # application.rs saves the runtime, compiler unit, language heap and
    # a footer. The heap carries the different frontends and entry points.
    with (release / name).open("rb") as binary:
        end = binary.seek(-16, 2)
        offset, kind = unpack("<Q8s", binary.read(16))
        assert kind == marker and 0 < offset < end - 40, name
        binary.seek(0)
        runtime = binary.read(offset)
        header = binary.read(40)
        magic, compiler, entry, length, checksum = unpack("<8s4Q", header)
        assert magic == b"EGUNIT02" and 0 < length < end - binary.tell(), name
        code = binary.read(length)
    print(f"{name} runtime {sha256(runtime).hexdigest()} compiler {sha256(header + code).hexdigest()}")
    compiler_slots(code)
    return runtime, header, code


shared = read_bundle("egcl", b"EGCLREP1")
assert shared[0] == (release / "egcl-bootstrap").read_bytes()
for language in ("egscm", "egclj"):
    assert read_bundle(language, b"EGCLLNG1") == shared, language
print(f"Identical runtime ({len(shared[0])} bytes) and compiler unit ({40 + len(shared[2])} bytes)")
