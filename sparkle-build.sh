#!/bin/bash
# Build an ad-hoc signed staging app with a pinned Sparkle distribution.
set -eu
cd "$(dirname "$0")"
mkdir -p build
archive=build/sparkle-2.11.0.zip
if [[ ! -f "$archive" ]]; then
  curl --proto '=https' --proto-redir '=https' -fsSL --connect-timeout 12 https://github.com/sparkle-project/Sparkle/releases/download/2.11.0/Sparkle-for-Swift-Package-Manager.zip -o "$archive.tmp"
  mv "$archive.tmp" "$archive"
fi
echo "f5328479d1cc4474e22ee872b4bba05f1db736490aedf9edfa50cf07f98a6c15  $archive" | shasum -a 256 -c -
dir=$(mktemp -d build/sparkle.XXXXXX)
ditto -x -k "$archive" "$dir"
framework=$(find "$dir" -type d -name Sparkle.framework -print -quit)
[[ -n "$framework" ]] || exit 2
SPARKLE_DIR="$(dirname "$framework")" ./build.sh
