#!/usr/bin/env python3
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Generate names.bin, the Unicode character names CHAR-NAME and NAME-CHAR
use (runtime/src/code/unicode.rs), from the UCD's UnicodeData.txt:

    gen-names.py /usr/share/unicode/ucd/UnicodeData.txt names.bin

Ranges named by rule (<CJK Ideograph, First> and the like) and controls
are left out; Hangul syllables are named by rule at run time. Names are
split into words at spaces, so a name is a list of word numbers.

Layout, all integers little-endian u32 unless noted:
  "EGUN", version (1), word count W, name count N,
  W+1 offsets into the word bytes, the word bytes (ASCII),
  N (code, first reference) pairs sorted by code, a final reference end,
  the references, each a u16 word number.
"""
import struct
import sys

def main(source, target):
    entries = []
    for line in open(source, encoding="ascii"):
        fields = line.split(";")
        if fields[1].startswith("<"):
            continue
        entries.append((int(fields[0], 16), fields[1].split(" ")))
    words = sorted({w for _, name in entries for w in name})
    number = {w: i for i, w in enumerate(words)}
    assert len(words) < 65536
    word_bytes = b"".join(w.encode("ascii") for w in words)
    offsets, at = [], 0
    for w in words:
        offsets.append(at)
        at += len(w)
    offsets.append(at)
    refs, table = [], []
    for code, name in entries:
        table.append((code, len(refs)))
        refs.extend(number[w] for w in name)
    out = [b"EGUN", struct.pack("<III", 1, len(words), len(entries))]
    out.append(struct.pack(f"<{len(offsets)}I", *offsets))
    out.append(word_bytes)
    out.append(b"\0" * (-len(word_bytes) % 4))
    for code, first in table:
        out.append(struct.pack("<II", code, first))
    out.append(struct.pack("<I", len(refs)))
    out.append(struct.pack(f"<{len(refs)}H", *refs))
    with open(target, "wb") as f:
        f.write(b"".join(out))

if __name__ == "__main__":
    main(*sys.argv[1:])
