# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Exercise the CI harness against a real worker without failing the job."""
import json
import os
from pathlib import Path
import select
import subprocess
import tempfile

from worker_diagnostics import Diagnostics, growth, summarize

binary = Path(__file__).resolve().parents[2] / "target/release/egcl"


def attempt(root, flight):
    env = dict(PATH="/nonexistent", HOME=str(root))
    os.environ["EGCL_CI_FLIGHT"] = str(int(flight))
    diagnostics = Diagnostics(binary, "retry", env)
    with subprocess.Popen([binary], env=env, cwd=root, stdin=-1, stdout=-1, text=True) as child:
        try:
            print("(progn (egcl-ext:gc :full t) :ready)", file=child.stdin, flush=True)
            assert select.select([child.stdout], [], [], 15)[0]
            assert child.stdout.readline().strip() == ":READY"
            diagnostics.checkpoint(child, "01-ready")
            diagnostics.capture(child, "failure" if flight else "shutdown")
        finally:
            child.kill()
    folder = diagnostics.directory
    sample = json.loads((folder / "sample-01-ready.json").read_bytes())
    assert sample["pid"] == child.pid
    assert sample["live_at_last_major_bytes"] > 0
    assert sample["open_fds"] and sample["threads"] and "fibers" in sample
    return folder


with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    os.environ["EGCL_CI_DIAGNOSTICS"] = tmp
    first = attempt(root, True)
    retry = attempt(root, False)
    assert first != retry
    assert json.loads((first / "flight-failure.json").read_bytes())["trigger"] == "explicit"
    assert (first / "memory-failure.log").stat().st_size
    assert (first / "threads-failure.log").stat().st_size
    assert not list(retry.glob("flight-*"))
    assert len(summarize(root)) == 1 and "worker failed" in summarize(root)[0]

    # Repeated snapshots of the same cycle should produce one short note.
    case = root / "cycle"
    case.mkdir()
    for index in (1, 2):
        (case / f"threads-{index}.log").write_text("Probable wait cycle #0 -> #1 -> #0\n")
    assert "\n".join(summarize(root)).count("Probable wait cycle") == 1

samples = [dict(open_fds=i, fibers=1, threads=2, major_collections=i,
                live_at_last_major_bytes=i * 4096) for i in range(1, 5)]
assert len(list(growth(samples))) == 2
samples[-1].update(open_fds=1, major_collections=3)
assert not list(growth(samples))
print("PASS worker diagnostics")
