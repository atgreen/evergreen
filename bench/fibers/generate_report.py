#!/usr/bin/env python3
import argparse
import csv
import math
import os
from collections import defaultdict
from statistics import stdev

import matplotlib.pyplot as plt

FIBER_COLOR = "#2ca25f"
THREAD_COLOR = "#3182bd"

NUMERIC_FIELDS = {
    "concurrency": int,
    "repeats": int,
    "iterations": int,
    "sleep_ms": float,
    "carrier_count": int,
    "total_s": float,
    "throughput_ops_s": float,
    "lat_mean_ms": float,
    "lat_p50_ms": float,
    "lat_p99_ms": float,
    "rss_before_kb": int,
    "rss_after_kb": int,
    "hwm_before_kb": int,
    "hwm_after_kb": int,
    "hwm_delta_kb": int,
    "bytes_consed_before": int,
    "bytes_consed_after": int,
    "bytes_consed_delta": int,
    "gc_run_ms": float,
    "gc_real_ms": float,
    "errors": int,
    "timestamp": int,
}


def read_rows(path):
    rows = []
    with open(path, newline="", encoding="utf-8") as f:
        reader = csv.DictReader(f)
        for row in reader:
            parsed = dict(row)
            for key, caster in NUMERIC_FIELDS.items():
                value = row.get(key, "")
                if value == "":
                    parsed[key] = None
                else:
                    try:
                        parsed[key] = caster(value)
                    except ValueError:
                        parsed[key] = None
            rows.append(parsed)
    return rows


def parse_float_list(text):
    return [float(x.strip()) for x in text.split(",") if x.strip()]


def aggregate(rows):
    grouped = defaultdict(list)
    for row in rows:
        if row["status"] != "ok":
            continue
        key = (row["scenario"], row["mode"], row["concurrency"])
        grouped[key].append(row)

    out = []
    for (scenario, mode, concurrency), vals in sorted(grouped.items()):
        def series(field):
            return [v[field] for v in vals if v[field] is not None]

        def avg(field):
            s = series(field)
            return (sum(s) / len(s)) if s else None

        def ci95(field):
            s = series(field)
            n = len(s)
            if n < 2:
                return None
            # Normal approximation is sufficient for these repeated runs.
            return 1.96 * (stdev(s) / math.sqrt(n))

        out.append(
            {
                "scenario": scenario,
                "mode": mode,
                "concurrency": concurrency,
                "n": len(vals),
                "throughput_ops_s": avg("throughput_ops_s"),
                "throughput_ci95": ci95("throughput_ops_s"),
                "lat_p99_ms": avg("lat_p99_ms"),
                "lat_p99_ci95": ci95("lat_p99_ms"),
                "lat_p50_ms": avg("lat_p50_ms"),
                "tail_amp": ratio(avg("lat_p99_ms"), avg("lat_p50_ms")),
                "lat_mean_ms": avg("lat_mean_ms"),
                "rss_before_kb": avg("rss_before_kb"),
                "rss_after_kb": avg("rss_after_kb"),
                "hwm_delta_kb": avg("hwm_delta_kb"),
                "bytes_consed_delta": avg("bytes_consed_delta"),
                "gc_run_ms": avg("gc_run_ms"),
                "gc_real_ms": avg("gc_real_ms"),
                "total_s": avg("total_s"),
                "errors": sum(v.get("errors", 0) or 0 for v in vals),
            }
        )
    return out


def by_scenario_mode(agg, scenario, mode):
    points = [r for r in agg if r["scenario"] == scenario and r["mode"] == mode]
    return sorted(points, key=lambda x: x["concurrency"])


def unique_scenarios(agg):
    order = {"yield": 0, "sleep": 1}
    return sorted({r["scenario"] for r in agg}, key=lambda s: (order.get(s, 99), s))


