#!/bin/bash
# Makes a release that installed copies update to, from the current commit.
#
#   scripts/release.sh ["What's new"]    build, notarize, zip and sign it into build/release. Nothing leaves this Mac but
#                                        the app itself, which goes to Apple to be notarized.
#   scripts/release.sh publish check     only list what is in the store
#   scripts/release.sh publish           upload what is in build/release. Installed copies then update by themselves.
#
# Raise CFBundleShortVersionString and CFBundleVersion in App/Info.plist and commit first.
#
# Settings, in the environment or in a file named .env.release, which git ignores:
#   KEEPERLIVE_SIGN     the Developer ID Application identity (its hash or name)
#   KEEPERLIVE_NOTARY   the notarytool keychain profile
#   KEEPERLIVE_FEED     where installed copies look for the appcast
#   KEEPERLIVE_KEY      Sparkle's public key (generate_keys --account keeperlive prints it)
#   KEEPERLIVE_FILES    where the uploaded files can be fetched, a Vercel Blob folder
#   KEEPERLIVE_PROJECT  the Vercel project that store belongs to
# The upload runs through the vercel command, signed in on this Mac. It lends the upload its token, which is never saved here.
# The private key stays in the login keychain, account keeperlive. Back it up: without it, installed copies can't be updated.
# KEEPERLIVE_REHEARSAL=<private key file> makes one to try locally: not notarized, and under another bundle id.
set -euo pipefail
cd "$(dirname "$0")/.."
[ ! -f .env.release ] || { set -a; . ./.env.release; set +a; }
fail() { echo "release: $*" >&2; exit 1; }
for v in KEEPERLIVE_SIGN KEEPERLIVE_NOTARY KEEPERLIVE_FEED KEEPERLIVE_KEY KEEPERLIVE_FILES KEEPERLIVE_PROJECT; do [ -n "${!v:-}" ] || fail "set $v (see the top of this script)"; done
out=build/release

if [ "${1:-}" = publish ]; then
  [ -z "${KEEPERLIVE_REHEARSAL:-}" ] || fail "a rehearsal is never published"
  if [ "${2:-}" != check ]; then
  zip=$(ls "$out"/KeeperLive-*.zip 2>/dev/null) || fail "make the release first"
  [ -f "$out/appcast.xml" ] || fail "make the release first"
  [ "$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$out/KeeperLive.app/Contents/Info.plist")" = com.lyr3.keeperlive ] || fail "that is a rehearsal"
  fi
  store=$(echo "$KEEPERLIVE_FILES" | sed -E 's#^https://([^.]+)\..*#\1#'); dir=$(echo "$KEEPERLIVE_FILES" | sed -E 's#^https://[^/]+/##')
  # vercel blob with the token of that store, and no other
  blob() {
    vercel env run -p "$KEEPERLIVE_PROJECT" -e production -- sh -c '
      store=$1; shift; unset VERCEL_OIDC_TOKEN BLOB_STORE_ID
      case "$(echo "${BLOB_READ_WRITE_TOKEN:-}" | tr A-Z a-z)" in vercel_blob_rw_"$store"_*) ;; *) echo "release: no token for the store $store" >&2; exit 1;; esac
      exec vercel blob "$@"' sh "$store" "$@"
  }
  put() { blob put "$@" --access public --non-interactive >/dev/null; }
  if [ "${2:-}" = check ]; then blob list; exit; fi
  # the app first: the appcast must never name a file that isn't there
  put "$zip" --pathname "$dir/$(basename "$zip")"
  put "$out/appcast.xml" --pathname "$dir/appcast.xml" --force --cache-control-max-age 300
  git tag "v$(basename "$zip" .zip | sed 's/KeeperLive-//')"
  echo "Published $(basename "$zip")"; exit
fi

[ -z "$(git status --porcelain)" ] || fail "commit your changes first, so the release matches a commit"
swift test
rm -rf "$out"; mkdir -p "$out"
app="$out/KeeperLive.app"
export KEEPERLIVE_SIGN KEEPERLIVE_FEED KEEPERLIVE_KEY KEEPERLIVE_REHEARSAL="${KEEPERLIVE_REHEARSAL:-}"
scripts/build-app.sh "$app"
! grep -rqa "$HOME" "$app" || fail "the app has paths of this Mac in it"
version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$app/Contents/Info.plist")
build=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$app/Contents/Info.plist")
os=$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" "$app/Contents/Info.plist")

if [ -z "${KEEPERLIVE_REHEARSAL:-}" ]; then
  ditto -c -k --keepParent "$app" "$out/notarize.zip"
  xcrun notarytool submit "$out/notarize.zip" --keychain-profile "$KEEPERLIVE_NOTARY" --wait
  rm "$out/notarize.zip"
  xcrun stapler staple "$app"
  spctl --assess --type execute "$app"
fi

zip="$out/KeeperLive-$version-$build.zip"
ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"
sign=.build/artifacts/sparkle/Sparkle/bin/sign_update
if [ -n "${KEEPERLIVE_REHEARSAL:-}" ]; then signature=$("$sign" --ed-key-file "$KEEPERLIVE_REHEARSAL" "$zip"); else signature=$("$sign" --account keeperlive "$zip"); fi
notes=$(printf '%s' "${1:-}" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g')
about=""; [ -z "$notes" ] || about="<description sparkle:format=\"plain-text\">$notes</description>"
cat > "$out/appcast.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>KeeperLive</title>
    <item>
      <title>KeeperLive $version</title>
      <pubDate>$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")</pubDate>
      <sparkle:version>$build</sparkle:version>
      <sparkle:shortVersionString>$version</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$os</sparkle:minimumSystemVersion>
      <sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>
      $about
      <enclosure url="$KEEPERLIVE_FILES/$(basename "$zip")" type="application/octet-stream" $signature/>
    </item>
  </channel>
</rss>
XML
xmllint --noout "$out/appcast.xml"
echo "KeeperLive $version ($build) is ready in $out. To put it out: scripts/release.sh publish"
