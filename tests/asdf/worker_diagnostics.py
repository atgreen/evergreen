# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Best-effort evidence from the existing loop-worker checkpoints."""
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time

METRICS = ("open_fds", "threads", "fibers", "live_at_last_major_bytes")


class Diagnostics:
    def __init__(self, binary, label, env):
        self.directory = None
        root = os.getenv("EGCL_CI_DIAGNOSTICS")
        if not root:
            return
        try:
            Path(root).mkdir(parents=True, exist_ok=True)
            # Separate attempts, including retries within the same job.
            self.directory = Path(tempfile.mkdtemp(prefix=label + "-", dir=root))
        except OSError as error:
            print("Cannot save worker diagnostics", error)
            return
        self.client = binary.with_name("egclctl")
        self.elapsed = 0.0
        env["EGCL_DIAGNOSTICS"] = "1"
        self.flight = os.getenv("EGCL_CI_FLIGHT") == "1"
        if self.flight:
            env["EGCL_FLIGHT"] = "1"

    def query(self, proc, command, name):
        if proc.poll() is not None:
            return
        started = time.monotonic()
        try:
            data = subprocess.check_output([self.client, str(proc.pid), command],
                                           stderr=subprocess.DEVNULL, timeout=3)
            (self.directory / name).write_bytes(data)
            return data
        except (OSError, subprocess.SubprocessError) as error:
            print("Worker diagnostic unavailable", error)
        finally:
            self.elapsed += time.monotonic() - started

    def checkpoint(self, proc, stage):
        if not self.directory:
            return
        name = f"sample-{stage}.json"
        data = self.query(proc, "report", name)
        # Between REPL forms the scheduler lock can be busy. Retry a partial
        # checkpoint once, but always preserve the original failure snapshot.
        if data and stage != "failure":
            try:
                if json.loads(data).get("unavailable"):
                    time.sleep(0.02)
                    self.query(proc, "report", name)
            except ValueError:
                pass

    def capture(self, proc, stage):
        if not self.directory:
            return
        print(f"::group::EGCL {stage} (pid {proc.pid})")
        print("Saving", self.directory.name)
        if stage == "failure":
            try:
                (self.directory / "failure.log").write_text(f"Worker {proc.pid} failed\n")
            except OSError as error:
                print("Cannot mark failed worker", error)
        self.checkpoint(proc, stage)
        self.query(proc, "threads", f"threads-{stage}.log")
        self.query(proc, "memory", f"memory-{stage}.log")
        if self.flight:
            self.query(proc, "recording", f"flight-{stage}.json")
        print(f"Total time in egclctl queries {self.elapsed:.3f}s")
        print("::endgroup::")


def growth(samples):
    """Require three successive increases. Only count fresh major collections."""
    for key in METRICS:
        values = []
        major = None
        for row in samples:
            if key == "live_at_last_major_bytes":
                if row.get("major_collections") == major:
                    continue
                major = row.get("major_collections")
            value = row.get(key)
            if value is None:
                values.clear()
                continue
            if values and value <= values[-1]:
                values.clear()
            values.append(value)
            if len(values) == 4:
                yield f"{key} grew across four samples ({values[0]} to {value})"
                break


def summarize(root):
    lines = []
    for folder in sorted(root.glob("*/")):
        cycles = set()
        for path in folder.glob("threads-*.log"):
            cycles.update(re.findall(r"Probable wait cycle #\d+(?: -> #\d+)+", path.read_text()))
        samples = []
        for path in sorted(folder.glob("sample-*.json")):
            try:
                samples.append(json.loads(path.read_text()))
            except json.JSONDecodeError:
                continue
        notes = sorted(cycles)[:3] + list(growth(samples))
        if (folder / "failure.log").exists():
            notes.insert(0, "worker failed")
        if notes:
            lines.append(f"* `{folder.name}` " + ", ".join(notes))
    return lines


if __name__ == "__main__":
    findings = summarize(Path(os.environ["EGCL_CI_DIAGNOSTICS"]))
    if findings:
        text = "### EGCL diagnostics\n\n" + "\n".join(findings[:12])
        print(text)
        if os.getenv("GITHUB_STEP_SUMMARY"):
            with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
                print(text, file=summary)
