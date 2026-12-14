#!/bin/sh
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

set -eu
d=$1
sbcl --script abi/generate.lisp "$d"
sbcl --script bench/calls/emit.lisp "$d/abi.lisp" "$d/"
assemble() {
    cc -I"$d" -D"$2" -DID="$3" -DARITY="$4" -DHOMES="$5" -DCOUNT="$6" -DFRAME="${7:-16}" ${8:-} \
       -c bench/calls/probe.S -o "$d/body.o"
    for section in header fixups maps resumes text; do
        objcopy -O binary -j ".$section" "$d/body.o" "$d/$section"
    done
    cat "$d/header" "$d/fixups" "$d/maps" "$d/resumes" "$d/text" >"$d/P-$1"
    cmp "$d/T-$1" "$d/P-$1"
}
assemble loop LOOP 1 2 2 1
assemble pressure LOOP 4 6 6 5 48 -DPRESSURE
assemble link LINK 2 1 1 1
assemble step1 STEP 3 1 2 1
assemble step8 STEP 10 1 2 8
