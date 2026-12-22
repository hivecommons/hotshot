#!/usr/bin/env bash
# Keep release tags and CHANGELOG.md telling the same story.
#
# runbooks/release-rollback.md navigates by tags: an operator picking a
# rollback target reads the previous tag's CHANGELOG.md section to see what
# changed since. No other gate reads the changelog, so a tag can be cut while
# its changes are still under [Unreleased] (or with no section, or a wrong
# heading) and every check stays green — the release record an operator
# consults mid-incident is then silently wrong (#432).
#
# For every v-prefixed release tag this guard fails when:
#   - CHANGELOG.md as committed at the tag has no `## [<version>]` heading:
#     the tag was cut before its changes left [Unreleased], so the tagged
#     tree's release record is empty; or
#   - the working tree's CHANGELOG.md no longer has that heading: the
#     section an operator navigates by was dropped or renamed after the
#     release.
#
# It also fails, rather than passing vacuously, when the checkout has no
# v-prefixed tags (a shallow clone without them) or no CHANGELOG.md.
# Read-only: it checks tags, it never creates or moves them.
#
# Prints one `ok`/`MISSING` line per tag and per check and exits 1 when any
# check fails.
#
# Usage: bash scripts/changelog-tags.sh [REPO_ROOT]
#   (default: the repository this script lives in)
set -u

ROOT="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
status=0

if ! git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1; then
    echo "FAIL: $ROOT is not a git repository" >&2
    exit 1
fi

# Release tags: `v` followed by a digit (v0.1.0, v0.2.1-rc.1). Other tags
# (none exist today) are not release records and are ignored.
tags="$(git -C "$ROOT" tag -l | grep -E '^v[0-9]' || true)"
if [ -z "$tags" ]; then
    echo "FAIL: no v-prefixed release tags in $ROOT — fetch them (git fetch --tags); with no tags to check, this guard would pass vacuously" >&2
    exit 1
fi

if [ ! -f "$ROOT/CHANGELOG.md" ]; then
    echo "FAIL: $ROOT/CHANGELOG.md does not exist" >&2
    exit 1
fi

# Versions with a `## [x.y.z]` section heading in the changelog read on
# stdin, one per line, compared as whole strings so [0.2.1] never satisfies
# a check for [0.2.10]. [Unreleased] is captured too and simply never
# equals a tag's version.
section_versions() {
    sed -nE 's/^## \[([^]]+)\].*/\1/p'
}

current_versions="$(section_versions <"$ROOT/CHANGELOG.md")"

while IFS= read -r tag; do
    version="${tag#v}"

    if ! tagged_changelog="$(git -C "$ROOT" show "$tag:CHANGELOG.md" 2>/dev/null)"; then
        echo "MISSING $tag: no CHANGELOG.md in the tagged tree"
        status=1
    elif ! section_versions <<<"$tagged_changelog" | grep -qxF "$version"; then
        echo "MISSING $tag: CHANGELOG.md at the tag has no ## [$version] section — its changes were still under [Unreleased] (or unrecorded) when the tag was cut"
        status=1
    else
        echo "ok      $tag: tagged tree has a [$version] section"
    fi

    if grep -qxF "$version" <<<"$current_versions"; then
        echo "ok      $tag: working tree has a [$version] section"
    else
        echo "MISSING $tag: CHANGELOG.md in the working tree has no [$version] section — the release record runbooks/release-rollback.md navigates by is gone"
        status=1
    fi
done <<<"$tags"

exit "$status"
