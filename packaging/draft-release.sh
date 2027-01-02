#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Say whether a version tag can be published, and give it a draft release
# if it has none.
#   packaging/draft-release.sh vX.Y.Z
# Prints "ready" when the tag's Linux packages, Windows x64, WebAssembly
# and Standalone Lisps builds have all passed and the release is a draft.
# Prints "waiting" or "published" otherwise. The notes of a new draft are
# the tag's own section of CHANGELOG.md.
# Needs gh, with GH_REPO set or run inside a clone.
set -euo pipefail

tag=${1:-}
[[ $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || {
    echo "usage: $0 vX.Y.Z" >&2
    exit 2
}
version=${tag#v}
repo=${GH_REPO:-$(gh repo view --json nameWithOwner -q .nameWithOwner)}
export GH_REPO=$repo

# Fails for a branch of the same name: only a tag is released.
commit=$(gh api "repos/$repo/commits/refs/tags/$tag" -q .sha)

for workflow in packages.yml windows.yml wasm.yml lisps.yml; do
    result=$(gh api "repos/$repo/actions/workflows/$workflow/runs?event=push&branch=$tag&head_sha=$commit&per_page=1" \
        -q '.workflow_runs[0] | .conclusion // .status // "none"')
    if [[ $result != success ]]; then
        echo "$workflow: ${result:-none}" >&2
        echo waiting
        exit 0
    fi
done

if draft=$(gh release view "$tag" --json isDraft -q .isDraft 2>/dev/null); then
    [[ $draft == true ]] && echo ready || echo published
    exit 0
fi

# The section runs from its heading to the next release's heading.
# Links into the repository must name the tag to work on the release page.
notes=$(mktemp)
trap 'rm -f -- "$notes"' EXIT
gh api "repos/$repo/contents/CHANGELOG.md?ref=$tag" -H 'Accept: application/vnd.github.raw' |
    awk -v heading="## $version " '
        index($0, heading) == 1 { inside = 1; next }
        inside && /^## / { exit }
        inside { print }' |
    sed -E "s#\]\((bench|compiler|docs|languages|lisp|packaging|runtime|tests)/#](https://github.com/$repo/blob/$tag/\1/#g" \
        >"$notes"
grep -q '[^[:space:]]' "$notes" || {
    echo "draft-release: CHANGELOG.md at $tag has no section for $version" >&2
    exit 1
}
gh release create "$tag" --draft --verify-tag --title "EGCL $tag" --notes-file "$notes" >&2
echo ready
