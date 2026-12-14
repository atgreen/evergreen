#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Compatibility entry point for existing benchmark and profiling scripts.
set -euo pipefail
cd "$(dirname "$0")/../.."
case "${1-}" in
    ''|--profile) exec compiler/bootstrap/build-cold.sh "$@" ;;
    *) echo "usage: $0 [--profile]" >&2; exit 2 ;;
esac
