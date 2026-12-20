# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Draw EGCL against SBCL from a results TSV, as an SVG written beside it.

The output depends only on the TSV, so regenerating the chart from a
committed TSV reproduces the committed SVG byte for byte.
"""

import argparse
import csv
from pathlib import Path
import sys
from xml.sax.saxutils import escape

HERE = Path(__file__).resolve().parent
LISPS = {"egcl": ("EGCL", "#2f8f4e"), "sbcl": ("SBCL", "#3a6fb0")}
TITLES = {
    "idle": "Start REPL",
    "brightness": "Pixel sum (warm)",
    "mix": "Audio mix (warm)",
    "floats": "Float recurrence (warm)",
    "compile-ppcre": "Compile CL-PPCRE",
    "fib": "Recursive FIB 32",
    "tak": "TAK 18 12 6 ×200",
    "sort": "SORT 10⁶ fixnums",
    "hash": "EQUAL hash table",
    "babel": "UTF-8/16 / Babel",
    "compile-alexandria": "Compile Alexandria",
    "compile-ironclad": "Compile Ironclad",
    "ppcre": "Access log / CL-PPCRE",
    "json": "Round trip / CL-JSON",
    "log": "Log file / CL-PPCRE",
    "compression": "gzip / Salza2 + Chipz",
    "filter": "Low-pass filter",
    "restarts": "Row validation",
    "package-search": "Package search",
}
STATUS = {"failed": "fails", "timeout": "times out", "missing": "not run"}

WIDTH, LEFT, TOP, ROW, BAR, GAP = 980, 244, 96, 62, 18, 4
CELL = WIDTH - LEFT - 20
FONT = "font-family=\"-apple-system,'Segoe UI',Helvetica,Arial,sans-serif\""


def read(path):
    with path.open(newline="") as f:
        rows = list(csv.DictReader(f, delimiter="\t"))
    table = {(r["implementation"], r["benchmark"]): r for r in rows}
    benchmarks = [b for b in TITLES if any(r["benchmark"] == b for r in rows)]
    benchmarks += sorted({r["benchmark"] for r in rows} - set(benchmarks))
    return rows, table, benchmarks


def runs(n):
    return "one fresh process" if n == 1 else f"median of {n} fresh processes"


def seconds(row):
    return float(row["seconds"]) if row and row["status"] == "ok" else None


def label(value):
    if value < .1:
        return f"{value * 1000:.1f} ms"
    return f"{value * 1000:.0f} ms" if value < 1 else f"{value:.2f} s"


def text(x, y, s, size=13, anchor="start", weight="normal", fill="#1f2328", italic=False):
    style = ' font-style="italic"' if italic else ""
    return (f'<text x="{x:.1f}" y="{y:.1f}" font-size="{size}" text-anchor="{anchor}" '
            f'font-weight="{weight}" fill="{fill}"{style}>{escape(s)}</text>')


def relative_time(table, name):
    """Rank by EGCL time divided by SBCL time, keeping incomplete results last."""
    egcl, sbcl = (seconds(table.get((lisp, name))) for lisp in LISPS)
    return egcl / sbcl if egcl and sbcl else float("inf")


def chart(rows, table, benchmarks):
    height = TOP + ROW * len(benchmarks) + 56
    egcl = next((r for r in rows if r["implementation"] == "egcl"), None)
    sbcl = next((r for r in rows if r["implementation"] == "sbcl"), None)
    commit = egcl["egcl_commit"] if egcl else ""
    repetitions = {int(r["runs"]) for r in rows}
    if "session" in rows[0]:
        count = str(max(repetitions)) if len(repetitions) == 1 else "varying"
        label_runs = "one trial" if repetitions == {1} else f"median of {count} trials"
    else:
        label_runs = runs(max(repetitions))
    subtitle = " · ".join(filter(None, [
        egcl and egcl["version"] + (f" @ {commit[:9]}" if commit and commit != "local" else ""),
        sbcl and sbcl["version"],
        rows[0]["platform"],
        label_runs,
    ]))
    out = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{WIDTH}" height="{height}" '
           f'viewBox="0 0 {WIDTH} {height}" {FONT}>',
           f'<rect width="{WIDTH}" height="{height}" fill="#ffffff"/>',
           text(20, 34, "EGCL and SBCL on small applications", 20, weight="600"),
           text(20, 58, subtitle, 12, fill="#59636e")]
    out.append(text(LEFT, TOP - 12, "Elapsed time · shorter is better · each workload has its own scale",
                    12, weight="600", fill="#59636e"))
    ratios = {name: relative_time(table, name) for name in benchmarks}
    for j, name in enumerate(sorted(benchmarks, key=ratios.get)):
        y = TOP + j * ROW
        if j % 2 == 0:
            out.append(f'<rect x="10" y="{y - 6}" width="{WIDTH - 20}" height="{ROW}" fill="#f6f8fa"/>')
        pair = [table.get((lisp, name)) for lisp in LISPS]
        first = all(r and r.get("first_seconds") for r in pair)  # Historical TSV files.
        warmed = all(r and int(r.get("warmups", 0)) > 0 for r in pair)
        title = TITLES.get(name, name)
        if warmed and not title.endswith(" (warm)"):
            title += " (warm)"
        title_y = y + (11 if first else BAR + 6)
        out.append(text(20, title_y, title, 14, weight="600"))
        if first:
            times = " / ".join(label(float(r["first_seconds"])) for r in pair)
            out.append(text(20, title_y + 34, f"First call  {times}", 11, fill="#59636e"))
        ratio = ratios[name]
        if ratio != float("inf"):
            winner, color = LISPS["egcl" if ratio < 1 else "sbcl"]
            factor = max(ratio, 1 / ratio)
            verdict = f"{winner} {factor:.1f}× faster" if factor >= 1.05 else "Within 5% on time"
            out.append(text(20, title_y + 18, verdict, 12, weight="600",
                            fill=color if factor >= 1.05 else "#59636e"))
        values = [seconds(r) for r in pair]
        scale = (CELL - 110) / max([v for v in values if v] or [1])
        for k, ((name_, color), row, value) in enumerate(zip(LISPS.values(), pair, values)):
            by = y + k * (BAR + GAP)
            out.append(text(LEFT, by + BAR - 4, name_, 11, fill="#59636e"))
            bx = LEFT + 40
            if value is None:
                status = STATUS.get(row["status"] if row else "missing", row and row["status"])
                out.append(text(bx, by + BAR - 4, status, 12, fill="#9a6700", italic=True))
                continue
            w = max(1.0, value * scale)
            out.append(f'<rect x="{bx}" y="{by}" width="{w:.1f}" height="{BAR}" rx="2" fill="{color}"/>')
            out.append(text(bx + w + 6, by + BAR - 4, label(value), 12))
    if "session" in rows[0]:
        footer = "Warm trials reuse each process after warmup. Startup and compilation use fresh processes."
    elif "warmups" in rows[0]:
        footer = "Warm bars exclude warmup. Startup and compilation measure separate cold operations."
    else:
        footer = ("Warm bars show the second call. First calls show EGCL / SBCL. "
                  "Only Compile rows time library builds.")
    out.append(text(20, height - 20, footer, 11, fill="#59636e"))
    out.append("</svg>\n")
    return "\n".join(out)


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("results", type=Path, nargs="?",
                        default=HERE.parents[1] / "build/bench-apps/results.tsv")
    args = parser.parse_args()
    output = args.results.with_suffix(".svg")
    output.write_text(chart(*read(args.results)), encoding="utf-8")
    print(f"{args.results} -> {output}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
