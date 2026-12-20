# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Pinned application scoreboard for Linux x86-64. See scoreboard.md for details."""

import argparse
import contextlib
import csv
import hashlib
import json
import os
from pathlib import Path
import platform
import select
import shutil
import signal
import statistics
import subprocess
import sys
import time

import run
from score_events import control, diagnostics, session, warmups

EVENTS = {"instructions": "instructions", "calls": "br_inst_retired.near_call",
          "branches": "branches", "misses": "branch-misses"}


def parse_stat(text):
    result = {}
    for fields in csv.reader(text.splitlines()):
        if len(fields) < 5:
            continue
        for key, event in EVENTS.items():
            if fields[2] == f"cpu_core/{event}/u":
                if not fields[0].isdigit() or float(fields[4]) < 99.9:
                    raise run.Failed(f"unavailable or multiplexed counter {fields}")
                result[key] = int(fields[0])
    if result.keys() != EVENTS.keys():
        raise run.Failed(f"incomplete counters {result}")
    return result


@contextlib.contextmanager
def perf(job, path, args):
    # Wait for an explicit acknowledgment before sending work to the REPL.
    with contextlib.ExitStack() as stack:
        read, write = os.pipe()
        ack, reply = os.pipe()
        for fd in (read, write, ack, reply):
            stack.callback(os.close, fd)
        log = stack.enter_context((job.directory / "perf.log").open("ab"))
        command = ["perf", *args, "--no-inherit", "-t", str(job.child.pid), "-o", str(path),
                   "-D", "-1", "--control", f"fd:{read},{reply}"]
        log.write((" ".join(command) + "\n").encode())
        log.flush()
        proc = stack.enter_context(subprocess.Popen(command, stderr=log, pass_fds=(read, reply)))
        try:
            for action in (b"enable\n", b"disable\n"):
                os.write(write, action)
                if not select.select([ack], [], [], 10)[0] or os.read(ack, 32).rstrip(b"\n\0") != b"ack":
                    raise run.Failed(f"perf control failed, see {log.name}")
                if action == b"enable\n":
                    yield
        finally:
            proc.send_signal(signal.SIGINT)
            status = proc.wait(timeout=30)
        if status not in (0, -signal.SIGINT, 130):
            raise run.Failed(f"perf failed, see {log.name}")


def execute(job, name):
    if name == "idle":
        return job.send(b"x" + run.READY)[0]
    return job.send(run.GO, b"BENCH-DONE")[0]


def thread_times(pid):
    """Read the application thread's cumulative CPU and run queue nanoseconds."""
    try:
        cpu, wait, _ = map(int, Path(f"/proc/{pid}/schedstat").read_text().split())
    except (OSError, ValueError):
        return None
    return cpu, wait


def measure(job, name, mode, index, reference):
    if mode == "time":
        if name not in run.WARM:
            return execute(job, name)
        before = thread_times(job.child.pid)
        elapsed = execute(job, name)
        after = thread_times(job.child.pid)
        delta = {}
        if before and after:
            for key, start, end in zip(("cpu_ns", "wait_ns"), before, after):
                # An always-zero counter may be disabled by the kernel.
                if end > 0 and end >= start:
                    delta[key] = end - start
        reference.setdefault("scheduler", []).append(delta)
        return elapsed
    if mode == "stat":
        path = job.directory / f"stat-{index}.csv"
        counters = ",".join(f"cpu_core/{ev}/u" for ev in EVENTS.values())
        with perf(job, path, ["stat", "-x,", "-e", counters]):
            execute(job, name)
        return parse_stat(path.read_text())
    from score_profile import capture
    seconds = statistics.median(reference["time"])
    totals = reference["stat"][0]
    path = job.directory / "samples.data"
    args = ["record", "--no-buildid", "-j", "any_call,u"]
    for key in ("instructions", "calls"):
        period = max(101, int(totals[key] / (seconds * 820))) | 1
        args += ["-e", f"cpu_core/{EVENTS[key]},period={period}/upp"]
    with perf(job, path, args):
        for _ in range(1 if name not in run.WARM else min(50, 1 + int(2 / seconds))):
            execute(job, name)
    return capture(job, path)


