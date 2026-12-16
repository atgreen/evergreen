# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Sample retired instructions on the x86-64 Lisp thread during real requests."""
import argparse
from bisect import bisect_right
from collections import Counter, defaultdict
import csv
import os
from pathlib import Path
import re
import select
import signal
import struct
import subprocess
import sys
import tempfile

from phases import CHECK, ROOT, cache, request


def bodies(dump):
    magic, version, pos, arch = struct.unpack_from("<4I", dump)
    if (magic, version, pos, arch) != (0x4A695444, 1, 40, 62):
        raise ValueError("Expected EGCL x86-64 jitdump v1")
    result = {}
    while pos < len(dump):
        op, size = struct.unpack_from("<II", dump, pos)
        end = pos + size
        if op != 0 or size < 58 or end > len(dump):
            raise ValueError("Invalid or unsupported jitdump record")
        start, length = struct.unpack_from("<QQ", dump, pos + 32)
        code = end - length
        if not length or code <= pos + 56 or dump[code - 1]:
            raise ValueError("Missing code or symbol")
        entry = (dump[pos + 56:code - 1].decode(), dump[code:end])
        if result.setdefault(start, entry) != entry:
            raise ValueError("Reused JIT address")
        pos = end
    starts = sorted(result)
    if not starts or any(a + len(result[a][1]) > b for a, b in zip(starts, starts[1:])):
        raise ValueError("Missing or overlapping JIT ranges")
    return starts, result


def classify(ins):
    op, _, args = ins.partition(" ")
    if op.startswith(("mov", "vmov")):
        src, _, dst = args.strip().partition(",")
        if src.endswith(("(%rbp)", "(%rsp)")):
            return "stack_load"
        if dst.endswith(("(%rbp)", "(%rsp)")):
            return "stack_store"
        if src.startswith("%") and dst.startswith("%"):
            return "reg_move"
    return "other"


def attribute(dump, ips, path):
    starts, entries = bodies(dump)
    counts = defaultdict(Counter)
    hits = defaultdict(dict)
    for pc, weight in Counter(ips).items():
        i = bisect_right(starts, pc) - 1
        if i < 0 or pc - starts[i] >= len(entries[starts[i]][1]):
            counts["unmapped"]["other"] += weight
        else:
            hits[starts[i]][pc - starts[i]] = weight
    if not hits:
        raise RuntimeError("No JIT samples")
    # Decode from body boundaries, never from a guessed instruction start.
    pending = {}
    with path.open("wb") as out:
        for start, offsets in hits.items():
            name, code = entries[start]
            base = out.tell()
            for offset, weight in offsets.items():
                pending[base + offset] = name, weight
            out.write(code)
            out.write(b"\xcc" * 16)
    cmd = ["objdump", "-D", "-z", "--no-show-raw-insn", "-b", "binary",
           "-m", "i386:x86-64", path]
    with subprocess.Popen(cmd, stdout=-1, text=True) as dis:
        for line in dis.stdout:
            address, _, ins = line.strip().partition(":")
            if re.fullmatch("[0-9a-f]+", address):
                hit = pending.pop(int(address, 16), None)
                if hit:
                    name, weight = hit
                    counts[name][classify(ins.strip().expandtabs())] += weight
    if dis.returncode:
        raise RuntimeError("objdump failed")
    for name, weight in pending.values():
        counts[name]["undecoded"] += weight
    return counts


def measure(p, data, event, period, form):
    control, send = os.pipe()
    receive, ack = os.pipe()

    def mark(action):
        os.write(send, action + b"\n")
        if not select.select([receive], [], [], 10)[0] or not os.read(receive, 32).startswith(b"ack"):
            raise RuntimeError(action)

    cmd = ["perf", "record", "--quiet", "--no-buildid", "--no-inherit",
           "-t", str(p.pid), "-o", data, "-c", str(period), "-e", event,
           "--delay=-1", "--control", f"fd:{control},{ack}"]
    with subprocess.Popen(cmd, pass_fds=(control, ack)) as perf:
        os.close(control)
        os.close(ack)
        try:
            mark(b"enable")
            request(p, form, "T")
            mark(b"disable")
        finally:
            perf.send_signal(signal.SIGINT)
            try:
                perf.wait(10)
            except subprocess.TimeoutExpired:
                perf.kill()
                raise
            finally:
                os.close(send)
                os.close(receive)
    if perf.returncode not in (0, -signal.SIGINT):
        raise RuntimeError("perf record failed", perf.returncode)


def trial(args, home, phase):
    dump = home / (phase + ".dump")
    data = home / "perf.data"
    data.unlink(missing_ok=True)
    registry = ROOT / "build/babel-ports/ocicl"
    env = dict(PATH="/nonexistent", HOME=str(home), LANG="C.UTF-8",
               EGCL_PERF_JITDUMP=str(dump),
               CL_SOURCE_REGISTRY=f'(:source-registry (:tree "{registry}/") :ignore-inherited-configuration)')
    if args.adaptive:
        env["EGCL_AUTO_T2"] = "adaptive"
    form = "(asdf:load-system :babel)"
    if phase == "compiler":
        source = ROOT / "compiler/assign.lisp"
        form = (f'(dotimes (i 4 t) (multiple-value-bind (p w f) (compile-file "{source}" '
                f':output-file "{home}/assign.fasl" :verbose nil) '
                '(unless (and p (not w) (not f)) (error "compile failed"))))')
    with tempfile.TemporaryFile() as err, subprocess.Popen(
            [args.binary], cwd=home, env=env, stdin=-1, stdout=-1, stderr=err, bufsize=0) as p:
        try:
            request(p, "(find-package :babel)", "NIL")
            measure(p, data, args.event, args.period, form)
            if phase != "compiler":
                request(p, CHECK, "T")
            elif not (home / "assign.fasl").stat().st_size:
                raise RuntimeError("Empty compiler output")
            p.stdin.close()
            if p.wait(30):
                raise RuntimeError(p.returncode)
        except BaseException:
            p.kill()
            err.seek(0)
            print(err.read()[-1000:].decode(errors="replace"), file=sys.stderr)
            raise
    ips = subprocess.check_output(["perf", "script", "-i", data, "-F", "ip"])
    return attribute(dump.read_bytes(), (int(ip, 16) for ip in ips.split()), home / "jit.bin")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("--event", default="instructions:upp")
    parser.add_argument("--period", type=int, default=200003)
    parser.add_argument("--adaptive", action="store_true")
    args = parser.parse_args()
    args.binary = args.binary.resolve(strict=True)
    writer = csv.writer(sys.stdout)
    fields = ["stack_load", "stack_store", "reg_move", "other", "undecoded"]
    writer.writerow(["phase", "symbol", "samples", *fields])
    with tempfile.TemporaryDirectory() as tmp:
        home = Path(tmp)
        for phase in ("cold", "warm", "compiler"):
            counts = trial(args, home, phase)
            if phase == "cold":
                files = cache(home)
                if len(files) != 51:
                    raise RuntimeError(f"Unexpected cache size {len(files)}")
            elif phase == "warm" and cache(home) != files:
                raise RuntimeError("Warm load changed cache")
            for name, row in sorted(counts.items()):
                writer.writerow([phase, name, sum(row.values()), *(row[k] for k in fields)])


if __name__ == "__main__":
    main()
