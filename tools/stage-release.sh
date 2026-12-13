#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tag=${1:-}
version=$(cat VERSION)
test "$tag" = "v$version" || { printf '%s\n' "Use TAG=v$version." >&2; exit 2; }
test -z "$(git status --porcelain)" || { printf 'Commit release changes first.\n' >&2; exit 2; }
test "$(git branch --show-current)" = main
test "$(git remote get-url origin)" = https://github.com/Aneesh495/click-craft.git
test "$(gh api user --jq .login)" = Aneesh495
head=$(git rev-parse HEAD)
remote=$(git ls-remote origin refs/heads/main | cut -f1)
test "$head" = "$remote"
if gh release view "$tag" >/dev/null 2>&1 || git show-ref --verify --quiet "refs/tags/$tag"; then
    printf '%s\n' "A release or local tag already exists. Inspect it before continuing." >&2
    exit 2
fi
git tag -a "$tag" -m "Click Craft $version preview"
gh release create "$tag" --target "$head" --draft --prerelease --title "Click Craft $version" --notes-file docs/PREVIEW.md
git push origin "refs/tags/$tag"
