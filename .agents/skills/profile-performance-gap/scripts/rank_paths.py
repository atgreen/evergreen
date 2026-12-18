#!/usr/bin/env python3
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Rank disjoint sibling paths in a matched inclusive CPU-time CSV."""

import argparse
import csv
import math
from collections import defaultdict


def ranked_rows(source):
    reader = csv.reader(source)
    header = next(reader, [])
    if len(header) < 3 or header[0] != "path":
        raise ValueError("expected header path,subject_seconds,reference_seconds")
    times = {}
    children = defaultdict(list)
    for row in reader:
        if len(row) < 3:
            raise ValueError(f"line {reader.line_num} needs at least three fields")
        path = tuple(part.strip() for part in row[0].split("/"))
        if not all(path) or path in times:
            raise ValueError(f"empty or duplicate path on line {reader.line_num}")
        pair = tuple(map(float, row[1:3]))
        if not all(math.isfinite(v) and v >= 0 for v in pair):
            raise ValueError(f"invalid seconds on line {reader.line_num}")
        times[path] = pair
        children[path[:-1]].append(path)
    if not times:
        raise ValueError("no measurements")
    for parent, paths in children.items():
        if parent and parent not in times:
            raise ValueError(f"missing parent {'/'.join(parent)}")
        if parent:
            # Each displayed input may have been rounded to six decimals.
            tolerance = (len(paths) + 1) * 0.0000005 + 1e-12
            residual = tuple(times[parent][i] - math.fsum(times[p][i] for p in paths)
                             for i in range(2))
            if min(residual) < -tolerance:
                raise ValueError(f"children exceed {'/'.join(parent)}. Check for overlap")
            if max(residual) > tolerance:
                key = parent + ("[remainder]",)
                if key in times:
                    raise ValueError("reserved path component [remainder]")
                times[key] = tuple(max(0, v) for v in residual)
                paths.append(key)

    def visit(parent):
        def order(path):
            a, b = times[path]
            return (b - a, path)
        for path in sorted(children.get(parent, ()), key=order):
            yield path, times[path]
            yield from visit(path)

    return header, visit(())


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("csv_file", type=argparse.FileType("r", encoding="utf-8-sig"))
    args = cli.parse_args()
    try:
        with args.csv_file as source:
            header, rows = ranked_rows(source)
    except (ValueError, csv.Error) as error:
        cli.error(str(error))
    print(f"{header[1]:>12} {header[2]:>12}   excess_s  operation")
    for path, (a, b) in rows:
        print(f"{a:12.6f} {b:12.6f} {a-b:+10.6f}  {'  ' * (len(path)-1)}{path[-1]}")


if __name__ == "__main__":
    main()
