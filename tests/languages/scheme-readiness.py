# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Synchronize FIFO writes with Scheme reads, without timing sleeps."""
import os
from pathlib import Path
from select import select
import subprocess
from tempfile import TemporaryDirectory

binary = Path(__file__).resolve().parents[2] / "target/release/egscm"
script = """
(import (scheme base) (scheme file) (scheme read) (scheme write))
(define (show value) (write value) (newline) (flush-output-port))
(define (wait) (read-line))
(define p (open-input-file "data"))
(show (char-ready? p))
(wait)
(show (char-ready? p))
(wait)
(show (list (char-ready? p) (peek-char p) (char-ready? p) (read-char p)
            (char-ready? p) (read p) (read-line p) (char-ready? p)))
(wait)
(show (list (guard (e (else 'caught)) (read-char p)) (read-char p)))
(wait)
(show (list (char-ready? p) (eof-object? (read-char p))))
(close-input-port p)
(define bytes (open-binary-input-file "bytes"))
(show (u8-ready? bytes))
(wait)
(show (list (u8-ready? bytes) (peek-u8 bytes) (u8-ready? bytes) (read-u8 bytes)
            (u8-ready? bytes) (read-u8 bytes) (u8-ready? bytes)))
(wait)
(show (list (u8-ready? bytes) (eof-object? (read-u8 bytes))))
(close-input-port bytes)
(call-with-input-file "/dev/null" (lambda (in) (show (char-ready? in))))
"""
with TemporaryDirectory() as tmp:
    work = Path(tmp)
    (work / "probe.scm").write_text(script)
    for path in ("data", "bytes"):
        os.mkfifo(work / path)
    for tier in ("t1", "t2", "auto"):
        data, raw = [os.open(work / path, os.O_RDWR) for path in ("data", "bytes")]
        p = subprocess.Popen([binary, "--tier", tier, "probe.scm"], cwd=work,
                             stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                             stderr=subprocess.PIPE, bufsize=0)
        try:
            def expect(line, resume=False):
                if resume:
                    p.stdin.write(b"\n")
                assert select([p.stdout], [], [], 10)[0], ("blocked", line)
                actual = p.stdout.readline().decode().strip()
                assert actual == line, (line, actual, p.stderr.read() if not actual else "")

            expect("#f")
            os.write(data, b"\xce")
            expect("#f", True)
            os.write(data, b"\xbb42\n")
            expect(r'(#t #\λ #t #\λ #t 42 "" #f)', True)
            os.write(data, b"\xffX")
            expect(r"(caught #\X)", True)
            os.close(data)
            data = None
            expect("(#t #t)", True)
            expect("#f")
            os.write(raw, bytes([0, 255]))
            expect("(#t 0 #t 0 #t 255 #f)", True)
            os.close(raw)
            raw = None
            expect("(#t #t)", True)
            expect("#t")
            assert p.wait(timeout=10) == 0 and not p.stderr.read()
        finally:
            for fd in (data, raw):
                if fd is not None:
                    os.close(fd)
            if p.poll() is None:
                p.kill()
            p.communicate()
        print(f"{tier}: idle pipes, split UTF-8, peeks, buffered input and EOF passed")
