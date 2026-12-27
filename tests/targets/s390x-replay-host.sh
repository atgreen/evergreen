#!/bin/sh
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# EGCL_HOST_LISP for native s390x builds, installed by s390x-remote.sh.
# A cross-compiler request (a private egcl-xc-*.lisp program) is answered
# with output SBCL made elsewhere from the same program and unit, keyed
# by their hash. An unknown request is saved, and the build fails so that
# s390x-remote.sh can answer it. Other stage-zero scripts run in
# EGCL_STAGE0, a bootstrap Lisp that takes FILE -- ARGS.
dir=${EGCL_REPLAY_DIR:?}
case $(basename "$1") in
    egcl-xc-*)
        # Arguments: PROGRAM -- --script UNIT ENTRY TIER
        key=$(cat "$1" "$4" | sha256sum | cut -c1-16)
        if [ -f "$dir/$key.bin" ]; then
            cat >/dev/null &
            exec cat "$dir/$key.bin"
        fi
        cp "$1" "$dir/request.lisp"
        cp "$4" "$dir/request-unit.lisp"
        echo "$6" >"$dir/request.tier"
        echo "$key" >"$dir/request.key"
        echo "replay host: no answer for $key" >&2
        exit 1 ;;
    *) exec "${EGCL_STAGE0:?}" "$@" ;;
esac
