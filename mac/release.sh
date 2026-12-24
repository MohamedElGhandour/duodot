#!/bin/sh
# Builds Duodot and publishes it as a GitHub release. The website's download
# button always points at the newest one, so the file must stay Duodot.zip.
# Usage: mac/release.sh [--draft]
set -eu
cd "$(dirname "$0")"

./build.sh
if grep -rqa "$HOME" build/Duodot.app; then echo "the app contains $HOME; not releasing" >&2; exit 1; fi
rm -f build/Duodot.zip
ditto -c -k --keepParent build/Duodot.app build/Duodot.zip
VERSION=$(plutil -extract CFBundleShortVersionString raw build/Duodot.app/Contents/Info.plist)
gh release create "v$VERSION" build/Duodot.zip --title "Duodot $VERSION" --generate-notes --target "$(git rev-parse HEAD)" "$@"
