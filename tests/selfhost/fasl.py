# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Transfer a macro provider and its consumer between isolated EGCL processes."""
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import zlib

root = Path(__file__).resolve().parents[2]
binary = root / "target/release/egcl"
image = Path(sys.argv[1]).resolve()
# The header carries the primitive version from the ABI schema.
primitive = int(re.search(r"\(primitive-version (\d+)\)",
                          (root / "abi/schema.sexp").read_text()).group(1))


def run(directory, driver):
    (directory / "driver.lisp").write_text(driver)
    result = subprocess.run([binary, "--trace", "--cold-file", image, "driver.lisp"],
                            cwd=directory, env={"PATH": "/nonexistent"},
                            capture_output=True, text=True, timeout=360)
    assert (result.returncode, result.stdout) == (0, "42\n"), result
    return result.stderr


with tempfile.TemporaryDirectory() as build, tempfile.TemporaryDirectory() as fresh:
    producer, consumer = Path(build), Path(fresh)
    for name in ("package.lisp", "consumer.lisp"):
        (producer / name).write_bytes((root / "tests/asdf" / name).read_bytes())
    # Exercise a literal FORMAT plan and its private library import after
    # relocation, without the original source or compilation session.
    source = producer / "consumer.lisp"
    source.write_text(source.read_text().replace(
        "(add-offset 41)", """(let ((words #.(make-array 3 :element-type '(unsigned-byte 16)
                                                        :initial-contents '(256 65535 41)))
              (wide #.(make-array 2 :element-type '(unsigned-byte 64)
                                    :initial-contents '(0 18446744073709551615)))
              (delta #.(make-array 2 :element-type '(signed-byte 64)
                                     :initial-contents '(-9223372036854775808 -1)))
              (real #.(make-array 1 :element-type 'single-float :initial-element -0.25f0))
              (samples #.(make-array 3 :element-type '(signed-byte 16)
                                      :initial-contents '(-32768 -1 32767))))
          (when (and (typep words '(simple-array (unsigned-byte 16) (*)))
                     (typep samples '(simple-array (signed-byte 16) (*)))
                     (typep wide '(simple-array (unsigned-byte 64) (2)))
                     (= (aref wide 1) 18446744073709551615)
                     (= (aref delta 0) -9223372036854775808)
                     (eql (aref real 0) -0.25f0)
                     (= (aref samples 0) -32768) (= (aref samples 1) -1)
                     (= (aref samples 2) 32767) (= (aref words 1) 65535))
            (values (parse-integer (format nil "~D" (add-offset (aref words 2)))))))"""))
    run(producer, """
(defun main ()
  (multiple-value-bind (output warnings failure) (apply 'compile-file "package.lisp" '(:verbose nil))
    (assert (and output (not warnings) (not failure)))
    (load output))
  (load (make-string-input-stream
         "(defun build-consumer (input output) (compile-file input :output-file output :verbose nil))"))
  (load (funcall (find-symbol "BUILD-CONSUMER" :cl-user) "consumer.lisp" "other.fasl"))
  (funcall (find-symbol "ANSWER" :egcl-asdf-probe)))
""")
    assert (producer / "compiled.log").read_text() == "package\nconsumer\n"
    for name in ("package.fasl", "other.fasl"):
        data = (producer / name).read_bytes()
        assert data.startswith(b"\0EGF") and b"EGC1" in data
        assert int.from_bytes(data[48:52], "little") == zlib.adler32(data[52:])
        (consumer / name).write_bytes(data)
    original = (producer / "package.fasl").read_bytes()
    assert original[4] == 5 and original[10:12] == bytes([primitive, 11]), original[:13]
    for name, offset in (("version", 4), ("target", 5), ("abi", 6),
                         ("tag", 7), ("call", 8), ("map", 9), ("primitive", 10), ("schema", 11), ("build", 12), ("payload", -1)):
        data = bytearray(original)
        if name == "version":
            data[offset] = 4  # Previous format without Core/native bindings.
        elif name == "schema":
            data[offset] = 10  # No division or rational accessor failure links.
        else:
            data[offset] ^= 1
        (consumer / name).write_bytes(data)
    # Damage the last object while preserving the outer checksum. The
    # preceding DEFPACKAGE must not execute before object verification.
    damaged = bytearray(original)
    damaged[damaged.index(b"EGC1")] ^= 1
    damaged[48:52] = zlib.adler32(damaged[52:]).to_bytes(4, "little")
    (consumer / "object").write_bytes(damaged)
    # Reject malformed code records before DEFPACKAGE can take effect.
    base = original.index(b"EGC1")
    fixes = int.from_bytes(original[base + 48:base + 52], "little")
    compact = bool(fixes & 0x80000000)
    fixup_count = fixes & 0x7fffffff
    assert fixup_count
    calls = int.from_bytes(original[base + 52:base + 56], "little")
    state = base + 60 + (5 if compact else 12) * fixup_count + 4 * (calls & 0x3fffffff)
    fix_kind = base + 62 if compact else base + 64
    state_kind = state + 2 if compact else state + 4
    for name, offset, mask in (("width", base + 51, 128), ("fix-kind", fix_kind, 255),
                               ("state-kind", state_kind, 255)):
        damaged = bytearray(original)
        damaged[offset] ^= mask
        damaged[48:52] = zlib.adler32(damaged[52:]).to_bytes(4, "little")
        (consumer / name).write_bytes(damaged)
    # The expander comes after DEFPACKAGE. A valid keyword with the
    # wrong operand count must fail even when no T2 code is requested.
    opcode = b"\x11\x07\0\0\0KEYWORD\x04\0\0\0COPY"
    at = original.index(opcode) + len(opcode) - 4
    start = original.rindex(b"EMG1", 0, at)
    assert original[56:at].count(b"EMG1") > 1

    def bad_operands(name, replacement, index=None, token=None):
        damaged = bytearray(original)
        if index is not None:
            damaged[index:index + 2] = token.to_bytes(2, "little")
        damaged[at - 4:at + 4] = len(replacement).to_bytes(4, "little") + replacement
        if len(replacement) != 4:
            for where in (44, start - 4):
                size = int.from_bytes(original[where:where + 4], "little")
                damaged[where:where + 4] = (size + len(replacement) - 4).to_bytes(4, "little")
        damaged[48:52] = zlib.adler32(damaged[52:]).to_bytes(4, "little")
        (consumer / name).write_bytes(damaged)

    bad_operands("surplus", b"POLL")
    bad_operands("missing", b"CONS")
    sys.path.insert(0, str(root / "bench/fasl"))
    from layout import records
    graph = original[start:start + int.from_bytes(original[start - 4:start], "little")]
    nodes = list(records(graph))
    copy_id = next(i for i, (record, _) in enumerate(nodes) if record == opcode)
    edges = [refs for _, refs in nodes]
    _, program, bodies, _ = edges[0]
    # Reject malformed FOPs in the last action before the first package
    # definition runs, even with a fresh checksum and valid native text.
    assert nodes[program][0][0] == 12
    pc = start + 8 + sum(len(record) for record, _ in nodes[:program]) + 5
    ops = nodes[program][0][5:]
    assert ops[0] == 0 and ops[1:-1] == bytes([32]) * len(edges[bodies])
    assert ops[-1] == 76  # DEFINE-MACRO
    for name, index, value in (("ref", 0, 1), ("underflow", 0, 18),
                               ("body-op", 1, 255), ("defer", 1, 33),
                               ("effect", len(ops)-1, 255),
                               ("no-code", len(ops)-1, 64)):
        damaged = bytearray(original)
        damaged[pc + index] = value
        damaged[48:52] = zlib.adler32(damaged[52:]).to_bytes(4, "little")
        (consumer / name).write_bytes(damaged)
    vectors = [edges[edges[body][1]][4] for body in edges[bodies]]
    words, dictionary = next(edges[i] for i in vectors if copy_id in edges[edges[i][1]])
    assert nodes[words][0][0] == 12
    base = start + 8 + sum(len(record) for record, _ in nodes[:words]) + 5
    tokens = nodes[words][0][5:]
    ids = [int.from_bytes(tokens[i:i + 2], "little") for i in range(0, len(tokens), 2)]
    copy_token = 32768 + edges[dictionary].index(copy_id)
    pos = ids.index(copy_token)
    assert pos >= 2 and ids[pos - 2] == 4
    assert all(ids[pos + j] < 32768 for j in (1, 2))
    dst = base + 2 * (pos + 1)
    bad_operands("home", b"COPY", dst, copy_token)
    bad_operands("source-home", b"COPY", dst + 2, copy_token)
    # Opaque immediates still require a valid dictionary reference.
    bad_operands("immediate", b"SYMBOL", dst + 2, 32768 + len(edges[dictionary]))
    bad_operands("unsigned", b"CALL", dst + 2, copy_token)
    bad_operands("dictionary", b"COPY", dst, 32768 + len(edges[dictionary]))
    # Extend only the octet payload by one byte. Keep the graph, file
    # length and checksum consistent so preflight reaches the odd count.
    odd = bytearray(original)
    odd[base:base] = b"\0"
    for where in (44, start - 4, base - 4):
        size = int.from_bytes(odd[where:where + 4], "little")
        odd[where:where + 4] = (size + 1).to_bytes(4, "little")
    odd[48:52] = zlib.adler32(odd[52:]).to_bytes(4, "little")
    (consumer / "odd").write_bytes(odd)
    (consumer / "truncated").write_bytes(original[:-1])
    # Add an unreferenced node to a real graph. A skipped check would
    # let the original package action execute. Keep all framing valid.
    def word(n):
        return n.to_bytes(4, "little")

    def extra_node(record):
        size = int.from_bytes(original[52:56], "little")
        graph = original[56:56 + size]
        assert graph[:4] == b"EMG1"
        count = int.from_bytes(graph[4:8], "little")
        graph = graph[:4] + word(count + 1) + graph[8:] + record
        payload = word(len(graph)) + graph + original[56 + size:]
        return original[:44] + word(len(payload)) + word(zlib.adler32(payload)) + payload

    def integer(sign, width, magnitude):
        return bytes([3, sign]) + word(width) + magnitude.to_bytes(width, "little")

    invalid = [bytes([4]) + word(code) for code in (0xd800, 0xdfff, 0x110000)]
    invalid += [bytes([25]) + word(2) + b"A", bytes([25]) + word(0xffffffff)]
    invalid += [bytes([18]) + word(0xffffffff), bytes([18]) + bytes(3)]
    invalid += [bytes([19]) + edges for edges in
                (bytes(3), bytes.fromhex("ffff0000"), bytes.fromhex("0000ffff"))]
    # The final packed reference must be entirely inside this graph
    # and point to a node, even when its low byte is a valid index.
    for tag in (bytes([6]), bytes([13, 0])):
        invalid.extend(tag + word(2) + word(0) + last
                       for last in (word(0)[:3], word(1 << 24), word(0xffffffff)))
    invalid += [bytes([14, 255]), bytes([16, 0]) + word(1) + bytes(2)]
    # Inline keys and values are words, not node IDs. Check ordering
    # and complete pairs before the first effect, even in dead records.
    invalid += [bytes([20, test]) + word(n) + fields for test, n, fields in (
        (4, 0, b""), (0, 1, bytes(2)), (1, 2, bytes(3)),
        (2, 4, bytes(8)), (3, 4, b"\x01" + bytes(7)), (0, 131074, b""))]
    invalid += [bytes([17]) + word(0xffffffff) + word(2) + b"A",
                bytes([17]) + word(0xfffffffe)]
    for tag in (bytes([15]), bytes([16, 0])):
        invalid.extend(tag + word(2) + bytes(2) + last
                       for last in (bytes(1), bytes([255, 255])))
        invalid.append(tag + word(0xfffffffe))
    invalid += [integer(1, 0, 0), integer(2, 1, 1), integer(0, 2, 1)]
    # Magnitudes beyond the fixnum range are canonical bignums.
    wide = [integer(0, 8, 1 << 62), integer(1, 8, (1 << 62) + 1), integer(0, 9, 1 << 64)]
    for i, record in enumerate(wide):
        (consumer / f"wide{i}").write_bytes(extra_node(record))
    for i, record in enumerate(invalid):
        (consumer / f"bad{i}").write_bytes(extra_node(record))
    (consumer / "boundary").write_bytes(extra_node(integer(1, 8, 1 << 62)))
    trace = run(consumer, """
(defun main ()
  (dolist (file '("version" "target" "abi" "tag" "call" "map" "primitive" "schema" "build" "payload" "truncated" "object"
                  "width" "fix-kind" "state-kind"
                  "surplus" "missing" "home" "source-home" "immediate"
                  "unsigned" "dictionary" "odd" "ref" "underflow" "body-op" "defer"
                  "effect" "no-code" BAD-NODES))
    (assert (handler-case (progn (load file) nil) (error () t)))
    (assert (null (find-package :egcl-asdf-probe))))
  (load "boundary")
  (load "wide0")
  (load "wide1")
  (load "wide2")
  (load "other.fasl")
  (funcall (find-symbol "ANSWER" :egcl-asdf-probe)))
""".replace("BAD-NODES", " ".join(f'"bad{i}"' for i in range(len(invalid)))))
    assert not (consumer / "compiled.log").exists()
    # One helper per successful LOAD after the rejected files: boundary,
    # three wide integers and other.fasl.
    assert "helpers=5 " in trace.split("tier=T1")[-1], trace
print("Native FASL macro, consumer, source-free load and corruption checks passed.")

# Identical text may have different element types, even within one body.
with tempfile.TemporaryDirectory() as build:
    directory = Path(build)
    source = directory / "strings.lisp"
    source.write_text("""
(defun strings () (list "ÿ" #.(make-string 1 :initial-element #\\ÿ) '("x" "λ")))
""")
    run(directory, """
(defun main ()
  (let ((*readtable* (copy-readtable nil)))
    (setf (egcl-ext:readtable-base-char-preference *readtable*) :strings)
    (apply 'compile-file "strings.lisp" '(:output-file "strings.fasl" :verbose nil)))
  42)
""")
    source.unlink()
    run(directory, """
(defun main ()
  (load "strings.fasl")
  (destructuring-bind (base wide nested) (funcall 'strings)
    (assert (equal base wide))
    (assert (typep base 'simple-base-string))
    (assert (eq (array-element-type wide) 'character))
    (assert (equal nested '("x" "λ")))
    (assert (equal (mapcar #'array-element-type nested) '(base-char character))))
  42)
""")
