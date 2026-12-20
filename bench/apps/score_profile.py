# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Resolve precise instruction and call samples against live installed code."""

import bisect
from collections import Counter
import ctypes as ct
import json
import os
from pathlib import Path
import re
import subprocess


def sbcl_map(job):
    path = job.directory / "jit.map"
    job.evaluate(f"""(with-open-file (o "{path}" :direction :output :if-exists :error)
 (let ((*print-pretty* nil) (*print-level* 4) (*print-length* 6))
  (let* ((code sb-fasl:*assembler-routines*)
         (base (sb-sys:sap-int (sb-kernel:code-instructions code))))
    (maphash (lambda (name limits)
               (format o "~X ~X ASM:~S~%" (+ base (car limits))
                       (1+ (- (cadr limits) (car limits))) name))
             (sb-fasl:%asm-routine-table code)))
  (sb-vm:map-code-objects
   (lambda (c)
    (dotimes (i (sb-kernel:code-n-entries c))
     (let ((f (sb-kernel:%code-entry-point c i)))
      (format o "~X ~X ~S~%" (+ 5 (sb-kernel:get-lisp-obj-address f))
              (sb-kernel:%simple-fun-text-len f) (sb-kernel:%simple-fun-name f))))))))
""".encode())


def capture(job, path):
    pid = job.child.pid
    maps = Path(f"/proc/{pid}/maps").read_text()
    (job.directory / "maps").write_text(maps)
    if job.lisp == "sbcl":
        sbcl_map(job)
    samples = Counter()
    edges = Counter()
    output = subprocess.check_output(["perf", "script", "-i", path, "-F", "event,ip,brstack"],
                                     text=True)
    for line in output.splitlines():
        if not line.strip():
            continue
        event, addr, *history = line.split(maxsplit=2)
        ip = int(addr, 16)
        if "/instructions," in event:
            samples[ip] += 1
        elif "/br_inst_retired.near_call," in event:
            target = None
            if history:
                source, dest, *_ = history[0].split(None, 1)[0].split("/")
                if int(source, 16) == ip:
                    target = int(dest, 16)
            edges[ip, target] += 1
        else:
            raise ValueError(event)
    # Preserve sampled instruction bytes so the classification can be audited
    # after the process exits. Never read heap objects or non-executable data.
    code = []
    for line in maps.splitlines():
        span, perms, *_ = line.split()
        if "x" in perms:
            code.append(tuple(int(x, 16) for x in span.split("-")))
    text = {}
    with open(f"/proc/{pid}/mem", "rb", buffering=0) as memory:
        for ip in samples:
            idx = bisect.bisect_right(code, (ip, 1 << 64)) - 1
            if idx >= 0 and ip < code[idx][1]:
                try:
                    text[ip] = os.pread(memory.fileno(), min(15, code[idx][1] - ip), ip).hex()
                except OSError:
                    pass
    exe = Path(f"/proc/{pid}/exe").resolve()
    for tool, flags in (("readelf", "-lW"), ("nm", "-nCS")):
        with (job.directory / tool).open("wb") as f:
            subprocess.run([tool, flags, exe], stdout=f, check=True)
    raw = dict(samples=list(samples.items()), edges=[(*k, v) for k, v in edges.items()],
               text=text, exe=str(exe), lisp=job.lisp)
    (job.directory / "samples.json").write_text(json.dumps(raw))
    return {"instructions": samples.total(), "calls": edges.total(),
            "directory": job.directory.name}


