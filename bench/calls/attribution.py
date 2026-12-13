"""Check complete diagnostic blocks and report paired cycle contrasts."""
import argparse
import csv
from statistics import median

from placement import banks, cases, sweep
from report import confidence


def read(path, pressure, bank):
    with open(path) as stream:
        rows = csv.DictReader(stream)
        frontend = "idq_bubbles.core" in rows.fieldnames
        matrix = banks if bank else sweep if frontend else cases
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
    count = len({i for i, _ in positions})
    if count < 9 or positions != {(i, j) for i in range(count) for j in range(len(trials))}:
        raise ValueError("need nine or more complete blocks")
    return data, count, trials


def report(path, pressure, bank):
    data, count, trials = read(path, pressure, bank)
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


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("path")
    parser.add_argument("--pressure", action="store_true")
    parser.add_argument("--bank", action="store_true")
    report(**vars(parser.parse_args()))
