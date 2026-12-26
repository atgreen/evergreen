# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
import json
import os
import subprocess
import sys

def run(program, **settings):
    env = {k:v for k,v in os.environ.items() if not k.startswith("EGCL_")}
    args = [os.environ.get("EGCL", "target/release/egcl"), "--no-init",
            "--eval", program, "--eval", "(egcl-ext:exit)"]
    p = subprocess.run(args, env=dict(env, **settings), capture_output=True,
                       text=True, timeout=15, check=True)
    return [json.loads(s) for s in p.stdout.splitlines() if s.startswith("{")], p.stderr

program = """(let* ((worker (egcl-thread:make-thread (lambda () (sleep 0.12))))
                    (group (egcl-fiber:start-fibers
                             (list (egcl-fiber:make-fiber
                                     (lambda ()
                                       (egcl-fiber:fiber-yield)
                                       (egcl-ffi:foreign-call
                                         (egcl-ffi:foreign-symbol-pointer "usleep")
                                         :int '(:unsigned-int) '(30000)))))
                             :carrier-count 1)))
    (egcl-ext:gc :full t)
    (egcl-fiber:finish-fibers group)
    (egcl-thread:join-thread worker)
    (egcl-ext:flight-json t)
    (egcl-ext:flight-json t t))"""
(live, frozen), _ = run(program, EGCL_FLIGHT="1", EGCL_SLOW_MS="15")
events = live["events"]
assert live["version"] == 1 and len(events) <= 4096
assert frozen["trigger"] not in ("none", "disabled") and frozen["events"]
assert [e["us"] for e in events] == sorted(e["us"] for e in events)
kinds = {e["kind"] for e in events}
assert {"start", "dispatch", "resume", "gc-moved", "safepoint"} <= kinds, kinds
assert any(e["thread"] and e["fiber"] for e in events)
assert any(e["kind"] == "carrier-pin" and e["duration_us"] > 10000 for e in events), kinds
# The same process can still request a stack report when continuous
# diagnostics are off. No event should update a process-wide counter.
probe = """(progn
    (egcl-fiber:finish-fibers
      (egcl-fiber:start-fibers
        (list (egcl-fiber:make-fiber (lambda () (egcl-fiber:fiber-yield))))
        :carrier-count 1))
    (egcl-ext:gc :full t)
    (egcl-ext:flight-json t)
    (write-line (egcl-ext:diagnostic-report)))"""
(disabled, report), _ = run(probe)
assert disabled["trigger"] == "disabled" and not disabled["events"]
assert not report["counters_enabled"] and not any(report["counters"].values()), report
assert report["executions"], report
for settings in ({"EGCL_FLIGHT": "1"}, {"EGCL_DIAGNOSTICS": "1"}):
    if "EGCL_DIAGNOSTICS" in settings and not sys.platform.startswith("linux"):
        continue
    (recording, report), _ = run(probe, **settings)
    assert report["counters_enabled"], report
    assert report["counters"]["dispatches"] >= 2 and report["counters"]["collections"], report
    assert bool(recording["events"]) == ("EGCL_FLIGHT" in settings), recording
(watch,), output = run("""(progn (egcl-ext:watchdog-kick) (sleep 0.8)
                          (egcl-ext:flight-json t t))""",
                      EGCL_WATCHDOG_MS="100", EGCL_COOLDOWN_MS="200",
                      EGCL_WATCHDOG_REPEAT="1")
assert watch["trigger"] == "watchdog" and output.count("EGCL watchdog expired") >= 2, output
print("PASS flight recorder and watchdog")
