# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
import json
import os
import select
import socket
import subprocess
import sys

egcl = os.environ.get("EGCL", "target/release/egcl")
ctl = os.environ.get("EGCLCTL", os.path.join(os.path.dirname(egcl), "egclctl"))
secret = "PRIVATE-DO-NOT-PRINT"


def inspect(enabled):
    program = f"""(let ((worker (egcl-thread:make-thread
                                 (lambda () (sleep 3)) :name "{secret}")))
       (egcl-ext:gc :full t)
       (sleep 0.05)
       (write-line "READY") (finish-output)
       (read-char)
       (egcl-thread:terminate-thread worker)
       (egcl-thread:join-thread worker :default :ok))"""
    args = [egcl, "--no-init", "--eval", program, "--eval", "(egcl-ext:exit)"]
    env = dict(os.environ, EGCL_DIAGNOSTICS=str(int(enabled)), PASSWORD=secret, EGCL_FLIGHT="1")
    with subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, env=env) as child:
        try:
            assert select.select([child.stdout], [], [], 12)[0]
            assert b"READY" in child.stdout.readline()
            result = subprocess.run([ctl, str(child.pid), "--rates", "0.05"],
                                    capture_output=True, timeout=5)
            if enabled:
                assert result.returncode == 0, result.stderr
                data = json.loads(result.stdout)
                assert data["version"] == 1 and data["threads"] == 2, data
                assert data["rates_per_second"] and data["open_fds"] > 0
                assert data["major_collections"] > 0 and data["live_at_last_major_bytes"] > 0, data
                assert any(row["frames"] for row in data["executions"]), data
                assert secret.encode() not in result.stdout
                def query(*options):
                    value = subprocess.check_output([ctl, str(child.pid), *options], timeout=4)
                    assert secret.encode() not in value
                    return value
                assert json.loads(query("report", "--json"))["pid"] == child.pid
                assert b"definition #" in query("threads")
                assert b"VmRSS:" in query("memory")
                assert b"starts " in query("counters")
                assert json.loads(query("recording"))["trigger"] == "explicit"
                with subprocess.Popen([ctl, str(child.pid), "counters", "--watch", "0.05"],
                                      stdout=subprocess.PIPE, bufsize=0) as watch:
                    try:
                        for _ in range(2):
                            assert select.select([watch.stdout], [], [], 2)[0]
                            line = watch.stdout.readline()
                        assert len(list(map(float, line.split()))) == 4, line
                    finally:
                        watch.terminate()
            else:
                assert result.returncode != 0
            child.communicate(b"x\n", timeout=8)
            assert child.returncode == 0
        finally:
            if child.poll() is None:
                child.kill()


def address(pid):
    """Where egcl PID listens: an abstract name on Linux, a file in the
    user's private temporary directory on macOS."""
    name = f"egcl.{os.geteuid()}.{pid}"
    if sys.platform == "darwin":
        tmp = subprocess.check_output(["/usr/bin/getconf", "DARWIN_USER_TEMP_DIR"], text=True)
        return os.path.join(tmp.strip(), name)
    return "\0" + name


if sys.platform.startswith("linux") or sys.platform == "darwin":
    inspect(False)
    inspect(True)
    # A same-user imposter can bind a name, but cannot forge its kernel PID.
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as fake:
        pid = 10000000 + os.getpid()
        path = address(pid)
        fake.bind(path)
        try:
            fake.listen()
            result = subprocess.run([ctl, str(pid)], capture_output=True, timeout=4)
            assert b"unexpected EGCL peer" in result.stderr, result
        finally:
            if not path.startswith("\0"):
                os.unlink(path)

program = f"""(restart-case
    (write-line (egcl-ext:diagnostic-report
      (make-condition 'simple-error :format-control "{secret}")))
    (retry-report () nil))"""
result = subprocess.run([egcl, "--no-init", "--eval", program, "--eval", "(egcl-ext:exit)"],
                        capture_output=True, timeout=12, check=True)
report = json.loads(result.stdout.splitlines()[0])
assert report["condition"] == "SIMPLE-ERROR" and "RETRY-REPORT" in report["restarts"], report
assert secret not in str(report)
print("PASS diagnostic reports")
