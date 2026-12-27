#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

set -euo pipefail
cd "$(dirname "$0")/../.."
out=$(mktemp -d)
trap 'rm -rf -- "$out"' EXIT
host=(sbcl --noinform --no-sysinit --no-userinit)
"${host[@]}" --script abi/generate.lisp "$out"
cat "$out/abi.lisp" compiler/core.lisp >"$out/module.lisp"
"${host[@]}" --non-interactive --load "$out/module.lisp" --load tests/selfhost/cases.lisp \
    --eval '(egcl.abi::contract-inputs)' >"$out/input.lisp"
cat "$out/module.lisp" "$out/input.lisp" tests/selfhost/core.lisp >"$out/core.lisp"
# The prefix ends at a definition boundary. Keep the byte writer, labels,
# relocations and profile stubs exactly as they appear in the compiler.
cat "$out/abi.lisp" >"$out/emitter.lisp"
sed '/^(defun emit-character /,$d' compiler/template.lisp >>"$out/emitter.lisp"
cat tests/selfhost/emitter.lisp >>"$out/emitter.lisp"
cat "$out/abi.lisp" tests/selfhost/destructure.lisp >"$out/destructure.lisp"
cat "$out/abi.lisp" tests/selfhost/library.lisp >"$out/library.lisp"
cat "$out/abi.lisp" tests/selfhost/output.lisp >"$out/output.lisp"
cat "$out/abi.lisp" tests/selfhost/strings.lisp >"$out/strings.lisp"
# Exercise the real reader entry through character tokens.
{
    cat "$out/abi.lisp"
    sed '/^(defun registered-package /,$d' compiler/bootstrap/world.lisp
    sed '/^(defun symbol-home /,$d' compiler/bootstrap/literals.lisp
    sed '/^(defun token /,$d' compiler/bootstrap/reader.lisp
    cat tests/selfhost/input.lisp
} >"$out/input-stream.lisp"
# Include the real package lookup and the complete TOKEN definition.
{
    cat "$out/abi.lisp"
    sed '/^(defparameter \*composed-accessors\*/,$d' compiler/bootstrap/world.lisp
    sed '/^(defun symbol-home /,$d' compiler/bootstrap/literals.lisp
    sed '/^(defun lower-backquote /,$d' compiler/bootstrap/reader.lisp
    cat tests/selfhost/integer.lisp
} >"$out/integer.lisp"
# The cold reader needs the world structure and package operations.
# MAKE-WORLD installs literal graph validation later in bootstrap.
{
    cat "$out/abi.lisp"
    sed '/^(defparameter \*composed-accessors\*/,$d' compiler/bootstrap/world.lisp
    sed '/^(defun symbol-home /,$d' compiler/bootstrap/literals.lisp
    cat compiler/bootstrap/reader.lisp
    # Supply the source text, never forms pre-read by the bootstrap host.
    printf '(defun core-source () "'
    sed 's/[\\"]/\\&/g' compiler/core.lisp
    printf '")\n'
    cat tests/selfhost/reader.lisp
} >"$out/reader.lisp"
# Exercise the actual session and expander builder before COMPILE is live.
{
    cat "$out/abi.lisp"
    sed '/^(defparameter \*composed-accessors\*/,$d' compiler/bootstrap/world.lisp
    sed -n '
        1,/^(defstruct (environment /{ /^(defstruct (environment /!p; }
        /^(defun standard-name /,/^$/p
        /^(defun definition-body /,/^$/p
        /^(defun named-function-body /,/^$/p
        /^(defun call-name /,/^$/p
    ' compiler/bootstrap/expand.lisp
    sed -n '/^(defun expander-lambda /,/^$/p' compiler/bootstrap/expand.lisp
    cat tests/selfhost/expander.lisp
} >"$out/expander.lisp"
# Keep the actual literal pool and encoder together with session storage.
{
    cat "$out/abi.lisp"
    sed '/^(defparameter \*composed-accessors\*/,$d' compiler/bootstrap/world.lisp
    sed '/^(defstruct (environment /,$d' compiler/bootstrap/expand.lisp
    sed -n '/^(defun symbol-home /,/^$/p' compiler/bootstrap/literals.lisp
    # FRONT.LISP's literal pool asks whether the session is live.
    sed -n '/^(defun live-literal-session-p /,/^$/p' compiler/bootstrap/environment.lisp
    sed '/^(defun standard-function-name-p /,$d' compiler/front.lisp
    cat tests/selfhost/words.lisp
} >"$out/words.lisp"
cat "$out/abi.lisp" tests/selfhost/typecase.lisp >"$out/typecase.lisp"
# Run the compiler's actual stage-zero and target bit adapters.
{
    cat "$out/abi.lisp"
    echo '(defpackage #:egcl.xc (:use #:cl))'
    sed '/^(defun symbol-home /,$d' compiler/bootstrap/literals.lisp
} >"$out/codecs.lisp"
cat "$out/codecs.lisp" tests/selfhost/complex.lisp >"$out/complex.lisp"
# Exercise both halves of the literal codec with a minimal package world.
{
    cat "$out/abi.lisp"
    sed '/^(defparameter \*composed-accessors\*/,$d' compiler/bootstrap/world.lisp
    cat compiler/bootstrap/literals.lisp tests/selfhost/literals.lisp
} >"$out/literals.lisp"
cat "$out/abi.lisp" tests/selfhost/cold-library.lisp >"$out/cold-library.lisp"
cat "$out/abi.lisp" tests/selfhost/maphash.lisp >"$out/maphash.lisp"
cat "$out/abi.lisp" tests/selfhost/getf.lisp >"$out/getf.lisp"
cat "$out/abi.lisp" tests/selfhost/do.lisp >"$out/do.lisp"
cat "$out/abi.lisp" tests/selfhost/rotation.lisp >"$out/rotation.lisp"
cat "$out/abi.lisp" tests/selfhost/link.lisp >"$out/link.lisp"
cat "$out/abi.lisp" tests/selfhost/progv.lisp >"$out/progv.lisp"
cat "$out/abi.lisp" tests/selfhost/ratios.lisp >"$out/ratios.lisp"
cat "$out/abi.lisp" tests/selfhost/bits.lisp >"$out/bits.lisp"
for width in 32 64; do
    cat "$out/codecs.lisp" "tests/selfhost/binary$width.lisp" >"$out/binary$width.lisp"
done
cargo build --release --locked --offline --bin egcl-bootstrap
# Exercise both tiers on Linux AArch64. Keep the macOS probe at T1.
tiers=(T1 allocated)
case $(uname -sm) in "Darwin arm64") tiers=(T1) ;; esac
for module in core emitter destructure library output strings input-stream integer reader expander words typecase binary32 binary64 complex bits ratios literals progv maphash getf do rotation link cold-library; do
    "${host[@]}" --non-interactive --load "$out/$module.lisp" \
        --eval '(let ((*print-pretty* nil)) (format t "~{~S~%~}" (multiple-value-list (egcl.abi::main))))' >"$out/reference"
    for tier in "${tiers[@]}"; do
        target/release/egcl-bootstrap --tier "$tier" --script "$out/$module.lisp" >"$out/actual"
        diff -u "$out/reference" "$out/actual"
        if [[ $module == bits ]]; then
            for entry in bad-store bad-index bad-sbit bad-fill bad-bit; do
                if target/release/egcl-bootstrap --tier "$tier" --entry "$entry" --script "$out/bits.lisp" 2>"$out/error"; then
                    echo "Accepted $entry in $tier" >&2
                    exit 1
                fi
                # Check the datum and expected type where the runtime supplies both.
                match=-Fqx
                case "$(uname -m):$entry" in
                    x86_64:bad-store) expected='egcl: unhandled TYPE-ERROR: The value 2 is not of type BIT' ;;
                    x86_64:bad-index) expected='egcl: unhandled TYPE-ERROR: The value 65 is not of type (INTEGER 0 (65))' ;;
                    x86_64:bad-sbit) expected='egcl: unhandled TYPE-ERROR: The value #*0 is not of type (SIMPLE-ARRAY BIT)' ;;
                    x86_64:bad-bit) expected='egcl: unhandled TYPE-ERROR: The value #(1) is not of type (ARRAY BIT)' ;;
                    *:bad-sbit|*:bad-fill|*:bad-bit) match=-Eqx; expected='egcl: (type error|unhandled SIMPLE-TYPE-ERROR: Requirement .* failed|unhandled TYPE-ERROR: .*)' ;;
                    *) match=-Eqx; expected='egcl: (type error|unhandled TYPE-ERROR: .*)' ;;
                esac
                grep "$match" "$expected" "$out/error" || { cat "$out/error" >&2; exit 1; }
            done
        fi
        if [[ $module == complex ]]; then
            target/release/egcl-bootstrap --tier "$tier" --entry ratio-parts --script "$out/complex.lisp" 3/2 >"$out/ratio"
            diff -u <(printf 'T\nT\n3\nT\n') "$out/ratio"
            for expr in '(complex :bad)' '(complex 1 :bad)' '(realpart nil)' '(imagpart "bad")'; do
                if target/release/egcl-bootstrap --tier "$tier" --eval "$expr" 2>"$out/error"; then
                    echo "Accepted $expr in $tier" >&2
                    exit 1
                fi
                # Library checks signal a TYPE-ERROR; inline ones report the code.
                grep -Eq 'type error|TYPE-ERROR' "$out/error" || { cat "$out/error" >&2; exit 1; }
            done
        fi
        if [[ $module == binary64 ]]; then
            for entry in bad-low bad-high bad-double; do
                if target/release/egcl-bootstrap --tier "$tier" --entry "$entry" --script "$out/$module.lisp" 2>"$out/error"; then
                    echo "Accepted $entry in $tier" >&2
                    exit 1
                fi
                # An inline check reports the code; a library one signals TYPE-ERROR.
                grep -Eq 'type error|TYPE-ERROR' "$out/error" || { cat "$out/error" >&2; exit 1; }
            done
        fi
        if [[ $module == typecase ]]; then
            # Command-line ratios use the runtime's canonical numeric arena.
            target/release/egcl-bootstrap --tier "$tier" --entry classify --script "$out/$module.lisp" 3/2 >"$out/ratio"
            diff -u <(echo :RATIO) "$out/ratio"
        fi
    done
    case $module in
        core) detail=" ($(head -1 "$out/reference") operations)" ;;
        emitter) detail=" ($(head -1 "$out/reference") bytes)" ;;
        *) detail="" ;;
    esac
    echo "$module matched SBCL in ${tiers[*]}$detail."
done