def save_plot_throughput(agg, out_dir):
    for scenario in unique_scenarios(agg):
        plt.figure(figsize=(8, 5))
        for mode, color in (("fibers", FIBER_COLOR), ("threads", THREAD_COLOR)):
            pts = by_scenario_mode(agg, scenario, mode)
            if not pts:
                continue
            x = [p["concurrency"] for p in pts]
            y = [p["throughput_ops_s"] for p in pts]
            e = [p["throughput_ci95"] or 0.0 for p in pts]
            plt.plot(x, y, marker="o", linewidth=2, color=color, label=mode)
            low = [max(0.0, yy - ee) for yy, ee in zip(y, e)]
            high = [yy + ee for yy, ee in zip(y, e)]
            plt.fill_between(x, low, high, color=color, alpha=0.15)
        plt.title(f"Throughput vs Concurrency: {scenario}")
        plt.xlabel("Concurrency")
        plt.ylabel("Throughput (ops/s)")
        plt.grid(True, alpha=0.3)
        plt.legend()
        path = os.path.join(out_dir, f"throughput_{scenario}.png")
        plt.tight_layout()
        plt.savefig(path, dpi=150)
        plt.close()


def save_plot_latency(agg, out_dir):
    for scenario in unique_scenarios(agg):
        plt.figure(figsize=(8, 5))
        for mode, color in (("fibers", FIBER_COLOR), ("threads", THREAD_COLOR)):
            pts = by_scenario_mode(agg, scenario, mode)
            if not pts:
                continue
            x = [p["concurrency"] for p in pts]
            y = [p["lat_p99_ms"] for p in pts]
            e = [p["lat_p99_ci95"] or 0.0 for p in pts]
            plt.plot(x, y, marker="o", linewidth=2, color=color, label=mode)
            low = [max(0.0, yy - ee) for yy, ee in zip(y, e)]
            high = [yy + ee for yy, ee in zip(y, e)]
            plt.fill_between(x, low, high, color=color, alpha=0.15)
        plt.title(f"p99 Latency vs Concurrency: {scenario}")
        plt.xlabel("Concurrency")
        plt.ylabel("p99 latency (ms)")
        plt.grid(True, alpha=0.3)
        plt.legend()
        path = os.path.join(out_dir, f"latency_p99_{scenario}.png")
        plt.tight_layout()
        plt.savefig(path, dpi=150)
        plt.close()


def save_plot_tail_amplification(agg, out_dir):
    for scenario in unique_scenarios(agg):
        plt.figure(figsize=(8, 5))
        for mode, color in (("fibers", FIBER_COLOR), ("threads", THREAD_COLOR)):
            pts = by_scenario_mode(agg, scenario, mode)
            pts = [p for p in pts if p.get("tail_amp") is not None]
            if not pts:
                continue
            x = [p["concurrency"] for p in pts]
            y = [p["tail_amp"] for p in pts]
            plt.plot(x, y, marker="o", linewidth=2, color=color, label=mode)
        plt.title(f"Tail Amplification (p99/p50): {scenario}")
        plt.xlabel("Concurrency")
        plt.ylabel("Tail amplification (x)")
        plt.grid(True, alpha=0.3)
        plt.legend()
        path = os.path.join(out_dir, f"tail_amplification_{scenario}.png")
        plt.tight_layout()
        plt.savefig(path, dpi=150)
        plt.close()


def save_plot_memory(agg, out_dir):
    for scenario in unique_scenarios(agg):
        plt.figure(figsize=(8, 5))
        for mode, color in (("fibers", FIBER_COLOR), ("threads", THREAD_COLOR)):
            pts = by_scenario_mode(agg, scenario, mode)
            pts = [p for p in pts if p.get("rss_after_kb") is not None]
            if not pts:
                continue
            x = [p["concurrency"] for p in pts]
            y = [p["rss_after_kb"] / 1024.0 for p in pts]
            plt.plot(x, y, marker="o", linewidth=2, color=color, label=mode)
        plt.title(f"RSS After Run vs Concurrency: {scenario}")
        plt.xlabel("Concurrency")
        plt.ylabel("RSS after run (MB)")
        plt.grid(True, alpha=0.3)
        plt.legend()
        path = os.path.join(out_dir, f"memory_rss_after_{scenario}.png")
        plt.tight_layout()
        plt.savefig(path, dpi=150)
        plt.close()

        plt.figure(figsize=(8, 5))
        for mode, color in (("fibers", FIBER_COLOR), ("threads", THREAD_COLOR)):
            pts = by_scenario_mode(agg, scenario, mode)
            pts = [p for p in pts if p.get("hwm_delta_kb") is not None]
            if not pts:
                continue
            x = [p["concurrency"] for p in pts]
            y = [p["hwm_delta_kb"] / 1024.0 for p in pts]
            plt.plot(x, y, marker="o", linewidth=2, color=color, label=mode)
        plt.title(f"High-Water Delta vs Concurrency: {scenario}")
        plt.xlabel("Concurrency")
        plt.ylabel("VmHWM delta (MB)")
        plt.grid(True, alpha=0.3)
        plt.legend()
        path = os.path.join(out_dir, f"memory_hwm_delta_{scenario}.png")
        plt.tight_layout()
        plt.savefig(path, dpi=150)
        plt.close()


