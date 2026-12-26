#!/usr/bin/env python3
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Signal only our own, core-disabled subprocesses."""
import os
import resource
import select
import signal
import subprocess
import time

resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
egcl = os.environ.get("EGCL", "target/release/egcl")
worker = '(defun waiting-worker () (sleep 0.8) 42)'
start = """(let ((w (egcl-thread:make-thread #'waiting-worker :name "sleeping worker")))
  (sleep 0.05)
  (write-line "READY") (finish-output)
  %s
  (format t "CONTINUED ~A~%%" (egcl-thread:join-thread w)))"""


def run(action, enabled=True, burst=1, ignored=False, blocked=False):
    env = dict(os.environ, EGCL_SIGQUIT=str(int(enabled)))
    args = [egcl, "--no-init", "--eval", worker, "--eval", start % action,
            "--eval", "(egcl-ext:exit)"]
    if blocked:
        reader, writer = os.pipe()
        os.set_blocking(writer, False)
        try:
            while True:
                os.write(writer, b"x" * 4096)
        except BlockingIOError:
            os.set_blocking(writer, True)
    with subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=writer if blocked else subprocess.PIPE, env=env,
                          preexec_fn=lambda: signal.signal(signal.SIGQUIT,
                              signal.SIG_IGN if ignored else signal.SIG_DFL)) as child:
        try:
            assert select.select([child.stdout], [], [], 12)[0]
            line = child.stdout.readline()
            if b"WAITING-WORKER" in line:
                line = child.stdout.readline()
            assert line.strip() == b"READY", line
            for _ in range(burst):
                child.send_signal(signal.SIGQUIT)
                time.sleep(0.005)
            if "(read-char)" in action:
                # Keep the Lisp input blocked past the snapshot deadline.
                time.sleep(0.25)
            out, err = child.communicate(b"x\n", timeout=8)
        finally:
            if blocked:
                os.close(reader)
                os.close(writer)
            if child.poll() is None:
                child.kill()
        if not enabled and burst:
            assert child.returncode == -signal.SIGQUIT, (child.returncode, out, err)
        else:
            assert child.returncode == 0 and b"CONTINUED 42" in out, (child.returncode, out, err)
        return out + (err or b"")


def check(text):
    for token in [b"EGCL thread dump", b"main thread", b"sleeping worker",
                  b"saved", b"WAITING-WORKER", b"[T", b"End EGCL thread dump"]:
        assert token in text, (token, text)
    assert b"0x" not in text


if __name__ == "__main__":
    check(run("(read-char)"))
    check(run("(write-string (egcl-ext:dump-threads nil))", enabled=False, burst=0))
    check(run("(egcl-ext:gc :full t)", burst=12))
    run("nil", enabled=False)
    assert b"thread dump" not in run("nil", ignored=True)
    run("(read-char)", burst=20, blocked=True)
    text = run("""(let* ((lock (egcl-thread:make-mutex)) group)
      (egcl-thread:with-mutex (lock)
        (setf group
          (egcl-fiber:start-fibers
            (loop repeat 12 collect
              (egcl-fiber:make-fiber
                (lambda () (egcl-thread:with-mutex (lock) t))
                :name "contender")) :carrier-count 2))
        (sleep 0.1)
        (egcl-ext:gc :full t)
        (write-string (egcl-ext:dump-threads nil)))
      (egcl-fiber:finish-fibers group))""", enabled=True, burst=0)
    assert text.count(b"Fiber #") == 8 and b"waiting=6" in text, text
    assert b"contender" in text and b"wait=mutex" in text, text
    text = run("""(let* ((fn (egcl-ffi:foreign-symbol-pointer "usleep"))
         (n (egcl-thread:make-thread
              (lambda () (egcl-ffi:foreign-call fn :int '(:unsigned-int) '(400000)))
              :name "native sleeper")))
        (sleep 0.05)
        (write-string (egcl-ext:dump-threads nil))
        (egcl-thread:join-thread n))""", burst=0)
    assert b"native sleeper Native wait=native saved" in text, text
    result = subprocess.run([egcl, "--no-init", "--eval", worker,
        "--eval", "(defun waiting-worker () (egcl-ext:dump-threads nil))",
        "--eval", "(write-string (waiting-worker))", "--eval", "(egcl-ext:exit)"],
        capture_output=True, timeout=12, check=True)
    assert b"current" in result.stdout and b"WAITING-WORKER" in result.stdout.split(
        b"EGCL thread dump", 1)[-1], result
    print("PASS thread dumps")
