#!/bin/bash
# build-app.sh: build Dictation.app in mac-app/build.
#
#   ./scripts/build-app.sh            app with both servers inside (needs cmake)
#   SKIP_SERVERS=1 ./scripts/build-app.sh
#                                     app only; it then uses Homebrew's
#                                     whisper-server and llama-server
#   ./scripts/build-app.sh --dmg      also make build/Dictation.dmg
#
# Signing: by default the app is signed ad hoc ("-"), which is enough to
# run it on the Mac that built it. Set SIGN_IDENTITY to a "Developer ID
# Application: ..." identity to sign it for other Macs (then notarize; see
# README.md).
set -euo pipefail
cd "$(dirname "$0")/.."

make_dmg=0
[ "${1:-}" = "--dmg" ] && make_dmg=1
identity="${SIGN_IDENTITY:--}"
app=build/Dictation.app

echo "==> swift build"
swift build -c release --arch arm64
bin=$(swift build -c release --arch arm64 --show-bin-path)

if [ "${SKIP_SERVERS:-0}" != 1 ]; then
  ./scripts/build-servers.sh
fi

echo "==> assembling $app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources"
cp "$bin/Dictation" "$app/Contents/MacOS/Dictation"
cp Resources/Info.plist "$app/Contents/Info.plist"
# The three cleanup prompts (Standard, Formal, Casual) and starter
# vocabulary from the repository root; the app copies them to
# ~/.config/dictation on first run if they're missing.
# parakeet_server.py runs under your own Python if you choose Parakeet.
cp ../prompt.md ../prompt-formal.md ../prompt-casual.md ../vocabulary.example.txt ../parakeet_server.py "$app/Contents/Resources/"
# The app icon, drawn by a script so it can be rebuilt without design tools.
swift scripts/make-icon.swift build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o "$app/Contents/Resources/AppIcon.icns"
if [ "${SKIP_SERVERS:-0}" != 1 ]; then
  cp build/servers/whisper-server build/servers/llama-server "$app/Contents/Helpers/"
fi

echo "==> signing ($identity)"
if [ "$identity" = "-" ]; then
  # Ad hoc: fine on this Mac. No hardened runtime, so no entitlements needed.
  for helper in "$app"/Contents/Helpers/*; do
    [ -e "$helper" ] && codesign --force --sign - "$helper"
  done
  codesign --force --sign - "$app"
else
  # Developer ID: hardened runtime and a secure timestamp, as notarization
  # requires. Sign the helpers first, then the app around them.
  for helper in "$app"/Contents/Helpers/*; do
    [ -e "$helper" ] && codesign --force --options runtime --timestamp --sign "$identity" "$helper"
  done
  codesign --force --options runtime --timestamp --entitlements Resources/Dictation.entitlements \
    --sign "$identity" "$app"
fi
codesign --verify --strict "$app"

if [ "$make_dmg" = 1 ]; then
  echo "==> build/Dictation.dmg"
  rm -f build/Dictation.dmg
  staging=$(mktemp -d)
  cp -R "$app" "$staging/"
  ln -s /Applications "$staging/Applications"
  hdiutil create -volname Dictation -srcfolder "$staging" -ov -format UDZO build/Dictation.dmg >/dev/null
  rm -rf "$staging"
  [ "$identity" = "-" ] || codesign --force --timestamp --sign "$identity" build/Dictation.dmg
fi

echo "==> done: $app"
echo "    Move it to /Applications and open it: cp -R $app /Applications/"