def save_plot_gc(agg, out_dir):
    for scenario in unique_scenarios(agg):
        plt.figure(figsize=(8, 5))
        for mode, color in (("fibers", FIBER_COLOR), ("threads", THREAD_COLOR)):
            pts = by_scenario_mode(agg, scenario, mode)
            pts = [p for p in pts if p.get("gc_run_ms") is not None]
            if not pts:
                continue
            x = [p["concurrency"] for p in pts]
            y = [p["gc_run_ms"] for p in pts]
            plt.plot(x, y, marker="o", linewidth=2, color=color, label=mode)
        plt.title(f"GC CPU Time vs Concurrency: {scenario}")
        plt.xlabel("Concurrency")
        plt.ylabel("GC run time delta (ms)")
        plt.grid(True, alpha=0.3)
        plt.legend()
        path = os.path.join(out_dir, f"gc_run_time_{scenario}.png")
        plt.tight_layout()
        plt.savefig(path, dpi=150)
        plt.close()

        plt.figure(figsize=(8, 5))
        for mode, color in (("fibers", FIBER_COLOR), ("threads", THREAD_COLOR)):
            pts = by_scenario_mode(agg, scenario, mode)
            pts = [p for p in pts if p.get("bytes_consed_delta") is not None]
            if not pts:
                continue
            x = [p["concurrency"] for p in pts]
            y = [p["bytes_consed_delta"] / (1024.0 * 1024.0) for p in pts]
            plt.plot(x, y, marker="o", linewidth=2, color=color, label=mode)
        plt.title(f"Allocation Delta vs Concurrency: {scenario}")
        plt.xlabel("Concurrency")
        plt.ylabel("Bytes consed delta (MB)")
        plt.grid(True, alpha=0.3)
        plt.legend()
        path = os.path.join(out_dir, f"alloc_bytes_consed_{scenario}.png")
        plt.tight_layout()
        plt.savefig(path, dpi=150)
        plt.close()


def ratio(a, b):
    if a is None or b is None or b == 0:
        return None
    return a / b


def fmt(x, digits=2):
    if x is None:
        return "n/a"
    return f"{x:.{digits}f}"


def fmt_x(x, digits=2):
    if x is None:
        return "n/a"
    return f"{x:.{digits}f}x"


def build_summary_rows(agg):
    rows = []
    for scenario in unique_scenarios(agg):
        fibers = {r["concurrency"]: r for r in by_scenario_mode(agg, scenario, "fibers")}
        threads = {r["concurrency"]: r for r in by_scenario_mode(agg, scenario, "threads")}
        for c in sorted(set(fibers.keys()) | set(threads.keys())):
            fr = fibers.get(c)
            tr = threads.get(c)
            rows.append(
                {
                    "scenario": scenario,
                    "concurrency": c,
                    "f_thr": fr["throughput_ops_s"] if fr else None,
                    "f_thr_ci": fr["throughput_ci95"] if fr else None,
                    "t_thr": tr["throughput_ops_s"] if tr else None,
                    "t_thr_ci": tr["throughput_ci95"] if tr else None,
                    "speedup": ratio(fr["throughput_ops_s"] if fr else None, tr["throughput_ops_s"] if tr else None),
                    "f_p99": fr["lat_p99_ms"] if fr else None,
                    "f_p99_ci": fr["lat_p99_ci95"] if fr else None,
                    "f_tail_amp": fr["tail_amp"] if fr else None,
                    "f_rss_after_kb": fr["rss_after_kb"] if fr else None,
                    "f_hwm_delta_kb": fr["hwm_delta_kb"] if fr else None,
                    "f_gc_run_ms": fr["gc_run_ms"] if fr else None,
                    "f_gc_real_ms": fr["gc_real_ms"] if fr else None,
                    "f_bytes_consed_delta": fr["bytes_consed_delta"] if fr else None,
                    "t_p99": tr["lat_p99_ms"] if tr else None,
                    "t_p99_ci": tr["lat_p99_ci95"] if tr else None,
                    "t_tail_amp": tr["tail_amp"] if tr else None,
                    "t_rss_after_kb": tr["rss_after_kb"] if tr else None,
                    "t_hwm_delta_kb": tr["hwm_delta_kb"] if tr else None,
                    "t_gc_run_ms": tr["gc_run_ms"] if tr else None,
                    "t_gc_real_ms": tr["gc_real_ms"] if tr else None,
                    "t_bytes_consed_delta": tr["bytes_consed_delta"] if tr else None,
                    "p99_ratio": ratio(tr["lat_p99_ms"] if tr else None, fr["lat_p99_ms"] if fr else None),
                    "n_fibers": fr["n"] if fr else 0,
                    "n_threads": tr["n"] if tr else 0,
                }
            )
    return rows


