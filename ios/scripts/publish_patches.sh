#!/bin/zsh
# Quick fixes for a Zereth already installed, which takes them while it runs (ZerethPatch). On a branch
# patches/<the first 12 letters of that version's commit>, made from that commit: builds each ios/Patches/*.swift, and
# publishes them, in their order, on the release patches-<commit>. publish_patches.sh <branch>
set -euo pipefail
IOS="$(cd "$(dirname "$0")/.." && pwd)"
BASE="${1#patches/}"
R="${GITHUB_REPOSITORY:-connor-nw/Henge-X}"
[[ "$BASE" =~ ^[0-9a-f]{12}$ ]] || { echo "a branch patches/<commit>, not $1"; exit 1; }
# The app's sources must be that version's own: a fix is built against them.
git -C "$IOS/.." diff --quiet "$BASE" HEAD -- ios/Henge ios/HengeJITHelper core host devices || { echo "the sources aren't those of $BASE"; exit 1; }
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
list=()
for p in "$IOS"/Patches/*.swift; do
    n="${p:t:r}"
    [[ "$n" =~ ^[0-9]{3}-[A-Za-z0-9-]+$ ]] || { echo "$n: a name like 001-dock"; exit 1; }
    "$IOS/scripts/build_patch.sh" "$W/$n.patch" "$p"
    list+=("{\"name\":\"$n\",\"sha256\":\"$(shasum -a 256 "$W/$n.patch" | cut -d' ' -f1)\"}")
done
printf '{"patches":[%s]}\n' "${(j:,:)list}" > "$W/patches.json"
cat "$W/patches.json"
TAG="patches-$BASE"
gh release view "$TAG" -R "$R" >/dev/null 2>&1 ||
    gh release create "$TAG" -R "$R" --prerelease --latest=false --target "$(git -C "$IOS/.." rev-parse "$BASE")" --title "Quick fixes for $BASE" --notes "Taken by Zereth while it runs."
# The list last: it never names a fix that isn't there yet.
gh release upload "$TAG" -R "$R" "$W"/*.patch --clobber
gh release upload "$TAG" -R "$R" "$W/patches.json" --clobber
