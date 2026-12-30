#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Publish the draft GitHub release of a version tag with the packages that
# its tag builds made.
#   packaging/publish-release.sh vX.Y.Z [--check]
# --check verifies the packages and stops before it changes the release.
# Needs gh, with GH_REPO set or run inside a clone.
set -euo pipefail

tag=${1:-} mode=${2:-}
[[ $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] && [[ -z $mode || $mode == --check ]] || {
    echo "usage: $0 vX.Y.Z [--check]" >&2
    exit 2
}
version=${tag#v}
repo=${GH_REPO:-$(gh repo view --json nameWithOwner -q .nameWithOwner)}
export GH_REPO=$repo
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
die() { echo "publish-release: $*" >&2; exit 1; }

# The commits endpoint resolves an annotated tag to its commit.
commit=$(gh api "repos/$repo/commits/refs/tags/$tag" -q .sha)

draft=$(gh release view "$tag" --json isDraft -q .isDraft) ||
    die "create a draft release with notes for $tag first"
[[ $draft == true ]] || die "$tag is already published"

# Take packages only from the newest build of the tag itself.
for workflow in packages.yml windows.yml wasm.yml lisps.yml; do
    run=$(gh api "repos/$repo/actions/workflows/$workflow/runs?event=push&branch=$tag&head_sha=$commit&per_page=1" \
        -q '.workflow_runs[0] | [.id, .conclusion // .status] | @tsv')
    read -r id result <<<"$run"
    [[ $result == success ]] || die "$workflow has no successful run for $tag (${result:-none})"
    echo "$workflow: run $id"
    if [[ $workflow != lisps.yml ]]; then gh run download "$id" --dir "$work/$workflow"; fi
done

mkdir "$work/out"
for dir in packages.yml/egcl-linux-{x86_64,aarch64,s390x,ppc64le} \
    packages.yml/egcl-android-aarch64 windows.yml/egcl-windows-x64-preview \
    wasm.yml/egcl-wasm64; do
    (cd "$work/$dir" && sha256sum --check --strict SHA256SUMS)
    cp -n "$work/$dir"/eg* "$work/out/"
done

{
    printf '%s\n' "egcl-$version-1."{src,x86_64,aarch64,s390x,ppc64le}.rpm \
        "egcl_$version-1_"{amd64,arm64,s390x,ppc64el}.deb
    for name in egscm egclj egpy; do
        printf '%s\n' "$name-$version-1.x86_64.rpm" "${name}_$version-1_amd64.deb"
    done
    printf '%s\n' {egcl,egscm,egclj,egpy}"-linux-x86_64-$version.tar.gz"
    for target in {aarch64,s390x,ppc64le}-linux aarch64-android; do
        printf '%s\n' "egcl-target-$target-$version-1.x86_64.rpm" \
            "egcl-target-${target}_$version-1_amd64.deb"
    done
    printf '%s\n' "egcl-target-android-$version-1.noarch.rpm" \
        "egcl-target-android_$version-1_all.deb" \
        "egcl-aarch64-android-$version.tar.gz" \
        "egcl-wasm64-$version.tar.gz" \
        "egcl-$version-windows-x64-setup.exe"
} | LC_ALL=C sort >"$work/expected"
cd "$work/out"
# shellcheck disable=SC2012 # The names contain no spaces or newlines.
ls | LC_ALL=C sort | diff "$work/expected" - || die "the packages differ from the expected list"
sha256sum eg* >"$work/SHA256SUMS"
mv "$work/SHA256SUMS" .
echo "Verified $(wc -l <SHA256SUMS) packages for $tag at $commit"
cat SHA256SUMS
[[ $mode != --check ]] || exit 0

# A failed run can be repeated: the release stays a draft until GitHub
# reports the digest of every file.
gh release upload "$tag" --clobber ./*
gh release view "$tag" --json assets \
    -q '.assets[] | (.digest | ltrimstr("sha256:")) + "  " + .name' | LC_ALL=C sort >"$work/remote"
sha256sum -- * | LC_ALL=C sort | diff - "$work/remote" || die "the uploaded files differ"
gh release edit "$tag" --draft=false
