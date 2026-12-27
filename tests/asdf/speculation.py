#!/usr/bin/env python3
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Speculative integer code agrees with T1 after its guesses fail.

Warm each function on fixnums until it is promoted, then pass bignums,
ratios, floats and values that are not numbers. T1 alone is the oracle.
Promotion happens between inputs, so each warm-up is its own form."""

import os
import subprocess
import sys

EGCL = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else "target/release/egcl")

DEFINITIONS = """
(defun products (x n) (let ((s 0) (u 0) (v 0)) (dotimes (i n (list s u v)) (setq s (* x 8) u (ash x -3) v (logxor (* x 25) (ash x -62) (* (ash x -40) 1000) (* (logand x 255) -4))))))
(defun counters (x n) (let ((s x)) (dotimes (i n s) (setq s (logxor s (* i 8) (* i 25) (* i -3) (ash i -3) (ash i -61))))))
(defun elements (v n) (let ((s 0)) (dotimes (i n s) (setq s (+ s (svref v 0) (* (svref v 1) 8))))))
(defun clamp (a b) (max 3 (min a b)))
(defun order (a b) (list (< a b) (<= a b) (> a b) (>= a b) (max a b) (min a b)))
(defun literals (x) (list (try-add x) (- x 1073741823) (- x 1073741824) (+ x 1073741823) (- x -1073741824) (ash x (- (logand 100 127))) (< x 1073741823) (<= x -1073741824) (> x 5) (logxor x 1073741823) (logior x -1073741824)))
(defun try-add (x) (let ((s x)) (dotimes (i 3 s) (setq s (+ s 1)) (when (< s 7) (setq s (- s 5))))))
(defun parity (n) (let ((s 0)) (dotimes (i n s) (when (evenp i) (setq s (+ s 1))))))
(defun try (f &rest args) (handler-case (apply f args) (type-error (e) (list :type-error (type-error-datum e) (type-error-expected-type e))) (error (e) (type-of e))))
(defvar *v* (list 0 1 -1 7 -9 1023 (expt 2 31) (- (expt 2 31)) (expt 2 58) (- (expt 2 59)) (1- (expt 2 59)) most-positive-fixnum most-negative-fixnum (expt 2 62) (- (expt 3 60)) 1/3 -7/2 1.5 2.5d0 -0.0 :a "x"))
"""
WARM = {
    "products": "(products 9 3)",
    "counters": "(counters 9 3)",
    "elements": "(elements (vector 1 2) 3)",
    "try-add": "(try-add 9)",
    "literals": "(literals 9)",
    "parity": "(parity 9)",
    "clamp": "(clamp 7 100)",
    "order": "(order 7 100)",
}
CHECKS = """
(dolist (a *v*) (format t "~&R ~S ~S~%" a (list (try 'products a 3) (try 'counters a 100) (try 'elements (vector 1 a) 3) (try 'elements (vector a 1) 3) (try 'try-add a) (try 'literals a) (unless (and (integerp a) (> a 100000)) (try 'parity a)))))
(dolist (a *v*) (format t "~&R ~S ~S~%" a (mapcar (lambda (b) (list (try 'clamp a b) (try 'order a b))) *v*)))
"""


def run(auto):
    lines = [DEFINITIONS]
    for name, call in WARM.items():
        for _ in range(40 if auto else 1):
            lines.append(f"(unless (eql 2 (egcl-ext:function-tier '{name})) (dotimes (i 20000) {call}) (sleep 0.1))")
        # Report the tier before a guess fails.
        lines.append(f"(format t \"~&T {name} ~S~%\" (egcl-ext:function-tier '{name}))")
    # Repeat, so the second round runs whatever replaced a failed guess.
    lines += [CHECKS, "(sleep 0.3)", CHECKS, "(uiop:quit)"]
    # Promotion is on when the variable is unset. Only "off" disables it.
    env = {k: v for k, v in os.environ.items() if k != "EGCL_AUTO_T2"}
    if not auto:
        env["EGCL_AUTO_T2"] = "off"
    out = subprocess.run([EGCL, "--no-init", "--noinform"], input="\n".join(lines), text=True,
                         capture_output=True, env=env, timeout=300).stdout.splitlines()
    return [l for l in out if l.startswith("R ")], dict(l.split()[1:] for l in out if l.startswith("T "))


t1, cold = run(False)
t2, warm = run(True)
assert len(t1) == 88, t1[-3:]
assert set(cold.values()) == {"1"}, cold
# A result only counts when the optimized body produced it.
assert warm == dict.fromkeys(WARM, "2"), warm
for a, b in zip(t1, t2):
    assert a == b, f"T1 {a}\nT2 {b}"
assert len(t1) == len(t2)
print("speculation ok")
