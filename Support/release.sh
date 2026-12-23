#!/bin/sh
# Checks, builds and publishes the pushed main branch as a GitHub release: make release VERSION=0.2.0
set -eu
stop() { echo "release: $1" >&2; exit 1; }

version=${1:-}
printf '%s\n' "$version" | grep -Eqx '[0-9]+\.[0-9]+\.[0-9]+' || stop "give a version, as in: make release VERSION=0.2.0"
command -v gh > /dev/null || stop "the GitHub CLI (gh) is not installed"
[ "$(git branch --show-current)" = main ] || stop "switch to main first"
[ -z "$(git status --porcelain)" ] || stop "commit or discard the changes first"
git fetch --quiet origin main
commit=$(git rev-parse HEAD)
[ "$commit" = "$(git rev-parse FETCH_HEAD)" ] || stop "main and origin/main differ; push or pull first"
taken=$(git ls-remote origin "refs/tags/v$version")
[ -z "$taken" ] || stop "v$version already exists"

make check
make dmg VERSION="$version" BUILD="$(git rev-list --count HEAD)"
gh release create "v$version" "dist/IHateFinder-$version.dmg" --target "$commit" --title "v$version" --generate-notes
