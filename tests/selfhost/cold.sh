#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
out=$(mktemp -d)
trap 'rm -rf -- "$out"' EXIT
compiler/bootstrap/build-cold.sh "$out/image"
bin=$PWD/target/release/egcl
# Do not rely on provider files, repo paths, host init files or a Lisp
# executable on PATH. The expression is supplied after the build.
cd "$out"
cold() {
    env -i PATH=/nonexistent "$bin" --cold image "$@"
}
check() {
    local expected=$1
    shift
    cold "$@" >actual
    diff -u <(printf '%s\n' "$expected") actual
}
reject() {
    local expected=$1
    shift
    if cold "$@" >actual 2>error; then
        echo "Unexpected successful compilation of $1" >&2
        exit 1
    fi
    grep -Fq "$expected" error || { cat error >&2; exit 1; }
}
check 42 '(lambda (x) (+ x 1))' 41
check 17 '(lambda (u v) (- (+ u 7) v))' 15 5
check $'8\n5' '(lambda (n) (let ((v (+ n 2))) (values v (- n 1))))' 6
check 5/2 '(lambda (x) (+ x 1))' 3/2
check '(9)' '(lambda (n) (cons n nil))' 9
check '(1 :OK 3)' "(lambda () '(1 :ok 3))"
check '"λ"' '(lambda (n) (if (eq n 0) "λ" "bad"))' 0
reject 'wrong lambda argument count' '(lambda (x) x)'
reject 'Expected one lambda expression' '(lambda (x) x) 0' 2
reject 'Unknown seed expression' '(lambda (x) y)' 17
printf 'bad' >image
reject 'invalid cold image' '(lambda () 1)'
echo 'Cold T1 compiled, installed and invoked fresh lambdas without a host on PATH.'
