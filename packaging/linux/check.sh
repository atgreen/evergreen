#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

set -euo pipefail
cd "$(dirname "$0")/../.."
(cd target/packages && sha256sum -c SHA256SUMS)
hash=$(sha256sum target/release/egcl | cut -d' ' -f1)
for distro in docker.io/library/ubuntu:24.04 registry.fedoraproject.org/fedora:44; do
    "${CONTAINER_ENGINE:-docker}" run --network=none --rm \
        -v "$PWD/target/packages:/packages:ro,Z" "$distro" sh -ec '
        if command -v dpkg >/dev/null; then
            dpkg -i /packages/*.deb
            echo "$1  /usr/bin/egcl" | sha256sum -c -
        else
            rpm -i /packages/*.x86_64.rpm
            rpm -V egcl
        fi
        egcl --version
        answer=$(echo "(list (+ 40 2) (stringp (asdf:asdf-version)))" | env PATH=/nonexistent /usr/bin/egcl)
        test "$answer" = "(42 T)"
    ' sh "$hash"
done
