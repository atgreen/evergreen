#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Verify the restored unit, including the distinction between prebuilt
# definitions and new code compiled by this REPL.
set -euo pipefail
home=$(mktemp -d)
trap 'rm -rf -- "$home"' EXIT
output=$(env -i PATH=/nonexistent HOME="$home" "$1" <<'LISP'
(defun fresh-release-probe (x) (+ 1 x))
(list (egcl-ext:function-tier 'egcl.xc::lower-seed)
      (egcl-ext:function-tier 'asdf:asdf-version)
      (egcl-ext:function-tier 'car)
      (egcl-ext:function-tier 'fresh-release-probe)
      (fresh-release-probe 41))
(let ((bad (make-symbol "BAD")))
  (handler-case (funcall (symbol-function 'length) bad)
    (type-error (c)
      (list (eq bad (type-error-datum c)) (type-error-expected-type c)))))
LISP
)
if [[ $output != $'FRESH-RELEASE-PROBE\n(2 2 2 1 42)\n(T SEQUENCE)' ]]; then
    printf 'Unexpected release image result: %s\n' "$output" >&2
    exit 1
fi
