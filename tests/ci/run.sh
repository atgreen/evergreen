#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Called from the golden-output runners with their original stderr on fd 3.
# GNU timeout owns the process group and the deadline even during collection.
set -u
if [[ $1 != --monitor ]]; then
    limit=$1
    label=$2
    shift 2
    if [[ -z ${EGCL_CI_DIAGNOSTICS:-} ]]; then
        exec timeout -k 5 "$limit" "$@" 3>&-
    fi
    # Short budgets are used by the regression test.
    seconds=${limit%%.*}
    delay=$((seconds > 30 ? seconds - 30 : seconds / 2))
    exec timeout -k 5 "$limit" "$0" --monitor "$delay" "$label" "$@"
fi

delay=$2
label=$3
shift 3
ctl=egclctl
if [[ $1 == */* ]]; then ctl=${1%/*}/egclctl; fi
ctl=${EGCLCTL:-$ctl}
if [[ ${EGCL_CI_FLIGHT:-} == 1 ]]; then export EGCL_FLIGHT=1; fi
EGCL_DIAGNOSTICS=1 "$@" <&0 3>&- &
pid=$!
# Stay alive for timeout's KILL escalation if the child ignores TERM.
trap 'wait "$pid"; exit 124' TERM
sleep "$delay" &
timer=$!
wait -n -p first "$timer" "$pid"
result=$?
if [[ $first == "$pid" ]]; then
    kill "$timer" 2>/dev/null || :
    wait "$timer" 2>/dev/null || :
    exit "$result"
fi

collect() {
    local dir
    mkdir -p "$EGCL_CI_DIAGNOSTICS" || return
    dir=$(mktemp -d "$EGCL_CI_DIAGNOSTICS/$label.XXXXXXXX") || return
    echo "::group::EGCL approaching timeout ($label, pid $pid)"
    # Each response is bounded by the egclctl protocol. A failed query must
    # neither suppress later evidence nor change the child's exit status.
    timeout --foreground -k 1 3 "$ctl" "$pid" threads >"$dir/threads-1.log"
    timeout --foreground -k 1 4 "$ctl" "$pid" --rates 1 >"$dir/report.json"
    timeout --foreground -k 1 3 "$ctl" "$pid" threads >"$dir/threads-2.log"
    timeout --foreground -k 1 3 "$ctl" "$pid" memory >"$dir/memory.log"
    if [[ ${EGCL_FLIGHT:-} == 1 ]]; then
        timeout --foreground -k 1 3 "$ctl" "$pid" recording >"$dir/flight.json"
    fi
    cat "$dir"/threads-*.log "$dir/memory.log"
    echo "::endgroup::"
}
collect >&3 2>&1
wait "$pid"
