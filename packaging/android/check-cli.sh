#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Run the device archives, without any tools or JVM on the guest's PATH.
set -euo pipefail
cd "$(dirname "$0")/../.."
source packaging/linux/version.sh
work=$(mktemp -d "$PWD/target/.android-check.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
run=(${EGCL_CROSS_RUNNER:+"$EGCL_CROSS_RUNNER"})
for language in egcl egscm egclj; do
    archive=$language-aarch64-android
    tar -xzf "target/packages/$archive-$version.tar.gz" -C "$work"
    dir=$work/$archive
    exe=$dir/$language
    test -x "$exe"
    for notice in LICENSE LICENSE.classpath-exception NOTICE UNICODE-LICENSE.txt; do
        test -s "$dir/$notice"
    done
    readelf -h "$exe" | grep -E 'Machine:.*AArch64'
    if readelf -l -d "$exe" | grep -E 'INTERP|NEEDED'; then
        echo "Expected a static Android executable: $language" >&2
        exit 1
    fi
done

cd "$work"
test -s egscm-aarch64-android/SRFI-NOTICES.txt
check() {
    local language=$1 expected=$2
    shift 2
    local dir="$work/$language-aarch64-android"
    (cd "$dir" && env -i HOME="$work" PATH=/nonexistent "${run[@]}" "./$language" "$@") >actual
    diff -u <(printf '%s\n' "$expected") actual
    echo "$language $* passed"
}
check egcl '(42 "ARM64" T T)' --no-userinit <<'EOF'
(list (+ 40 2) (machine-type) (and (member :android *features*) t) (stringp (asdf:asdf-version)))
EOF
check egscm '(42 100)' escape.scm
check egscm '%%%% Starting test lists
# of expected passes      2' srfi.scm
check egclj '[40 42 :ok]' vector.clj
check egclj '[[cedar 2] [fir 4] [pine 2]]' histogram.clj
