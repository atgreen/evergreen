#!/usr/bin/env python3
"""Compile many functions in one session. The code window must not use a
page of text and a page of counters for each: with 64 KiB pages it would
be full after about 14,000 bodies, and the kernel allows about 65,000
mappings. A second thread runs older code while pages are extended."""

import os
from pathlib import Path
import subprocess
import sys

egcl = Path(sys.argv[1] if len(sys.argv) > 1 else "target/release/egcl").resolve()
if (os.uname().sysname, os.uname().machine) not in (("Linux", "x86_64"), ("Linux", "ppc64le")):
    print("code window packing runs on Linux x86-64 and ppc64le only")
    sys.exit(0)

FORMS = """
(setf *compile-verbose* nil)
(defun mappings ()
  (with-open-file (s "/proc/self/maps") (loop while (read-line s nil) count t)))
(defun older (n) (let ((sum 0)) (dotimes (i n sum) (incf sum (logand i 3)))))
(defvar *stop* nil)
(defvar *worker*
  (egcl-thread:make-thread (lambda () (loop until *stop* always (= (older 1000) 1500)))))
(defvar *before* (mappings))
(defvar *functions*
  (loop for i below 3000
        collect (compile nil `(lambda (x) (if (consp x) (list ,i (car x)) (+ x ,i))))))
(format t "~&sums ~S ~S~%"
        (loop for f in *functions* sum (funcall f 1))
        (loop for f in *functions* sum (first (funcall f '(a)))))
(setf *stop* t)
(format t "~&worker ~S~%" (egcl-thread:join-thread *worker*))
(format t "~&mappings ~A~%" (if (< (- (mappings) *before*) 1500) "shared" (- (mappings) *before*)))
"""
p = subprocess.run([egcl, "--no-init"], input=FORMS, text=True, capture_output=True, timeout=600)
assert p.returncode == 0, p
lines = p.stdout.splitlines()
for expected in ("sums 4501500 4498500", "worker T", "mappings shared"):
    assert expected in lines, (expected, p.stdout[-2000:], p.stderr[-2000:])
print("code window: 3,000 functions share pages")