def archive_attempt(job, attempt):
    """Keep rejected samples apart from the next pass on the same REPL."""
    directory = job.directory
    archive = directory / f"unstable-{attempt}"
    archive.mkdir()
    for pattern in ("stat-*.csv", "samples.*", "maps", "readelf", "nm", "perf.log"):
        for path in directory.glob(pattern):
            path.rename(archive / path.name)
    # Only EGCL keeps an open descriptor to the live map.
    path = directory / "jit.map"
    if job.lisp == "egcl":
        shutil.copyfile(path, archive / path.name)
    elif path.exists():
        path.rename(archive / path.name)


def collect(args, name, dest, deps):
    exe = {"egcl": args.egcl, "sbcl": "sbcl"}
    order = list(run.LISPS)
    if run.SUITE.index(name) % 2:
        order.reverse()

    def launch(stack, lang, label):
        directory = dest / lang / label
        cache = directory / "cache" if name in run.COLD else args.output / f"cache-{lang}"
        job = stack.enter_context(session(directory, lang, exe[lang], args.cpu, cache,
                                          startup=name == "idle"))
        if name != "idle" and label != "diagnostic":
            job.evaluate(run.prelude(lang, name, deps))
            for i in range(warmups(name)):
                execute(job, name)
            time.sleep(.25)
            job.evaluate()
        return job

    def paired_pass(jobs, before, results):
        for mode in ("time", "stat", "profile"):
            if mode == "profile" and args.no_profile:
                continue
            for i in range(1 if mode == "profile" else args.runs):
                with contextlib.ExitStack() as single:
                    for lang in order:
                        if shutil.disk_usage(dest.parent).free < 600 * 1024**2:
                            raise run.Failed("insufficient free space")
                        job = jobs.get(lang) or launch(single, lang, f"{mode}-{i}")
                        row = results[lang]
                        value = measure(job, name, mode, i, row)
                        if mode == "profile":
                            row[mode] = value
                        else:
                            row[mode].append(value)
                        print(name, lang, mode, i, value if mode != "profile" else "sampled",
                              flush=True)
                order.reverse()
                if jobs and jobs["egcl"].tiers(name) != before:
                    return False
            (dest / "progress.json").write_text(json.dumps(results))
        return True

    with contextlib.ExitStack() as group:
        jobs = {}
        if name in run.WARM:
            for lang in order:
                jobs[lang] = launch(group, lang, "warm")
        for attempt in range(5):
            results = {lang: {"stat": [], "time": []} for lang in run.LISPS}
            before = jobs["egcl"].tiers(name) if jobs else set()
            if jobs:
                results["egcl"]["t2"] = sorted(before)
                results["egcl"]["discarded_pairs"] = attempt
            if paired_pass(jobs, before, results):
                break
            print(name, "T2 changed, discarding pair", attempt, flush=True)
            (dest / f"unstable-{attempt}.json").write_text(json.dumps(results))
            for job in jobs.values():
                archive_attempt(job, attempt)
                for _ in range(3):
                    execute(job, name)
                job.evaluate()
        else:
            raise run.Failed(f"unstable T2 code during {name}")
    if name != "idle" and not args.no_diagnostics:
        for lang in order:
            with contextlib.ExitStack() as isolated:
                job = launch(isolated, lang, "diagnostic")
                results[lang]["diagnostic"] = diagnostics(job, name, deps)
    (dest / "results.json").write_text(json.dumps(results))


def split_counts(counts, total, keys):
    if not counts:
        return {}
    totals = {key: 0 for key in keys}
    for (category, _, _), n in counts.items():
        totals[category] += n
    # Round cumulative boundaries, so the final integer sum is exact.
    seen = previous = 0
    for key, n in totals.items():
        seen += n
        boundary = round(total * seen / counts.total())
        totals[key] = boundary - previous
        previous = boundary
    return totals


