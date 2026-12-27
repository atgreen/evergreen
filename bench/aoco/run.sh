#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Time the kernels whose names match PATTERN, in ns per iteration.
# Usage: bench/aoco/run.sh LISP [PATTERN ...]   (LISP: an egcl path or sbcl)
# Promotion to T2 lands between inputs, so each warm-up is its own form.
set -euo pipefail
kernels=$(cd "$(dirname "$0")" && pwd)/kernels.lisp
lisp=${1:?usage: $0 LISP [PATTERN ...]}
shift
if [[ $(basename "$lisp") == sbcl* ]]; then options=(--noinform --no-userinit --no-sysinit); else options=(--no-init --noinform); fi
for pattern in "${@:-d}"; do
    {
        echo "(load \"$kernels\")"
        for f in $(grep -oE '^\(k d[0-9]+-[^ ]*' "$kernels" | cut -c4- | grep -i -- "$pattern"); do
            for _ in {1..20}; do echo "(warm '$f)"; done
            echo "(timing '$f)"
        done
    } | "$lisp" "${options[@]}" 2>&1 | grep -aoE 'D[0-9]+-[A-Z0-9=]+ [0-9.]+ ([0-9]|sbcl)'
done
