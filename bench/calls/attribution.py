# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Check complete diagnostic blocks and report paired cycle contrasts."""
import argparse
import csv
from statistics import median

from placement import allocated_cases, alignment_cases, banks, boundary_cases, cases, sweep
from report import confidence


def read(path, pressure, bank, alignment=False, allocation=None):
    with open(path) as stream:
        rows = csv.DictReader(stream)
        frontend = "idq_bubbles.core" in rows.fieldnames
        matrix = banks if bank else sweep if frontend else cases
        if alignment:
            matrix = boundary_cases if alignment == "boundary" else alignment_cases
        if allocation:
            if alignment or bank:
                raise ValueError("incompatible matrices")
            matrix = lambda: allocated_cases(allocation == "mixed")
        trials = {key for key in matrix()
                  if not pressure or "R" not in key[1]}
        data = {}
        positions = set()
        for row in rows:
            key = row["kernel"], row["tier"]
            i = int(row["block"])
            pos = i, int(row["order"])
            if key not in trials or pos in positions or (i, key) in data:
                raise ValueError("unexpected or duplicate sample")
            positions.add(pos)
            n = int(row["ops"])
            runs, rem = divmod(n, 1 << 22)
            if rem or runs < 1 or int(row["sum"]) != runs*((1 << 22)+17):
                raise ValueError("incorrect workload")
            if int(row["allocated"]) or int(row["wall_ns"]) < 200_000_000:
                raise ValueError("invalid timed region")
            data[i, key] = {k: int(row[k])/n for k in rows.fieldnames[14:]}
            if allocation:
                for event in ("cycles", "instructions", "mem_inst_retired.all_loads",
                              "mem_inst_retired.all_stores"):
                    if data[i, key][event] <= 0:
                        raise ValueError("missing allocation counters")
            if alignment:
                data[i, key]["text"] = int(row["text"])
    count = len({i for i, _ in positions})
    if count < 9 or positions != {(i, j) for i in range(count) for j in range(len(trials))}:
        raise ValueError("need nine or more complete blocks")
    return data, count, trials


def report(path, pressure, bank, alignment=False, allocation=None):
    data, count, trials = read(path, pressure, bank, alignment, allocation)
    if alignment:
        return report_alignment(data, count, trials)
    fields = list(next(iter(data.values())))
    print("layout pair", *fields)
    for key in sorted(trials):
        print(*key, *(f"{median(data[i,key][f] for i in range(count)):.5f}" for f in fields))

    def contrast(label, fn):
        values = []
        for i in range(count):
            def cycles(pair, layout="0,0"):
                return data[i, (layout, pair)]["cycles"]
            values.append(fn(cycles))
        print(label, "%.4f [%.4f, %.4f]" % confidence(values))

    if allocation:
        callers = "FVJ" if allocation == "mixed" else "NOH"
        for layout, pair in sorted(trials):
            if pair[0] == callers[0]:
                for base in callers[1:]:
                    control = base + pair[1]
                    contrast(f"{pair}/{control} at {layout}",
                             lambda c: c(pair, layout)/c(control, layout))
        return
    if bank:
        for layout, pair in sorted(trials):
            if pair in ("HT", "HO"):
                contrast(f"{pair}/O{pair[1]} at {layout}",
                         lambda c: c(pair, layout)/c("O"+pair[1], layout))
        return
    contrast("OT/TT", lambda c: c("OT")/c("TT"))
    contrast("OT/OO", lambda c: c("OT")/c("OO"))
    contrast("OI/OT", lambda c: c("OI")/c("OT"))
    contrast("TT-TO", lambda c: c("TT")-c("TO"))
    contrast("(OT-OO)-(TT-TO)", lambda c: c("OT")-c("OO")-c("TT")+c("TO"))
    if not pressure:
        contrast("RT/OT", lambda c: c("RT")/c("OT"))
    for layout, pair in sorted(trials):
        if pair == "OT" and layout != "0,0":
            contrast(f"OT({layout})/OT", lambda c: c("OT", layout)/c("OT"))


def report_alignment(data, count, trials):
    print("entry caller leaf pad plain aligned ratio [95% CI] bubbles-before after")
    for layout in sorted({key[0] for key in trials}, key=lambda s: int(s.split(",")[0])):
        entry = int(layout.split(",")[0])
        for base, padded, header in [("O", "A", 63), ("G", "L", 35),
                                     ("O", "D", 63), ("G", "E", 35)]:
            if (layout, padded + "T") not in trials:
                continue
            for leaf in "TO":
                def values(caller, field):
                    return [data[i, (layout, caller+leaf)][field] for i in range(count)]

                before, after = [values(c, "cycles") for c in (base, padded)]
                growth = {a-b for a, b in zip(values(padded, "text"), values(base, "text"))}
                pad = 1 if padded in "DE" else -(entry + header) % 16
                if growth != {pad}:
                    raise ValueError("unexpected caller size change")
                ratios = [a/b for a, b in zip(after, before)]
                bubbles = [median(values(c, "idq_bubbles.core")) for c in (base, padded)]
                print(entry, base, leaf, pad, f"{median(before):.3f} {median(after):.3f}",
                      "%.4f [%.4f, %.4f]" % confidence(ratios),
                      "%.3f %.3f" % tuple(bubbles))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("path")
    parser.add_argument("--pressure", action="store_true")
    parser.add_argument("--bank", action="store_true")
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--allocated", dest="allocation", action="store_const", const="allocated")
    group.add_argument("--mixed", dest="allocation", action="store_const", const="mixed")
    group.add_argument("--alignment", action="store_true")
    group.add_argument("--boundary", dest="alignment", action="store_const", const="boundary")
    report(**vars(parser.parse_args()))
