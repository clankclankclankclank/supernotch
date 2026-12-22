#!/bin/bash
# Builds, tests and packs dist/SuperNotch-<version>.dmg. Nothing is uploaded.
set -eu
cd "$(dirname "$0")"
version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
name="SuperNotch-$version"
if [[ -z "$(plutil -extract GitHubClientID raw Info.plist)" ]]; then
  echo "GitHubClientID is empty in Info.plist, so Connect GitHub is hidden. Packing a draft."
  name="$name-draft"
fi
./build.sh
build/SuperNotch.app/Contents/MacOS/SuperNotch --test
tmp=$(mktemp -d build/dmg.XXXXXX)
trap 'rm -rf "$tmp"' EXIT
mkdir -p dist "$tmp/disk"
ditto build/SuperNotch.app "$tmp/disk/SuperNotch.app"
cp INSTALL.txt "$tmp/disk/Read Me First.txt"
ln -s /Applications "$tmp/disk/Applications"
hdiutil create -quiet -volname "SuperNotch $version" -srcfolder "$tmp/disk" -format UDZO -ov "dist/$name.dmg"
hdiutil verify -quiet "dist/$name.dmg"
(cd dist && shasum -a 256 "$name.dmg" | tee "$name.dmg.sha256")
