# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Build a profile-selected ASDF image and audit the executable units."""
import argparse
import os
from pathlib import Path
import struct
import subprocess
import tempfile
import time

from phases import CHECK, ROOT, cache


def prepare(lab):
    # Keep the offline optimizer in the build compiler only. Match the
    # exact optimizer sources used for the resident COMPILE-LINKED-T2.
    script = lab / "compiler/bootstrap/build-cold.sh"
    text = script.read_text()
    sources, = [line.split()[2] for line in text.splitlines()
                if line.startswith('cat "$out/base.lisp" compiler/{facts,')]
    marker = 'cat "$out/base.lisp" "$out/libraries.lisp"'
    assert text.count(marker) == 1 and not (lab / ".git").exists()
    patch = Path(__file__).with_suffix(".patch").read_text()
    cold = (lab / "compiler/bootstrap/cold.lisp").read_text()
    # Match the archived compiler's linkage and profiling forms while
    # keeping training limited to entry and backedge counters.
    linkage, = [line.strip() for line in cold.splitlines()
                if line.strip().startswith("(link-structures s bodies")]
    patch = patch.replace("(link-structures s bodies)", linkage)
    if "(when heat :arithmetic)" in cold:
        patch = patch.replace("(when heat :heat)", "(when heat :arithmetic)")
    if "assigned-x64" in sources:
        patch = patch.replace("emit-selected-stack (build-selected-ssa",
                              "emit-assigned-x64 (build-assigned-machine")
    subprocess.run(["patch", "-p1", "--batch", "--forward"], cwd=lab,
                   input=patch, text=True, check=True)
    script.write_text(text.replace(marker, f'cat "$out/base.lisp" {sources} "$out/libraries.lisp"'))
    # An explicit image stops before building the ordinary ASDF bundle.
    subprocess.run([script, "build/compiler.cold"], cwd=lab, check=True)


def unit(binary):
    image = binary.read_bytes()
    start, magic = struct.unpack_from("<Q8s", image, -16)
    assert magic == b"EGCLAPP1"
    magic, compiler, entry, length, _ = struct.unpack_from("<8s4Q", image, start)
    assert magic == b"EGUNIT02"
    data = image[start + 40:start + 40 + length]
    at = 0

    def take(n):
        nonlocal at
        at += n
        assert at <= len(data)
        return data[at-n:at]

    def word():
        return struct.unpack("<I", take(4))[0]

    def blob():
        return take(word())

    def name():
        n = word()
        return (None if n == 0xffffffff else take(n), blob())

    n = word()
    word()
    for _ in range(word()):
        name()
        take(8)
    take(12)
    take(4 * word())
    for _ in range(word()):
        blob()
    word()
    take(8 * word())
    assert word() == 0
    pools = data[:at]
    # Each disposable compiler embeds its own absolute source pathname.
    path = os.fsencode(binary.parent / "repl.lisp")
    pools = pools.replace(struct.pack("<I", len(path)) + path, b"<source>")
    definitions = [(name(), word(), blob()) for _ in range(n)]
    assert at == len(data)
    return (compiler, entry, pools, [row[:2] for row in definitions]), [row[2] for row in definitions]


def train(lab):
    binary = lab / "build/train/egcl-asdf"
    schema, codes = unit(binary)
    assert schema == unit(lab / "build/t1/egcl-asdf")[0]
    registry = ROOT / "build/babel-ports/ocicl"
    mask = ["0"] * len(codes)
    with tempfile.TemporaryDirectory() as directory:
        home = Path(directory)
        for i in range(2):
            p = subprocess.run([binary], cwd=home, text=True, capture_output=True,
                               input=f"(asdf:load-system :babel)\n{CHECK}\n", timeout=180,
                               env=dict(PATH="/nonexistent", HOME=directory, LANG="C.UTF-8",
                                        CL_SOURCE_REGISTRY=f'(:source-registry (:tree "{registry}/") :ignore-inherited-configuration)'))
            assert p.returncode == 0 and p.stdout.splitlines() == ["T", "T"], p.stderr[:500]
            if i:
                assert cache(home) == files
            files = cache(home)
            assert len(files) == 51
    (lab / "build/heat.tsv").write_text(p.stderr)
    for line in p.stderr.splitlines():
        tier, definition, revision, op, kind, hits, name = line.split("\t")
        assert tier == "T1" and revision == "1" and 1 <= int(definition) <= len(mask)
        if int(hits) >= {"entry": 1024, "backedge": 16384}[kind]:
            mask[int(definition)-1] = "1"
    assert "1" in mask and "0" in mask
    print("hot", mask.count("1"), "of", len(mask), flush=True)
    policy = "".join(mask)
    (lab / "build/mask").write_text(policy)
    return policy


def build(lab, kind, policy):
    work = lab / "build" / kind
    work.mkdir()
    env = dict(PATH="/nonexistent", HOME=str(work))
    if policy:
        env["EGCL_PREBUILD"] = policy
    (work / "repl.lisp").write_bytes((lab / "lisp/asdf.lisp").read_bytes() +
                                    (lab / "compiler/bootstrap/asdf-repl.lisp").read_bytes())
    start = time.monotonic()
    script = (lab / "compiler/bootstrap/build-cold.sh").read_text()
    executable = "egcl-bootstrap" if "egcl-bootstrap --build-cold" in script else "egcl"
    subprocess.run([lab / "target/release" / executable, "--cold-file", lab / "build/compiler.cold", "repl.lisp"],
                   cwd=work, env=env, check=True)
    print(kind, round(time.monotonic() - start, 3), (work / "egcl-asdf").stat().st_size, flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("lab", type=Path)
    parser.add_argument("--prepare", action="store_true", help="patch and build a fresh disposable archive")
    parser.add_argument("modes", nargs="+", choices=["t1", "all", "train", "hot"])
    args = parser.parse_args()
    lab = args.lab.resolve()
    if lab == ROOT or (lab / ".git").exists():
        parser.error("use a disposable archive outside the working source tree")
    if args.prepare:
        prepare(lab)
    for mode in args.modes:
        build(lab, mode, train(lab) if mode == "hot" else None if mode == "t1" else mode)
