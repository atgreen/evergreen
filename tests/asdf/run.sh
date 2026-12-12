#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
case ${1:-egcl} in
  reader) cd "$root"
          exec sbcl --noinform --no-sysinit --no-userinit --script tests/asdf/read-package.lisp ;;
  egcl) implementation="Evergreen Common Lisp"
        cargo build --offline --locked --release --manifest-path "$root/Cargo.toml" --bin egcl
        command=("$root/target/release/egcl" --tier "${TIER:-T1}" --provider "$root/lisp/asdf.lisp" --script check.lisp) ;;
  sbcl) implementation=SBCL
        command=(sbcl --noinform --no-sysinit --no-userinit --non-interactive
                 --eval '(assert (not (find-package :asdf)))'
                 --load "$root/lisp/asdf.lisp" --load check.lisp --eval '(main)') ;;
  *) echo "Usage: $0 [egcl|sbcl|reader]" >&2; exit 2 ;;
esac
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cp "$root"/tests/asdf/{egcl-asdf-probe.asd,package.lisp,consumer.lisp,check.lisp} "$work/"
cd "$work"
export HOME="$work" XDG_CACHE_HOME="$work/cache" XDG_CONFIG_HOME="$work/config"
export CL_SOURCE_REGISTRY="(:source-registry :ignore-inherited-configuration)"
unset ASDF_OUTPUT_TRANSLATIONS
printf 'package\nconsumer\n' >expected.log
for phase in cold warm; do
  echo "$implementation $phase"
  "${command[@]}" | tee "$phase.log"
  grep -Fxq "EGCL-ASDF-PASS $implementation 3.3.7" "$phase.log"
  # A fresh process must reuse both compiled files on the second run.
  diff -u expected.log compiled.log
done
