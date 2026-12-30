#!/bin/bash
# Publishes the quick fixes build_patches.sh made, on the release patches-<commit>: publish_patches.sh <branch> <folder>
# Needs gh and GH_TOKEN.
set -euo pipefail
BASE="${1#patches/}" W="$2"
R="${GITHUB_REPOSITORY:-connor-nw/Henge-X}"
TAG="patches-$BASE"
grep -q '"patches"' "$W/patches.json"
gh release view "$TAG" -R "$R" >/dev/null 2>&1 ||
    gh release create "$TAG" -R "$R" --prerelease --latest=false --target "$(gh api "repos/$R/commits/$BASE" --jq .sha)" \
        --title "Quick fixes for $BASE" --notes "Taken by Zereth while it runs."
# The list last: it never names a fix that isn't there yet.
gh release upload "$TAG" -R "$R" "$W"/*.patch --clobber
gh release upload "$TAG" -R "$R" "$W/patches.json" --clobber
