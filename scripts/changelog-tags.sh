#!/usr/bin/env bash
# Check that every v-prefixed release tag has its section in CHANGELOG.md.
#
# CHANGELOG.md is the release record runbooks/release-rollback.md sends an
# operator to when picking a rollback target ("list the tags, read the
# previous release's section"), and nothing else executes that record: a
# v-tag could be pushed while its changes were still under [Unreleased]
# (or with no section, or a wrong heading) and every CI gate stayed green,
# so an operator chasing a regression reads the previous tag's section and
# misses that the bad change shipped in the tag they are on (#432).
#
# For every release tag (a tag whose name is `v` followed by a digit, e.g.
# v0.2.1 or v0.3.0-rc1) it fails when:
#   - the working tree's CHANGELOG.md has no `## [<version>] - <date>`
#     heading, or
#   - the CHANGELOG.md at the tagged commit has none either — the release
#     was cut while its changes still sat under [Unreleased] and the
#     section only appeared in a later commit.
#
# A repository with no release tags also fails, so a checkout without tags
# (a shallow clone, say) cannot pass vacuously: fetch them with
# `git fetch --tags` (CI's actions/checkout passes fetch-tags: true).
#
# Prints an `ok`/`MISSING` line per tag per check — the working tree's
# CHANGELOG.md and the CHANGELOG.md at the tagged commit, two lines per tag
# — and exits 1 if any are missing.
#
# Usage: bash scripts/changelog-tags.sh [REPO_DIR]   (default: repo root)
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REPO_DIR="${1:-$ROOT}"
CHANGELOG="$REPO_DIR/CHANGELOG.md"

if [ ! -f "$CHANGELOG" ]; then
    echo "FAIL: no CHANGELOG.md in $REPO_DIR" >&2
    exit 1
fi

tags="$(git -C "$REPO_DIR" tag 2>/dev/null | grep -E '^v[0-9]' | sort -V)"
if [ -z "$tags" ]; then
    echo "FAIL: no v-prefixed release tags found in $REPO_DIR (not a git repository, or a checkout without tags — git fetch --tags)" >&2
    exit 1
fi

status=0
while IFS= read -r tag; do
    version="${tag#v}"
    # Escape every ERE metacharacter, not just '.', so tags like v1.0.0+b1 or v1|2 match literally.
    escaped="$(printf '%s' "$version" | sed 's/[][\\.^$*+?(){}|\/]/\\&/g')"
    heading_re="^## \\[$escaped\\] - [0-9]{4}-[0-9]{2}-[0-9]{2}[[:space:]]*$"

    if grep -qE "$heading_re" "$CHANGELOG"; then
        echo "ok      $tag"
    else
        echo "MISSING $tag (no '## [$version] - <date>' heading in CHANGELOG.md at HEAD)"
        status=1
    fi

    if at_tag="$(git -C "$REPO_DIR" show "$tag:CHANGELOG.md" 2>/dev/null)"; then
        if grep -qE "$heading_re" <<<"$at_tag"; then
            echo "ok      $tag (section present when the tag was cut)"
        else
            echo "MISSING $tag (no '## [$version]' heading in CHANGELOG.md at the tagged commit: the release was cut while its changes were still under [Unreleased])"
            status=1
        fi
    else
        echo "MISSING $tag (cannot read CHANGELOG.md at the tagged commit: no changelog there, or the tag's history is not in this checkout — git fetch --tags)"
        status=1
    fi
done <<<"$tags"

exit "$status"
