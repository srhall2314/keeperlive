#!/bin/bash
# Builds build/KeeperLive.app (or the path given), signed with this Mac's Apple Development identity so the microphone permission
# survives a rebuild. Without one it is signed ad hoc, and macOS asks again after each build.
# scripts/release.sh sets KEEPERLIVE_SIGN, KEEPERLIVE_FEED and KEEPERLIVE_KEY; without a feed the app never updates itself.
set -euo pipefail
cd "$(dirname "$0")/.."
[ -d Vendor/transcribe.cpp/bindings/swift/build-apple/TranscribeCpp.xcframework ] || scripts/build-speech-library.sh
swift build -c release --product KeeperLive
swift build -c release --product keeperlive-mcp
bin=$(swift build -c release --show-bin-path)
app=${1:-build/KeeperLive.app}
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks" "$app/Contents/Resources" "$app/Contents/Helpers"
cp App/Info.plist "$app/Contents/Info.plist"
cp "$bin/KeeperLive" "$app/Contents/MacOS/"
cp "$bin/keeperlive-mcp" "$app/Contents/Helpers/"
# the symbols name the folder it was built in
strip -S -x "$app/Contents/MacOS/KeeperLive" "$app/Contents/Helpers/keeperlive-mcp"
framework=$(find Vendor/transcribe.cpp/bindings/swift/build-apple/TranscribeCpp.xcframework -name CTranscribe.framework -type d | head -1)
ditto "$framework" "$app/Contents/Frameworks/CTranscribe.framework"
ditto "$(find .build/artifacts -path "*macos*" -name Sparkle.framework -type d | head -1)" "$app/Contents/Frameworks/Sparkle.framework"
# only sandboxed apps need these
rm -rf "$app/Contents/Frameworks/Sparkle.framework/XPCServices" "$app/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices"
# drawn in App/AppIcon.svg
cp -R App/AppIcon.icns licenses THIRD_PARTY_NOTICES.md "$app/Contents/Resources/"
# the skill for Claude; the app writes the connection itself, with its own path
mkdir "$app/Contents/Resources/claude"; ditto claude/keeperlive "$app/Contents/Resources/claude/keeperlive"
rm "$app/Contents/Resources/claude/keeperlive/.mcp.json"
chmod -R u+w "$app/Contents/Resources"
for x in MacOS/KeeperLive Helpers/keeperlive-mcp; do
  otool -l "$app/Contents/$x" | grep -q '@executable_path/../Frameworks' ||
    install_name_tool -add_rpath @executable_path/../Frameworks "$app/Contents/$x"
done
if [ -n "${KEEPERLIVE_FEED:-}" ]; then
  for kv in "SUFeedURL string $KEEPERLIVE_FEED" "SUPublicEDKey string $KEEPERLIVE_KEY" "SUEnableAutomaticChecks bool true" "SUAutomaticallyUpdate bool true"; do
    /usr/libexec/PlistBuddy -c "Add :$kv" "$app/Contents/Info.plist"
  done
fi
# a rehearsal of an update, from this Mac to itself: another app as far as macOS is concerned
if [ -n "${KEEPERLIVE_REHEARSAL:-}" ]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.lyr3.keeperlive.rehearsal" -c "Add :NSAppTransportSecurity dict" \
    -c "Add :NSAppTransportSecurity:NSAllowsLocalNetworking bool true" "$app/Contents/Info.plist"
fi
# a copy to try beside the real one: another app to macOS, with its own meetings, settings and port
if [ -n "${KEEPERLIVE_TEST_COPY:-}" ]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.lyr3.keeperlive.test" -c "Set :CFBundleName KeeperLive Test" \
    -c "Delete :CFBundleDocumentTypes" -c "Add :LSEnvironment dict" -c "Add :LSEnvironment:KEEPERLIVE_PORT string 47822" \
    -c "Add :LSEnvironment:KEEPERLIVE_FOLDER string $HOME/Library/Application Support/KeeperLive Test" "$app/Contents/Info.plist"
fi
id=${KEEPERLIVE_SIGN:-$(security find-identity -v -p codesigning | awk '/"Apple Development/ {print $2; exit}')}
stamp=--timestamp=none; [ -z "${KEEPERLIVE_SIGN:-}" ] || stamp=--timestamp
sign() { codesign --force --options runtime $stamp --keychain "$HOME/Library/Keychains/login.keychain-db" --sign "${id:--}" "$@"; }
sign "$app/Contents/Frameworks/CTranscribe.framework"
for x in Versions/B/Autoupdate Versions/B/Updater.app ""; do sign "$app/Contents/Frameworks/Sparkle.framework/$x"; done
sign "$app/Contents/Helpers/keeperlive-mcp"
sign --entitlements App/KeeperLive.entitlements "$app"
codesign --verify --deep --strict "$app"
echo "Built $app"
