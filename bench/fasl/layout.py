"""Account for bytes in EGCL's current EGF/EMG1/EGC1 Babel cache."""
from collections import Counter
from struct import unpack_from


def graph_sizes(data, bodies):
    """Count records reachable only through the Core field of a body."""
    assert data[:4] == b"EMG1"
    pos = 4

    def word():
        nonlocal pos
        value, = unpack_from("<I", data, pos)
        pos += 4
        return value

    edges, sizes = [], []
    for _ in range(word()):
        start = pos
        kind = data[pos]
        pos += 1
        refs = ()
        if kind == 1:
            home = word()
            if home != 0xffffffff:
                pos += 4 * home
            length = word()
            pos += 4 * length
        elif kind in (2, 10):
            refs = word(), word()
        elif kind in (3, 7):
            for _ in range(2 if kind == 7 else 1):
                pos += 1
                width = word()
                pos += width
        elif kind in (4, 8, 9):
            pos += 8 if kind == 9 else 4
        elif kind in (5, 11, 12):
            length = word()
            pos += length * (4 if kind == 5 else 1)
        elif kind in (6, 13):
            if kind == 13:
                pos += 1
            refs = tuple(word() for _ in range(word()))
        else:
            raise ValueError(kind)
        edges.append(refs)
        sizes.append(pos - start)
    assert pos == len(data)

    # The action is (kind name bodies). Each body is #(pools core).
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
        pools, core = edges[i]
        assert len(edges[core]) == 9
        edges[i] = (pools,)
        cores.append(core)
    exclusive = reachable(cores) - reachable([0])
    return sum(sizes[i] for i in exclusive)


def layout(files):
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
            core = graph_sizes(graph, bodies)
            totals["core_only"] += core
            totals["other_graph"] += length - core
            for _ in range(bodies):
                length, = unpack_from("<I", data, pos)
                pos += 4
                assert data[pos:pos + 4] == b"EGC1"
                text, fixes, calls, states = unpack_from("<4I", data, pos + 44)
                assert length == 60 + text + 12 * fixes + 4 * calls + 12 * states
                totals["text"] += text
                totals["object_headers"] += 60
                totals["fixups"] += 12 * fixes
                totals["calls"] += 4 * calls
                totals["states"] += 12 * states
                pos += length
        assert pos == len(data)
    assert sum(totals.values()) == sum(f.stat().st_size for f in files)
    return totals
