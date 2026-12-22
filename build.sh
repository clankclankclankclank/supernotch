#!/bin/bash
# Builds in a temporary folder and swaps the app in only when every step succeeds.
# Apple silicon only: macOS 28 stops opening Intel code, and macOS 27 already warns about it.
set -eu
cd "$(dirname "$0")"
mkdir -p build
tmp=$(mktemp -d build/tmp.XXXXXX)
trap 'rm -rf "$tmp"' EXIT
out=build/SuperNotch.app
app="$tmp/SuperNotch.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
flags=()
if [[ -n "${SPARKLE_DIR:-}" ]]; then
  : "${UPDATE_FEED:?HTTPS appcast URL required}" "${UPDATE_PUBLIC_KEY:?Sparkle public key required}"
  [[ "$UPDATE_FEED" == https://* && "$UPDATE_PUBLIC_KEY" =~ ^[A-Za-z0-9+/]{43}=$ ]] || exit 2
  [[ -d "$SPARKLE_DIR/Sparkle.framework" ]] || exit 2
  codesign --verify --strict --deep "$SPARKLE_DIR/Sparkle.framework"
  out="$(mktemp -d build/release.XXXXXX)/SuperNotch.app"
  mkdir -p "$app/Contents/Frameworks"
  ditto "$SPARKLE_DIR/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
  flags=(-D SUPERNOTCH_SPARKLE -F "$SPARKLE_DIR" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks)
fi
cp Info.plist "$app/Contents/"
cp Resources/*.svg Resources/AppIcon.icns notch-job claude-status.sh "$app/Contents/Resources/"
if [[ -n "${SPARKLE_DIR:-}" ]]; then
  plutil -insert SUFeedURL -string "$UPDATE_FEED" "$app/Contents/Info.plist"
  plutil -insert SUPublicEDKey -string "$UPDATE_PUBLIC_KEY" "$app/Contents/Info.plist"
  plutil -insert SUEnableAutomaticChecks -bool true "$app/Contents/Info.plist"
  plutil -insert SUAutomaticallyUpdate -bool false "$app/Contents/Info.plist"
fi
swiftc -O -suppress-warnings -target arm64-apple-macosx14.0 ${flags[@]+"${flags[@]}"} \
  main.swift Services.swift Activity.swift Contributions.swift GitHub.swift NowPlaying.swift Features.swift Keys.swift Tools.swift \
  -o "$app/Contents/MacOS/SuperNotch"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
rm -rf "$out"
mv "$app" "$out"
echo "Built $out"