def build_slo_rows(summary_rows, slo_p99_ms):
    rows = []
    scenarios = sorted(
        {r["scenario"] for r in summary_rows},
        key=lambda s: ({"yield": 0, "sleep": 1}.get(s, 99), s),
    )
    for scenario in scenarios:
        scenario_rows = [r for r in summary_rows if r["scenario"] == scenario]
        f_candidates = [
            r for r in scenario_rows if r["f_p99"] is not None and r["f_thr"] is not None and r["f_p99"] <= slo_p99_ms
        ]
        t_candidates = [
            r for r in scenario_rows if r["t_p99"] is not None and r["t_thr"] is not None and r["t_p99"] <= slo_p99_ms
        ]
        best_f = max(f_candidates, key=lambda r: r["f_thr"]) if f_candidates else None
        best_t = max(t_candidates, key=lambda r: r["t_thr"]) if t_candidates else None
        rows.append(
            {
                "scenario": scenario,
                "slo_p99_ms": slo_p99_ms,
                "fiber_concurrency": best_f["concurrency"] if best_f else None,
                "thread_concurrency": best_t["concurrency"] if best_t else None,
                "fiber_thr": best_f["f_thr"] if best_f else None,
                "thread_thr": best_t["t_thr"] if best_t else None,
                "speedup": ratio(best_f["f_thr"] if best_f else None, best_t["t_thr"] if best_t else None),
            }
        )
    return rows


def build_slo_sweep_rows(summary_rows, slo_values):
    rows = []
    scenarios = sorted(
        {r["scenario"] for r in summary_rows},
        key=lambda s: ({"yield": 0, "sleep": 1}.get(s, 99), s),
    )
    for scenario in scenarios:
        scenario_rows = [r for r in summary_rows if r["scenario"] == scenario]
        for slo in slo_values:
            f_candidates = [
                r for r in scenario_rows if r["f_p99"] is not None and r["f_thr"] is not None and r["f_p99"] <= slo
            ]
            t_candidates = [
                r for r in scenario_rows if r["t_p99"] is not None and r["t_thr"] is not None and r["t_p99"] <= slo
            ]
            best_f = max(f_candidates, key=lambda r: r["f_thr"]) if f_candidates else None
            best_t = max(t_candidates, key=lambda r: r["t_thr"]) if t_candidates else None
            rows.append(
                {
                    "scenario": scenario,
                    "slo_p99_ms": slo,
                    "fiber_concurrency": best_f["concurrency"] if best_f else None,
                    "thread_concurrency": best_t["concurrency"] if best_t else None,
                    "fiber_thr": best_f["f_thr"] if best_f else None,
                    "thread_thr": best_t["t_thr"] if best_t else None,
                    "speedup": ratio(best_f["f_thr"] if best_f else None, best_t["t_thr"] if best_t else None),
                }
            )
    return rows


