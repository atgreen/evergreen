#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Run the shipped examples in a staging tree or an installed system.
set -eu
prefix=${1:-/usr}
home=$(mktemp -d)
trap 'rm -rf -- "$home"' EXIT
check_example() {
    output=$(env -i HOME="$home" PATH=/nonexistent "$prefix/bin/$1" "$prefix/share/doc/$1/$2")
    if [ "$output" != "$3" ]; then
        echo "$1 produced '$output', expected '$3'" >&2
        exit 1
    fi
    echo "$1 $2 -> $output"
}
check_example egscm escape.scm '(42 100)'
check_example egscm srfi.scm '%%%% Starting test lists
# of expected passes      2'
test -s "$prefix/share/doc/egscm/scheme.md"
env -i HOME="$home" PATH=/nonexistent "$prefix/bin/egscm" --build "$home/escape" \
    "$prefix/share/doc/egscm/escape.scm"
test "$(env -i HOME="$home" PATH=/nonexistent "$home/escape")" = '(42 100)'
echo "egscm built and ran a standalone application"
check_example egclj vector.clj '[40 42 :ok]'
check_example egclj histogram.clj '[[cedar 2] [fir 4] [pine 2]]'
test -s "$prefix/share/doc/egclj/lisps.md"
