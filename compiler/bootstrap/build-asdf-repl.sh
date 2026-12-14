#!/usr/bin/env bash
# Compatibility entry point for existing benchmark and profiling scripts.
set -euo pipefail
cd "$(dirname "$0")/../.."
case "${1-}" in
    ''|--profile) exec compiler/bootstrap/build-cold.sh "$@" ;;
    *) echo "usage: $0 [--profile]" >&2; exit 2 ;;
esac
