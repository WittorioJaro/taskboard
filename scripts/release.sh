#!/bin/zsh
# Publishes the version in VERSION as a GitHub release, which installed apps offer
# as an update. Run it from an up-to-date main after merging the version bump.

set -euo pipefail

cd "$(dirname "$0")/.."
TAG="v$(<VERSION)"
ARCHIVE="dist/taskboard.zip"

git fetch --quiet origin main
if [[ -n "$(git status --porcelain)" || "$(git rev-parse HEAD)" != "$(git rev-parse origin/main)" ]]; then
    echo "Release from a clean checkout of origin/main." >&2
    exit 1
fi
if gh release view "$TAG" >/dev/null 2>&1; then
    echo "$TAG is already released. Raise the version in VERSION first." >&2
    exit 1
fi

swift test
rm -rf dist
./scripts/build-app.sh
ditto -c -k --keepParent dist/taskboard.app "$ARCHIVE"
gh release create "$TAG" "$ARCHIVE" --target "$(git rev-parse HEAD)" --title "taskboard ${TAG#v}" --generate-notes