def save_plot_slo_sweep(slo_sweep_rows, out_dir):
    scenarios = sorted(
        {r["scenario"] for r in slo_sweep_rows},
        key=lambda s: ({"yield": 0, "sleep": 1}.get(s, 99), s),
    )
    for scenario in scenarios:
        rows = [r for r in slo_sweep_rows if r["scenario"] == scenario]
        rows = sorted(rows, key=lambda r: r["slo_p99_ms"])
        if not rows:
            continue
        x = [r["slo_p99_ms"] for r in rows]
        f = [r["fiber_thr"] for r in rows]
        t = [r["thread_thr"] for r in rows]
        plt.figure(figsize=(8, 5))
        plt.plot(x, f, marker="o", linewidth=2, color=FIBER_COLOR, label="fibers")
        plt.plot(x, t, marker="o", linewidth=2, color=THREAD_COLOR, label="threads")
        plt.title(f"Goodput At p99 SLO Sweep: {scenario}")
        plt.xlabel("p99 SLO (ms)")
        plt.ylabel("Best throughput under SLO (ops/s)")
        plt.grid(True, alpha=0.3)
        plt.legend()
        path = os.path.join(out_dir, f"goodput_slo_sweep_{scenario}.png")
        plt.tight_layout()
        plt.savefig(path, dpi=150)
        plt.close()


def save_plot_slo_speedup(slo_sweep_rows, out_dir):
    scenarios = sorted(
        {r["scenario"] for r in slo_sweep_rows},
        key=lambda s: ({"yield": 0, "sleep": 1}.get(s, 99), s),
    )
    for scenario in scenarios:
        rows = [r for r in slo_sweep_rows if r["scenario"] == scenario]
        rows = sorted(rows, key=lambda r: r["slo_p99_ms"])
        pts = [r for r in rows if r.get("speedup") is not None]
        plt.figure(figsize=(8, 5))
        if pts:
            x = [r["slo_p99_ms"] for r in pts]
            y = [r["speedup"] for r in pts]
            plt.plot(x, y, marker="o", linewidth=2, color=FIBER_COLOR, label="fibers/threads")
        plt.axhline(1.0, color="#666666", linestyle="--", linewidth=1, label="parity")
        plt.title(f"Goodput Speedup vs p99 SLO: {scenario}")
        plt.xlabel("p99 SLO (ms)")
        plt.ylabel("Goodput speedup (x)")
        plt.grid(True, alpha=0.3)
        plt.legend()
        path = os.path.join(out_dir, f"goodput_speedup_vs_slo_{scenario}.png")
        plt.tight_layout()
        plt.savefig(path, dpi=150)
        plt.close()


def geometric_mean(values):
    vals = [v for v in values if v and v > 0]
    if not vals:
        return None
    return math.exp(sum(math.log(v) for v in vals) / len(vals))