class Symbols:
    def __init__(self, directory, exe, lisp):
        self.entries = {}
        self.regions = []
        for line in (directory / "jit.map").read_text(errors="replace").splitlines():
            parts = line.split(None, 2)
            if len(parts) < 3 or not re.fullmatch("[0-9a-fA-F]+", parts[0]):
                continue
            addr, size, name = parts
            tier = name[:2] if lisp == "egcl" else "sbcl"
            if name.startswith("ASM:"):
                tier = "native"
            self.entries[int(addr, 16)] = (int(size, 16), tier, name)
        for line in (directory / "maps").read_text().splitlines():
            fields = line.split(None, 5)
            if "x" not in fields[1] or len(fields) < 6:
                continue
            begin, end = (int(s, 16) for s in fields[0].split("-"))
            filename = fields[5]
            if filename.startswith("/") and not filename.endswith(".core"):
                self.regions.append((begin, end, Path(filename).name))
            if filename != exe:
                continue
            load = next(row.split() for row in (directory / "readelf").read_text().splitlines()
                        if "LOAD" in row and "R E" in row)
            base = begin - int(fields[2], 16) - int(load[2], 16) + int(load[1], 16)
            for row in (directory / "nm").read_text().splitlines():
                entry = row.split(None, 3)
                if len(entry) == 4 and entry[2] in ("T", "t", "W", "w"):
                    addr, size, _, name = entry
                    self.entries[base + int(addr, 16)] = (int(size, 16), "native", name)
        self.starts = sorted(self.entries)

    def lookup(self, ip):
        if ip is not None:
            index = bisect.bisect_right(self.starts, ip) - 1
            if index >= 0:
                start = self.starts[index]
                size, tier, name = self.entries[start]
                if ip < start + size:
                    return tier, name
            for first, end, filename in self.regions:
                if first <= ip < end:
                    return "native", f"[{filename}]"
        return "unknown", "[unresolved]"


class Decoder:
    """Use the stable leading fields of Capstone 5's cs_insn on Linux x86-64."""

    class Instruction(ct.Structure):
        _fields_ = [("id", ct.c_uint), ("address", ct.c_uint64), ("size", ct.c_uint16),
                    ("bytes", ct.c_uint8 * 24), ("mnemonic", ct.c_char * 32),
                    ("operands", ct.c_char * 160)]

    def __init__(self):
        self.lib = ct.CDLL("libcapstone.so.5")
        self.handle = ct.c_size_t()
        if self.lib.cs_open(3, 8, ct.byref(self.handle)):  # CS_ARCH_X86, CS_MODE_64
            raise RuntimeError("cannot initialize Capstone")

    def decode(self, data):
        insn = ct.POINTER(self.Instruction)()
        if not self.lib.cs_disasm(self.handle, data, ct.c_size_t(len(data)), ct.c_uint64(0),
                                  ct.c_size_t(1), ct.byref(insn)):
            return "", ""
        try:
            return insn.contents.mnemonic.decode(), insn.contents.operands.decode()
        finally:
            self.lib.cs_free(insn, ct.c_size_t(1))

    def close(self):
        self.lib.cs_close(ct.byref(self.handle))


BUCKETS = ("native", "stack", "conditions", "frames", "other", "unknown")


def bucket(tier, op, operands):
    if tier in ("native", "unknown"):
        return tier
    if not op:
        return "unknown"
    if "mov" in op and re.search(r"\[[^]]*\b(rbp|rsp)\b", operands):
        return "stack"
    if op in ("cmp", "test") or op.startswith("j") and op != "jmp":
        return "conditions"
    if op in ("push", "pop", "call", "ret", "leave", "enter") or (
            op in ("add", "sub", "mov", "lea", "and") and operands.startswith(("rsp,", "rbp, rsp"))):
        return "frames"
    return "other"


def domain(tier):
    return tier if tier in ("unknown", "native") else "generated"


def classify(directory):
    raw = json.loads((directory / "samples.json").read_text())
    symbols = Symbols(directory, raw["exe"], raw["lisp"])
    instructions = Counter()
    calls = Counter()
    decoder = Decoder()
    try:
        for ip, count in raw["samples"]:
            tier, name = symbols.lookup(ip)
            op, operands = decoder.decode(bytes.fromhex(raw["text"].get(str(ip), "")))
            instructions[bucket(tier, op, operands), tier, name] += count
    finally:
        decoder.close()
    for source, target, count in raw["edges"]:
        a, caller = symbols.lookup(source)
        b, callee = symbols.lookup(target)
        calls[domain(a) + "_to_" + domain(b), caller, callee] += count
    return instructions, calls