def summarize_row(path, row, detail):
    from score_profile import BUCKETS, classify
    times = row["time"]
    result = {key: statistics.median(s[key] for s in row["stat"]) for key in EVENTS}
    result.update(seconds=statistics.median(times), minimum=min(times), maximum=max(times),
                  miss_rate=result["misses"] / result["branches"])
    if "scheduler" in row:
        for clock in ("cpu", "wait"):
            samples = [r.get(clock + "_ns") for r in row["scheduler"]]
            complete = len(samples) == len(times) and None not in samples
            result[clock + "_seconds"] = statistics.median(samples) / 1e9 if complete else None
    diag = row.get("diagnostic")
    if diag:
        result["allocated"] = diag["allocated"]
        if diag["measured"]:
            result["setup_exits"] = diag["setup"]["exits"]
            exits = [part["exits"] for part in diag["warmup"]]
            result["warmup_exits"] = sum(exits) if exits and None not in exits else None
            result["exits"] = diag["measured"]["exits"]
            result["dropped"] = diag["measured"]["dropped"]
            result["new_t2"] = len(diag["new_t2"])
            for kind in ("promotion", "demotion", "osr"):
                result[kind] = (None if result["dropped"] else
                                diag["measured"]["events"].get(kind, 0))
    if "t2" in row:
        result["t2"] = len(row["t2"])
        if "discarded_pairs" in row:
            result["discarded_pairs"] = row["discarded_pairs"]
    if "profile" in row:
        insns, calls = classify(path / row["profile"]["directory"])
        domains = ("generated", "native", "unknown")
        edges = [f"{a}_to_{b}" for a in domains for b in domains]
        for metric, counts, keys in (("instructions", insns, BUCKETS), ("calls", calls, edges)):
            result.update(split_counts(counts, result[metric], keys))
            result[metric + "_samples"] = counts.total()
            for (bucket, first, second), n in counts.most_common():
                detail.writerow([path.parent.name, path.name, metric, bucket, first, second, n,
                                 round(result[metric] * n / counts.total())])
    return result


def difference(left, right):
    if left is None or right is None:
        return None
    return left - right


def read_rows(root, detail):
    rows = {}
    for name in run.SUITE:
        path = root / name / "results.json"
        if path.exists():
            rows[name] = {lang: summarize_row(path.parent / lang, data, detail)
                          for lang, data in json.loads(path.read_text()).items()}
    if not rows:
        raise run.Failed(f"no complete pairs in {root}")
    return rows


def export_trials(root, rows, metadata):
    """Keep clean timings separate from the hardware-counter repetitions."""
    import chart

    with ((root / "trials.csv").open("w", newline="") as trials,
          (root / "speed.tsv").open("w", newline="") as speed):
        counts = csv.writer(trials, lineterminator="\n")
        times = csv.writer(speed, delimiter="\t", lineterminator="\n")
        counts.writerow(["workload", "engine", "cpu", "warmups", "pass", "repetition",
                         "seconds", *EVENTS, "cpu_ns", "wait_ns"])
        times.writerow(["implementation", "benchmark", "status", "seconds", "runs",
                        "version", "egcl_commit", "platform", "warmups", "session"])
        for name, pair in rows.items():
            raw = json.loads((root / name / "results.json").read_text())
            warm = metadata["warmups"][name]
            cpu = metadata.get("cpus", {}).get(name, metadata["cpu"])
            for engine, summary in pair.items():
                group = raw[engine]
                scheduler = group.get("scheduler", [])
                for phase in ("time", "stat"):
                    for i, trial in enumerate(group[phase], 1):
                        values = ([trial] + [""] * len(EVENTS) if phase == "time"
                                  else [""] + [trial[key] for key in EVENTS])
                        clocks = scheduler[i - 1] if phase == "time" and i <= len(scheduler) else {}
                        counts.writerow([name, engine, cpu, warm, phase, i, *values,
                                         clocks.get("cpu_ns"), clocks.get("wait_ns")])
                times.writerow([engine, name, "ok", summary["seconds"], len(group["time"]),
                                metadata[engine], metadata["revision"] if engine == "egcl" else "",
                                metadata["platform"].split("-")[0] + " x86-64", warm,
                                "warm" if name in run.WARM else "cold"])
    (root / "speed.svg").write_text(chart.chart(*chart.read(root / "speed.tsv")),
                                    encoding="utf-8")


