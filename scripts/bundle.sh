#!/bin/bash
set -euo pipefail
# Stage outside file-provider folders so Finder metadata cannot invalidate signing.
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
bundle="$tmp/AutoLens.ofx.bundle"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp build/AutoLens.ofx "$bundle/Contents/MacOS/"
cp Info.plist "$bundle/Contents/"
cp LICENSE NOTICE.md docs/OpenFX-LICENSE.md data/{COPYING.CC_BY-SA_3.0,REVISION,profiles.json} "$bundle/Contents/Resources/"
xattr -cr "$bundle"
codesign --force --sign - "$bundle"
codesign --verify --deep --strict "$bundle"
out="$PWD/build/AutoLens-macOS-arm64.zip"
rm -f "$out"
(cd "$tmp" && zip -q -r -X "$out" AutoLens.ofx.bundle)