def write_markdown(report_path, summary_rows, plots_dir, slo_p99_ms, slo_sweep_ms):
    speedups = [r["speedup"] for r in summary_rows if r["speedup"]]
    p99_improvements = [r["p99_ratio"] for r in summary_rows if r["p99_ratio"]]
    slo_rows = build_slo_rows(summary_rows, slo_p99_ms)
    slo_speedups = [r["speedup"] for r in slo_rows if r["speedup"]]
    tail_f = [r["f_tail_amp"] for r in summary_rows if r["f_tail_amp"]]
    tail_t = [r["t_tail_amp"] for r in summary_rows if r["t_tail_amp"]]
    slo_sweep_rows = build_slo_sweep_rows(summary_rows, slo_sweep_ms)

    with open(report_path, "w", encoding="utf-8") as f:
        f.write("# EGCL Fiber vs Thread Benchmark Report\n\n")
        f.write("Methodology is inspired by Java virtual-thread benchmark patterns (thread-per-task, blocking waits, and scaling by concurrency).\n\n")
        f.write(f"- Geometric mean throughput speedup (fibers/threads): **{fmt_x(geometric_mean(speedups))}**\n")
        f.write(f"- Geometric mean p99 latency improvement (threads/fibers): **{fmt_x(geometric_mean(p99_improvements))}**\n\n")
        f.write(f"- Geometric mean throughput speedup at p99 <= {fmt(slo_p99_ms)}ms: **{fmt_x(geometric_mean(slo_speedups))}**\n\n")
        f.write(f"- Geometric mean tail amplification (fibers p99/p50): **{fmt(geometric_mean(tail_f))}x**\n")
        f.write(f"- Geometric mean tail amplification (threads p99/p50): **{fmt(geometric_mean(tail_t))}x**\n\n")

        f.write("## Summary Table\n\n")
        f.write("| Scenario | Concurrency | N (F/T) | Fiber Throughput ±95%CI | Thread Throughput ±95%CI | Throughput Speedup | Fiber p99 ±95%CI (ms) | Thread p99 ±95%CI (ms) | p99 Improvement |\n")
        f.write("|---|---:|---:|---:|---:|---:|---:|---:|---:|\n")
        for r in summary_rows:
            f.write(
                f"| {r['scenario']} | {r['concurrency']} | {r['n_fibers']}/{r['n_threads']} | {fmt(r['f_thr'])} ± {fmt(r['f_thr_ci'])} | {fmt(r['t_thr'])} ± {fmt(r['t_thr_ci'])} | {fmt_x(r['speedup'])} | {fmt(r['f_p99'])} ± {fmt(r['f_p99_ci'])} | {fmt(r['t_p99'])} ± {fmt(r['t_p99_ci'])} | {fmt_x(r['p99_ratio'])} |\n"
            )

        f.write(f"\n## Throughput At SLO (p99 <= {fmt(slo_p99_ms)}ms)\n\n")
        f.write("| Scenario | Fiber Best Concurrency | Fiber Throughput | Thread Best Concurrency | Thread Throughput | Speedup At SLO |\n")
        f.write("|---|---:|---:|---:|---:|---:|\n")
        for r in slo_rows:
            f.write(
                f"| {r['scenario']} | {fmt(r['fiber_concurrency'], 0)} | {fmt(r['fiber_thr'])} | {fmt(r['thread_concurrency'], 0)} | {fmt(r['thread_thr'])} | {fmt_x(r['speedup'])} |\n"
            )

        f.write("\n## SLO Sweep (Goodput)\n\n")
        f.write("| Scenario | p99 SLO (ms) | Fiber Best Concurrency | Fiber Best Throughput | Thread Best Concurrency | Thread Best Throughput | Speedup |\n")
        f.write("|---|---:|---:|---:|---:|---:|---:|\n")
        for r in slo_sweep_rows:
            f.write(
                f"| {r['scenario']} | {fmt(r['slo_p99_ms'])} | {fmt(r['fiber_concurrency'], 0)} | {fmt(r['fiber_thr'])} | {fmt(r['thread_concurrency'], 0)} | {fmt(r['thread_thr'])} | {fmt_x(r['speedup'])} |\n"
            )

        f.write("\n## Tail Amplification (p99/p50)\n\n")
        f.write("| Scenario | Concurrency | Fiber Tail Amplification | Thread Tail Amplification | Lower-Tail Winner |\n")
        f.write("|---|---:|---:|---:|---|\n")
        for r in summary_rows:
            if r["f_tail_amp"] is None or r["t_tail_amp"] is None:
                winner = "n/a"
            elif r["f_tail_amp"] < r["t_tail_amp"]:
                winner = "fibers"
            elif r["f_tail_amp"] > r["t_tail_amp"]:
                winner = "threads"
            else:
                winner = "tie"
            f.write(
                f"| {r['scenario']} | {r['concurrency']} | {fmt(r['f_tail_amp'])}x | {fmt(r['t_tail_amp'])}x | {winner} |\n"
            )

        f.write("\n## GC And Memory (Averages)\n\n")
        f.write("| Scenario | Concurrency | Fiber RSS After (MB) | Thread RSS After (MB) | Fiber HWM Delta (MB) | Thread HWM Delta (MB) | Fiber Alloc Delta (MB) | Thread Alloc Delta (MB) | Fiber GC Run (ms) | Thread GC Run (ms) |\n")
        f.write("|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|\n")
        for r in summary_rows:
            f.write(
                f"| {r['scenario']} | {r['concurrency']} | {fmt((r['f_rss_after_kb'] or 0) / 1024.0) if r['f_rss_after_kb'] is not None else 'n/a'} | {fmt((r['t_rss_after_kb'] or 0) / 1024.0) if r['t_rss_after_kb'] is not None else 'n/a'} | {fmt((r['f_hwm_delta_kb'] or 0) / 1024.0) if r['f_hwm_delta_kb'] is not None else 'n/a'} | {fmt((r['t_hwm_delta_kb'] or 0) / 1024.0) if r['t_hwm_delta_kb'] is not None else 'n/a'} | {fmt((r['f_bytes_consed_delta'] or 0) / (1024.0 * 1024.0)) if r['f_bytes_consed_delta'] is not None else 'n/a'} | {fmt((r['t_bytes_consed_delta'] or 0) / (1024.0 * 1024.0)) if r['t_bytes_consed_delta'] is not None else 'n/a'} | {fmt(r['f_gc_run_ms'])} | {fmt(r['t_gc_run_ms'])} |\n"
            )

        f.write("\n## Graphs\n\n")
        scenarios = sorted(
            {r["scenario"] for r in summary_rows},
            key=lambda s: ({"yield": 0, "sleep": 1}.get(s, 99), s),
        )
        report_dir = os.path.dirname(report_path) or "."
        for scenario in scenarios:
            t_path = os.path.join(plots_dir, f"throughput_{scenario}.png")
            l_path = os.path.join(plots_dir, f"latency_p99_{scenario}.png")
            ta_path = os.path.join(plots_dir, f"tail_amplification_{scenario}.png")
            gp_path = os.path.join(plots_dir, f"goodput_slo_sweep_{scenario}.png")
            gs_path = os.path.join(plots_dir, f"goodput_speedup_vs_slo_{scenario}.png")
            mr_path = os.path.join(plots_dir, f"memory_rss_after_{scenario}.png")
            mh_path = os.path.join(plots_dir, f"memory_hwm_delta_{scenario}.png")
            gc_path = os.path.join(plots_dir, f"gc_run_time_{scenario}.png")
            ab_path = os.path.join(plots_dir, f"alloc_bytes_consed_{scenario}.png")
            t_rel = os.path.relpath(t_path, report_dir)
            l_rel = os.path.relpath(l_path, report_dir)
            ta_rel = os.path.relpath(ta_path, report_dir)
            gp_rel = os.path.relpath(gp_path, report_dir)
            gs_rel = os.path.relpath(gs_path, report_dir)
            mr_rel = os.path.relpath(mr_path, report_dir)
            mh_rel = os.path.relpath(mh_path, report_dir)
            gc_rel = os.path.relpath(gc_path, report_dir)
            ab_rel = os.path.relpath(ab_path, report_dir)
            f.write(f"### {scenario}\n\n")
            f.write(f"![Throughput {scenario}]({t_rel})\n\n")
            f.write(f"![p99 latency {scenario}]({l_rel})\n\n")
            f.write(f"![Tail amplification {scenario}]({ta_rel})\n\n")
            f.write(f"![Goodput SLO sweep {scenario}]({gp_rel})\n\n")
            f.write(f"![Goodput speedup vs SLO {scenario}]({gs_rel})\n\n")
            f.write(f"![RSS after run {scenario}]({mr_rel})\n\n")
            f.write(f"![HWM delta {scenario}]({mh_rel})\n\n")
            f.write(f"![GC run time {scenario}]({gc_rel})\n\n")
            f.write(f"![Allocation bytes consed {scenario}]({ab_rel})\n\n")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--input", required=True)
    parser.add_argument("--report", default="report/benchmark-report.md")
    parser.add_argument("--plots-dir", default="report/plots")
    parser.add_argument("--slo-p99-ms", type=float, default=50.0)
    parser.add_argument("--slo-sweep-ms", default="10,20,50,100")
    args = parser.parse_args()

    rows = read_rows(args.input)
    agg = aggregate(rows)
    os.makedirs(args.plots_dir, exist_ok=True)
    save_plot_throughput(agg, args.plots_dir)
    save_plot_latency(agg, args.plots_dir)
    save_plot_tail_amplification(agg, args.plots_dir)
    save_plot_memory(agg, args.plots_dir)
    save_plot_gc(agg, args.plots_dir)
    summary_rows = build_summary_rows(agg)
    slo_sweep_ms = parse_float_list(args.slo_sweep_ms)
    slo_sweep_rows = build_slo_sweep_rows(summary_rows, slo_sweep_ms)
    save_plot_slo_sweep(slo_sweep_rows, args.plots_dir)
    save_plot_slo_speedup(slo_sweep_rows, args.plots_dir)
    write_markdown(args.report, summary_rows, args.plots_dir, args.slo_p99_ms, slo_sweep_ms)
    print(f"Wrote {args.report}")


if __name__ == "__main__":
    main()
