#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# With no argument check both packages. "deb" installs the .deb on Ubuntu
# and compares it with target/release/egcl; "rpm" installs the RPM on
# Fedora and verifies its files.
set -euo pipefail
cd "$(dirname "$0")/../.."
part=${1:-all}
distros=()
hash=
case "$part" in
    all) distros=(docker.io/library/ubuntu:24.04 registry.fedoraproject.org/fedora:44) ;;
    deb) distros=(docker.io/library/ubuntu:24.04) ;;
    rpm) distros=(registry.fedoraproject.org/fedora:44) ;;
    *) echo "usage: $0 [deb|rpm]" >&2; exit 2 ;;
esac
if [[ -f target/packages/SHA256SUMS ]]; then
    (cd target/packages && sha256sum -c SHA256SUMS)
fi
if [[ $part != rpm ]]; then
    packaging/linux/check-archives.sh
    hash=$(sha256sum target/release/egcl | cut -d' ' -f1)
fi
for distro in "${distros[@]}"; do
    "${CONTAINER_ENGINE:-docker}" run --network=none --rm -i \
        -v "$PWD/target/packages:/packages:ro,Z" "$distro" sh -ec '
        if command -v dpkg >/dev/null; then
            # The minimal Ubuntu image excludes manual pages by default.
            dpkg --path-include="/usr/share/man/*" --path-include="/usr/share/doc/*" \
                -i /packages/egscm_*.deb /packages/egclj_*.deb /packages/egpy_*.deb </dev/null
            sh -s
            dpkg --path-include="/usr/share/man/*" -i /packages/egcl_*.deb
            echo "$1  /usr/bin/egcl" | sha256sum -c -
        else
            rpm -i /packages/egscm-*.x86_64.rpm /packages/egclj-*.x86_64.rpm /packages/egpy-*.x86_64.rpm </dev/null
            sh -s
            rpm -i /packages/egcl-[0-9]*.x86_64.rpm
            rpm -V egcl egscm egclj egpy
        fi
        egcl --version
        test -s /usr/share/man/man1/egclctl.1.gz
        env PATH=/nonexistent /usr/bin/egclctl --version
        EGCL_DIAGNOSTICS=1 egcl --no-init --eval "(progn (sleep 3) (egcl-ext:exit))" &
        pid=$!
        for attempt in 1 2 3 4 5 6 7 8 9 10; do
            if egclctl "$pid" report --json > /tmp/egcl-report; then break; fi
            sleep 0.1
        done
        grep -Fq "\"pid\":$pid," /tmp/egcl-report
        wait "$pid"
        egcl --no-init --eval "(asdf:load-system \"egcl-embed-asdf\")"
        answer=$(echo "(list (+ 40 2) (stringp (asdf:asdf-version)))" | env PATH=/nonexistent /usr/bin/egcl)
        test "$answer" = "(42 T)"
    ' sh "$hash" < packaging/linux/check-languages.sh
done
