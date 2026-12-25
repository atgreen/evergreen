# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compare fresh Babel builds and require matching EGF payloads."""
import argparse
import csv
from pathlib import Path
import random
from struct import iter_unpack, pack, unpack_from
import sys
import tempfile
import zlib

from babel import trial


def expand_records(payload, version=4):
    """Reconstruct a wide EGF payload, including every section length."""
    out = bytearray()
    pos = 0
    while pos < len(payload):
        start = len(out)
        size, = unpack_from("<I", payload, pos)
        end = pos + 8 + size
        count, = unpack_from("<I", payload, end - 4)
        out.extend(payload[pos:end])
        pos = end
        for _ in range(count):
            size, = unpack_from("<I", payload, pos)
            obj = payload[pos + 4:pos + 4 + size]
            pos += 4 + size
            if obj[:4] != b"EGC1" or len(obj) != size:
                raise ValueError("Invalid EGC1 object")
            text, fixes, calls, states = unpack_from("<4I", obj, 44)
            if fixes & 0x80000000:
                fixes &= 0x7fffffff
                offset = 60 + 5 * fixes
                start = offset + 4 * calls
                end = start + 5 * states
                if end + text != size:
                    raise ValueError("Invalid compact section size")
                wide = bytearray(obj[:48] + pack("<I", fixes) + obj[52:60])
                for fields in iter_unpack("<HBH", obj[60:offset]):
                    wide.extend(pack("<III", *fields))
                wide.extend(obj[offset:start])
                for fields in iter_unpack("<HBH", obj[start:end]):
                    wide.extend(pack("<III", *fields))
                wide.extend(obj[end:])
                obj = wide
            out.extend(pack("<I", len(obj)))
            out.extend(obj)
        if count and version >= 5:
            pos += 4
            out.extend(pack("<I", zlib.adler32(out[start:])))
    return out


def build(binary, home, expand=False):
    times = trial(binary, home)
    files = {}
    for path in home.rglob("*.fasl"):
        data = path.read_bytes()
        if (data[:4] != b"\0EGF" or int.from_bytes(data[44:48], "little") != len(data) - 52
                or int.from_bytes(data[48:52], "little") != zlib.adler32(data[52:])):
            raise ValueError(f"Invalid native FASL {path}")
        # Each image carries its own compiler fingerprint at bytes 12..43.
        fingerprint = data[12:44].decode("ascii")
        key = str(path.relative_to(home)).replace(fingerprint, "<build>", 1)
        files[key] = data[:12] + (expand_records(data[52:], data[4]) if expand else data[44:])
    if len(files) != 51:
        raise ValueError(f"Expected 51 Babel files, got {len(files)}")
    return times, files


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before", type=Path)
    parser.add_argument("after", type=Path)
    parser.add_argument("--pairs", type=int, default=5)
    parser.add_argument("--expand-records", action="store_true",
                        help="compare EGC1 compact and full-width records field for field")
    args = parser.parse_args()
    rng = random.Random(2026)
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow("sample build ready_ms asdf_ms check_ms files".split())
    for i in range(1, args.pairs + 1):
        results = {}
        for name in rng.sample(["before", "after"], k=2):
            with tempfile.TemporaryDirectory() as directory:
                times, files = build(getattr(args, name).resolve(), Path(directory), args.expand_records)
            results[name] = files
            writer.writerow([i, name, *times, len(files)])
            sys.stdout.flush()
        if results["before"] != results["after"]:
            a, b = results["before"], results["after"]
            mismatch = next(k for k in sorted(a.keys() | b.keys()) if a.get(k) != b.get(k))
            raise ValueError(f"Different FASL paths or contents in pair {i} at {mismatch}")


if __name__ == "__main__":
    main()
