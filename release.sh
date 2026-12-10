#!/bin/bash
# Ships a new version: everyone running Murmur picks it up automatically within ~6 hours
# (or right away from the menu: Check for updates).
# Usage: ./release.sh 0.3.1 "What changed"
set -euo pipefail
cd "$(dirname "$0")"

VERSION="${1:?usage: ./release.sh <version> \"notes\"}"
NOTES="${2:?usage: ./release.sh <version> \"notes\"}"

if [[ -n "$(git status --porcelain)" ]]; then
  echo "Commit your changes first." >&2
  exit 1
fi

echo "$VERSION" > VERSION
git add VERSION
git commit -q -m "Version $VERSION"
./build.sh --zip
git push -q
gh release create "v$VERSION" build/Murmur.zip --title "Murmur $VERSION" --notes "$NOTES

**First install:** download **Murmur.zip**, unzip, drag **Murmur.app** into Applications, run once in Terminal:
\`xattr -dr com.apple.quarantine /Applications/Murmur.app\`
then open Murmur. Murmur 0.3.0 and later update themselves."
echo "Released v$VERSION"
