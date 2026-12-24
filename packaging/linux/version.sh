#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Sourced by the native and cross packagers from the repository root.
base=$(awk -F'"' '/^version = / {print $2; exit}' Cargo.toml)
[[ $base =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Invalid workspace version: $base" >&2; exit 1; }
case ${GITHUB_REF:-} in
    "refs/tags/v$base") version=$base ;;
    refs/tags/*) echo "Expected tag v$base, got $GITHUB_REF" >&2; exit 1 ;;
    *) version="$base~test.$(git log -1 --format=%ct).g$(git rev-parse --short=12 HEAD)" ;;
esac
