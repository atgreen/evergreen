#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
root=$PWD
case "${1-}" in
    '') heat=0; binary=egcl-asdf ;;
    --profile) heat=1; binary=egcl-asdf-profile ;;
    *) echo "usage: $0 [--profile]" >&2; exit 2 ;;
esac
compiler/bootstrap/build-cold.sh
work=$(mktemp -d "$root/target/release/.asdf-repl.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
cat lisp/asdf.lisp compiler/bootstrap/asdf-repl.lisp >"$work/repl.lisp"
cd "$work"
env -i PATH=/nonexistent HOME="$work" EGCL_T1_HEAT="$heat" \
    "$root/target/release/egcl" --cold-file "$root/build/compiler.cold" repl.lisp
mv -f egcl-asdf "$root/target/release/$binary"
