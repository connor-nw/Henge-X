#!/bin/bash
# Publishes an IPA of main as the version Zereth updates itself with: publish_release.sh TAG COMMIT IPA [OTHER FILE...]
# Several machines may build the same commit (GitHub's, Codemagic's), and a slow one an old commit: only the newest
# commit of main is published, once. Needs gh and GH_TOKEN; run it in the repository, or set GITHUB_REPOSITORY.
set -euo pipefail
TAG="$1" SHA="$2" IPA="$3"; shift 3
R="${GITHUB_REPOSITORY:-connor-nw/Henge-X}"
head="$(gh api "repos/$R/commits/main" --jq .sha)"
[ "$head" = "$SHA" ] || { echo "main has moved on to ${head:0:12}: ${SHA:0:12} isn't published"; exit 0; }
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
if gh release download -R "$R" -p zereth.json -D "$W/last" 2>/dev/null && grep -q "$SHA" "$W/last/zereth.json"; then
    echo "${SHA:0:12} is already published"; exit 0
fi
cp "$IPA" "$W/Henge-X.ipa"
printf '{"commit":"%s","date":"%s","size":%s,"sha256":"%s"}\n' "$SHA" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    "$(wc -c < "$W/Henge-X.ipa" | tr -d ' ')" "$(shasum -a 256 "$W/Henge-X.ipa" | cut -d' ' -f1)" > "$W/zereth.json"
cat "$W/zereth.json"
# All the files at once, on a draft made public last: "latest" never shows a release with a part of them.
gh release create "$TAG" -R "$R" --draft --target "$SHA" --title "Zereth $TAG" \
    --notes "$(gh api "repos/$R/commits/$SHA" --jq '.commit.message | split("\n")[0]')" "$W/Henge-X.ipa" "$W/zereth.json" "$@"
gh release edit "$TAG" -R "$R" --draft=false --latest
# Only the five newest versions are kept, and the quick fixes of those.
gh release list -R "$R" --limit 100 --json tagName,createdAt \
    --jq 'map(select(.tagName | test("^(build|cloud)-"))) | sort_by(.createdAt) | reverse | .[5:][].tagName' |
    while read -r old; do gh release delete "$old" -R "$R" --yes --cleanup-tag; done
