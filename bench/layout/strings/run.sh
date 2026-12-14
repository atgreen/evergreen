#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

set -euo pipefail
cd "$(dirname "$0")"
out=$(mktemp -d)
trap 'rm -rf -- "$out"' EXIT
sbcl --version
sbcl --noinform --non-interactive --eval '
  (dolist (c (list #\a #\é #\λ #\😀))
    (dolist (n (list 5 64))
      (let ((s (make-string n :element-type (quote character) :initial-element c)))
        (format t "~C ~D CHARACTER ~D bytes" c (length s) (sb-ext:primitive-object-size s))
        (when (typep c (quote base-char))
          (format t " BASE-CHAR ~D bytes"
                  (sb-ext:primitive-object-size (coerce s (quote simple-base-string)))))
        (terpri))))'
java -version
javac -encoding UTF-8 -d "$out" Sizes.java
echo 'Premain-Class: Sizes' >"$out/manifest"
jar cfm "$out/sizes.jar" "$out/manifest" -C "$out" Sizes.class
java --add-opens java.base/java.lang=ALL-UNNAMED -javaagent:"$out/sizes.jar" -cp "$out" Sizes
