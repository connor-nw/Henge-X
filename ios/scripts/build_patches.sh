#!/bin/zsh
# Quick fixes for a Zereth already installed, which takes them while it runs (ZerethPatch). On a branch
# patches/<the first 12 letters of that version's commit>, made from that commit: builds each ios/Patches/*.swift and
# their list, patches.json, for publish_patches.sh. build_patches.sh <branch> <folder>
set -euo pipefail
IOS="$(cd "$(dirname "$0")/.." && pwd)"
BASE="${1#patches/}"
W="$2"; rm -rf "$W"; mkdir -p "$W"
[[ "$BASE" =~ ^[0-9a-f]{12}$ ]] || { echo "a branch patches/<commit>, not $1"; exit 1; }
# The app's sources must be that version's own: a fix is built against them.
git -C "$IOS/.." diff --quiet "$BASE" HEAD -- ios/Henge ios/HengeJITHelper core host devices || { echo "the sources aren't those of $BASE"; exit 1; }
list=()
for p in "$IOS"/Patches/*.swift; do
    n="${p:t:r}"
    [[ "$n" =~ ^[0-9]{3}-[A-Za-z0-9-]+$ ]] || { echo "$n: a name like 001-dock"; exit 1; }
    "$IOS/scripts/build_patch.sh" "$W/$n.patch" "$p"
    list+=("{\"name\":\"$n\",\"sha256\":\"$(shasum -a 256 "$W/$n.patch" | cut -d' ' -f1)\"}")
done
printf '{"patches":[%s]}\n' "${(j:,:)list}" > "$W/patches.json"
cat "$W/patches.json"