def replay(root, previous):
    with (root / "locations.csv").open("w") as out:
        detail = csv.writer(out, lineterminator="\n")
        detail.writerow(["workload", "engine", "metric", "bucket", "tier_or_caller",
                         "symbol_or_callee", "samples", "estimate"])
        rows = read_rows(root, detail)
    baseline = {}
    if previous:
        with (previous / "summary.json").open() as archive:
            baseline = json.load(archive)
    (root / "summary.json").write_text(json.dumps(rows, indent=2) + "\n")
    with (root / "scoreboard.csv").open("w") as out:
        writer = csv.writer(out, lineterminator="\n")
        writer.writerow(["workload", "metric", "egcl", "sbcl", "gap", "egcl_change"])
        for name, pair in rows.items():
            egcl, sbcl = pair["egcl"], pair["sbcl"]
            old = baseline.get(name, {}).get("egcl", {})
            for key in dict.fromkeys([*egcl, *sbcl]):
                a, b = egcl.get(key), sbcl.get(key)
                writer.writerow([name, key, a, b, difference(a, b), difference(a, old.get(key))])
    metadata = root / "metadata.json"
    if metadata.exists():
        export_trials(root, rows, json.loads(metadata.read_text()))
    print(root / "scoreboard.csv")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("names", nargs="*")
    parser.add_argument("--cpu", type=int, default=2)
    parser.add_argument("--egcl", type=Path, default=run.ROOT / "target/release/egcl")
    parser.add_argument("--revision", default="HEAD")
    parser.add_argument("--runs", type=int, default=3)
    parser.add_argument("--deps", type=Path, default=run.WORK / "deps/ocicl")
    parser.add_argument("--no-profile", action="store_true")
    parser.add_argument("--no-diagnostics", action="store_true")
    parser.add_argument("--replay", action="store_true")
    parser.add_argument("--previous", type=Path)
    args = parser.parse_args()
    args.output = args.output.resolve()
    args.egcl = args.egcl.resolve()
    deps = args.deps.resolve()
    if not args.replay:
        if not set(args.names) <= set(run.SUITE) or args.runs < 1:
            parser.error("invalid workload or repetition count")
        if (deps.parent / "ocicl.csv").read_bytes() != (run.HERE / "ocicl.csv").read_bytes():
            parser.error("expected pinned bench/apps dependencies")
        if not args.output.is_relative_to(run.ROOT / "build"):
            parser.error("use a fresh disk-backed directory under build/")
        if args.cpu not in os.sched_getaffinity(0):
            parser.error("CPU not available")
        args.output.mkdir(parents=True)
        for variable in ("TMPDIR", "TMP", "TEMP"):
            os.environ[variable] = str(args.output)
        metadata = dict(revision=run.git("rev-parse", args.revision),
                        executable=hashlib.sha256(args.egcl.read_bytes()).hexdigest(),
                        egcl=run.version([str(args.egcl)]), sbcl=run.version(["sbcl"]),
                        platform=platform.platform(), command=sys.argv, cpu=args.cpu,
                        cpuinfo=Path("/proc/cpuinfo").read_text().split("\n\n")[args.cpu],
                        siblings=Path(f"/sys/devices/system/cpu/cpu{args.cpu}/topology/"
                                      "thread_siblings_list").read_text().strip(),
                        counters=EVENTS, timestamp=time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                        warmups={name: warmups(name) for name in args.names or run.SUITE},
                        settings={k: v for k, v in os.environ.items() if k.startswith(
                            ("EGCL_AUTO_T2", "EGCL_FORCE_T2", "EGCL_HEAP", "SBCL_HOME"))},
                        perf=subprocess.check_output(["perf", "--version"], text=True).strip())
        (args.output / "metadata.json").write_text(json.dumps(metadata, indent=2))
        if not args.no_diagnostics:
            with session(args.output / "control", "egcl", args.egcl, args.cpu,
                         args.output / "cache-egcl") as job:
                control(job)
        for name in args.names or run.SUITE:
            if shutil.disk_usage(args.output).free < 600 * 1024**2:
                raise run.Failed("insufficient free space")
            print(time.ctime(), name, "warmups", warmups(name), flush=True)
            collect(args, name, args.output / name, deps)
    replay(args.output, args.previous)


if __name__ == "__main__":
    main()
