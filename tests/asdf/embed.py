# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""ASDF embeds selected assets before saving a standalone application."""
import json
import os
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
egcl = root / "target/release/egcl"
extension = root / "lib/egcl-embed"

with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp).resolve()
    project = work / "project"
    assets = project / "assets"
    (assets / "Europe").mkdir(parents=True)
    (assets / "Europe/Paris").write_bytes(b"\x00\xff")
    (assets / "UTC").symlink_to("Europe/Paris")
    (assets / "skip.txt").write_text("excluded")
    (project / "config").write_text("from image")
    target = work / "run"
    target.mkdir()
    (target / "config").write_text("from disk")
    (target / "other").write_text("disk only")
    env = dict(os.environ, HOME=tmp, XDG_CACHE_HOME=tmp + "/cache",
               CL_SOURCE_REGISTRY=f"(:source-registry (:directory {json.dumps(str(extension) + '/')}) "
                                  f"(:directory {json.dumps(str(project) + '/')}) :ignore-inherited-configuration)")

    def load(components, *args):
        (project / "fixture.asd").write_text(f"""
(asdf:defsystem "fixture"
  :defsystem-depends-on ("egcl-embed-asdf")
  :components ({components}))
""")
        return subprocess.run([egcl, "--no-init", "--eval", '(asdf:load-system "fixture")', *args],
                              cwd=work, env=env, capture_output=True, text=True, timeout=90)

    for kind in ("file", "tree"):
        result = load(f'(:embedded-{kind} "missing" :source "absent" :path "/app/missing")')
        assert result.returncode and "absent" in result.stderr, result

    (project / "app.lisp").write_text(f"""
(defun show ()
  (assert (equal (mapcar #'namestring (directory "{target}/zones/**/*.*"))
                 '("{target}/zones/Europe/Paris" "{target}/zones/UTC")))
  (assert (not (probe-file "{target}/zones/skip.txt")))
  (assert (equal (mapcar #'file-namestring (directory "{target}/*.*"))
                 '("config" "other")))
  (with-open-file (s "{target}/config")
    (assert (equal (read-line s) "from image")))
  (with-open-file (s "{target}/zones/UTC" :element-type '(unsigned-byte 8))
    (assert (and (= 0 (read-byte s)) (= 255 (read-byte s)))))
  (write-line "EMBED-OK")
  (egcl-ext:exit))
""")
    result = load(f"""
    (:embedded-tree "zones" :source "assets/" :path "{target}/zones/"
                    :only ("UTC" "Europe/*"))
    ("egcl-embed-asdf:embedded-file" "config" :source "config" :path "{target}/config")
    (:file "app")""", "--eval",
                  """(egcl-ext:save-lisp-and-die "app" :executable t :application t :toplevel #'show)""")
    assert result.returncode == 0, result
    for source in (assets / "UTC", assets / "Europe/Paris", project / "config"):
        source.unlink()
    app = subprocess.run([work / "app"], cwd=target, env={"PATH": "/nonexistent"},
                         capture_output=True, text=True, timeout=90)
    assert app.returncode == 0 and app.stdout.strip() == "EMBED-OK", app
