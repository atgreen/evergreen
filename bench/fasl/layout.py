# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Account for bytes in EGCL's current EGF/EMG1/EGC1 Babel cache."""
from collections import Counter
from struct import unpack_from


def records(data):
    """Yield the raw EMG1 records and their outgoing node indices."""
    assert data[:4] == b"EMG1"
    pos = 4

    def word():
        nonlocal pos
        value, = unpack_from("<I", data, pos)
        pos += 4
        return value

    for _ in range(word()):
        start = pos
        kind = data[pos]
        pos += 1
        refs = ()
        if kind in (1, 17):
            width = 1 if kind == 17 else 4
            home = word()
            if home != 0xffffffff:
                pos += width * home
            length = word()
            pos += width * length
        elif kind == 20:
            pos += 1  # Hash test, then a word count and inline u16s.
            count = word()
            assert count <= 131072 and count % 2 == 0
            pos += 2 * count
        elif kind == 19:
            refs = unpack_from("<HH", data, pos)
            pos += 4
        elif kind in (2, 10):
            refs = word(), word()
        elif kind in (3, 7):
            for _ in range(2 if kind == 7 else 1):
                pos += 1
                width = word()
                pos += width
        elif kind in (4, 8, 9, 18):
            pos += 8 if kind == 9 else 4
        elif kind in (5, 11, 12, 25):
            length = word()
            pos += length * (4 if kind == 5 else 1)
        elif kind == 27:
            width = (0, 1, 4, 4, 8, 8, 4, 8, 8, 1, 2, 4, 8)[data[pos]]
            pos += 1
            length = word()
            pos += width * length
        elif kind in (24, 26):
            length = word()
            pos += 2 * length
        elif kind >= 128:
            pass  # EGF4 immediate fixnum
        elif kind == 14:
            pos += 2
        elif kind in (6, 13, 15, 16):
            if kind in (13, 16):
                pos += 1
            n = word()
            width, code = (2, "H") if kind in (15, 16) else (4, "I")
            refs = unpack_from(f"<{n}{code}", data, pos)
            pos += width * n
        else:
            raise ValueError(kind)
        yield data[start:pos], refs
    assert pos == len(data)


def graph_sizes(data, bodies, ir=None):
    """Count action-local records reachable only through Core fields.

    Charge symbol spellings to their defining graph, even when a later
    action refers to one through the file dictionary.
    """
    edges, sizes, kinds = [], [], []
    for record, refs in records(data):
        edges.append(refs)
        sizes.append(len(record))
        kinds.append(record[0])

    # EGF4 uses #(nil program bodies &rest literals). EGF3 used
    # (kind name bodies). Each body is #(pools core) in either case.
    if kinds[0] in (6, 15):
        vector = edges[0][2]
    else:
        _, tail = edges[0]
        _, tail = edges[tail]
        vector, _ = edges[tail]
    body_ids = edges[vector]
    assert len(body_ids) == bodies

    def reachable(roots):
        live, pending = set(), list(roots)
        while pending:
            i = pending.pop()
            if i not in live:
                live.add(i)
                pending.extend(edges[i])
        return live

    cores = []
    for i in body_ids:
        pools, core, *descriptors = edges[i]
        assert len(edges[core]) == 9
        edges[i] = (pools, *descriptors)
        cores.append(core)
    live = reachable([0])
    exclusive = reachable(cores) - live
    if ir is not None:
        # Measure the storage cost of the flat instruction vectors separately
        # from their operands. Count node IDs once within each action graph.
        words = {edges[i][4] for i in cores}
        # Schema 3 pairs an octet stream with a dictionary. The wide
        # fallback and schema 2 both use a single vector of graph edges.
        targets = set()
        for i in words:
            if kinds[i] in (2, 19):
                stream, dictionary = edges[i]
                assert kinds[stream] == 12 and kinds[dictionary] in (6, 15)
                payload = sizes[stream] - 5
                assert payload % 2 == 0
                ir["packed_slots"] += payload // 2
                ir["wire_bytes"] += sizes[i] + sizes[stream] + sizes[dictionary]
                ir["packed_bytes"] += payload
                ir["dictionary_bytes"] += 8 * len(edges[dictionary])
                targets.update(edges[dictionary])
            else:
                targets.update(edges[i])
        ir["bodies"] += bodies
        ir["vectors"] += len(words)
        ir["vectors_reachable_without_core"] += len(words & live)
        ir["targets"] += len(targets)
        ir["targets_reachable_without_core"] += len(targets & live)
        for j in targets & live:
            ir[f"shared_targets_tag_{kinds[j]}"] += 1
        for i in words:
            if kinds[i] in (2, 19):
                continue
            assert kinds[i] in (6, 15)
            ir["wire_bytes"] += sizes[i]
            ir["slot_bytes"] += 8 * len(edges[i])
            ir["narrow_slots" if kinds[i] == 15 else "wide_slots"] += len(edges[i])
            for j in edges[i]:
                ir[f"slots_to_tag_{kinds[j]}"] += 1
    return sum(sizes[i] for i in exclusive)


def layout(files, ir=None):
    totals = Counter()
    for path in files:
        data = path.read_bytes()
        assert data[:4] == b"\0EGF"
        pos = 52
        totals["framing"] += pos
        while pos < len(data):
            length, = unpack_from("<I", data, pos)
            pos += 4
            graph = data[pos:pos + length]
            pos += length
            bodies, = unpack_from("<I", data, pos)
            pos += 4
            totals["framing"] += 8 + 4 * bodies
            core = graph_sizes(graph, bodies, ir)
            totals["core_only"] += core
            totals["other_graph"] += length - core
            for _ in range(bodies):
                length, = unpack_from("<I", data, pos)
                pos += 4
                assert data[pos:pos + 4] == b"EGC1"
                text, fixes, calls, states = unpack_from("<4I", data, pos + 44)
                stride = 5 if fixes & 0x80000000 else 12
                fixes &= 0x7fffffff
                assert length == 60 + text + stride * (fixes + states) + 4 * calls
                totals["text"] += text
                totals["object_headers"] += 60
                totals["fixups"] += stride * fixes
                totals["calls"] += 4 * calls
                totals["states"] += stride * states
                pos += length
            if bodies and data[4] >= 5:
                totals["bindings"] += 4
                pos += 4
        assert pos == len(data)
    assert sum(totals.values()) == sum(f.stat().st_size for f in files)
    return totals
