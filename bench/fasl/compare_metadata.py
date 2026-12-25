# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compare two EGCL cache trees after widening compact EMG1 records."""
import argparse
from collections import Counter
from pathlib import Path
from struct import pack, unpack_from

from layout import records


def widen(record, refs, symbols):
    tag = record[0]
    if tag >= 128:
        record = pack("<BH", 14, tag - 128)
        tag = 14
    if tag == 19:
        return pack("<BII", 2, *refs)
    if tag == 14:
        value, = unpack_from("<H", record, 1)
        width = (value.bit_length() + 7) // 8
        return pack("<BBI", 3, 0, width) + record[1:1 + width]
    if tag in (15, 16):
        header = b"\x06" + record[1:5] if tag == 15 else b"\x0d" + record[1:6]
        return header + pack(f"<{len(refs)}I", *refs)
    if tag == 17:
        home, = unpack_from("<I", record, 1)
        end = 5 if home == 0xffffffff else 5 + home
        package = record[5:end].decode("latin1").encode("utf-32-le")
        name = record[end + 4:].decode("latin1").encode("utf-32-le")
        record = b"\x01" + record[1:5] + package + record[end:end + 4] + name
    if tag == 18:
        return symbols[unpack_from("<I", record, 1)[0]]
    if record[0] == 1 and record[1:5] != b"\xff" * 4:
        symbols.append(record)
    return record


def actions(data):
    symbols = []
    pos = 52
    while pos < len(data):
        length, = unpack_from("<I", data, pos)
        pos += 4
        graph = data[pos:pos + length]
        pos += length
        start = pos
        count, = unpack_from("<I", data, pos)
        pos += 4
        for _ in range(count):
            pos += 4 + unpack_from("<I", data, pos)[0]
        assert pos <= len(data)
        yield graph[:8] + b"".join(widen(*r, symbols) for r in records(graph)), data[start:pos]
        if count and data[4] >= 5:
            pos += 4


def cache(root):
    files = {}
    for path in root.rglob("*.fasl"):
        data = path.read_bytes()
        assert data[:4] == b"\0EGF"
        key = str(path.relative_to(root)).replace(data[12:44].decode("ascii"), "<build>", 1)
        assert key not in files
        files[key] = data
    return files


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before", type=Path)
    parser.add_argument("after", type=Path)
    args = parser.parse_args()
    a, b = cache(args.before), cache(args.after)
    if not a or a.keys() != b.keys():
        raise ValueError("Missing or mismatched cache files")
    counts = Counter()
    for path in sorted(a):
        pairs = zip(actions(a[path]), actions(b[path]), strict=True)
        for i, ((g, x), (h, y)) in enumerate(pairs):
            counts["actions"] += 1
            if g != h or x != y:
                print(path, i, "graph mismatch" if g != h else "", "native mismatch" if x != y else "")
                counts["different"] += 1
    print(len(a), "files,", counts["actions"], "actions,", counts["different"], "different")
    return int(bool(counts["different"]))


if __name__ == "__main__":
    raise SystemExit(main())
