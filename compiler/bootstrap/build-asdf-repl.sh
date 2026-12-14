#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
root=$PWD
compiler/bootstrap/build-cold.sh
work=$(mktemp -d "$root/target/release/.asdf-repl.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
cat lisp/asdf.lisp compiler/bootstrap/asdf-repl.lisp >"$work/repl.lisp"
cd "$work"
env -i PATH=/nonexistent HOME="$work" "$root/target/release/egcl" --cold-file "$root/build/compiler.cold" repl.lisp
mv -f egcl-asdf "$root/target/release/egcl-asdf"
