#!/bin/zsh
# Signs a release zip with the Sparkle key and writes appcast.xml next to it.
# Usage: scripts/make-appcast.sh <path/to/Hostbar-X.Y.Z.zip> [notes.html]
# notes.html: optional short release notes (an HTML fragment, e.g. <ul><li>…</li></ul>) shown in the update window.
# Needs: the Sparkle tools (resolved package: SourcePackages/artifacts/sparkle/Sparkle/bin, or SPARKLE_BIN)
# and the private key in the login keychain (account "strics-hostbar", created with generate_keys).
set -euo pipefail

zip=${1:?usage: make-appcast.sh <Hostbar-X.Y.Z.zip> [notes.html]}
notes=""
[[ -n ${2:-} ]] && notes="      <description><![CDATA[$(cat "$2")]]></description>"

[[ -f $zip ]] || { echo "no such file: $zip" >&2; exit 1; }
bin=${SPARKLE_BIN:-$(find /tmp/hostbar-dd ~/Library/Developer/Xcode/DerivedData -path '*artifacts/sparkle/Sparkle/bin' -maxdepth 6 -print -quit 2>/dev/null)}
[[ -x $bin/sign_update ]] || { echo "Sparkle tools not found; set SPARKLE_BIN" >&2; exit 1; }

dir=$(mktemp -d); trap 'rm -rf "$dir"' EXIT
ditto -x -k "$zip" "$dir"
plist="$dir/Hostbar.app/Contents/Info.plist"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")
build=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")
minos=$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$plist")

# sign_update can't read the key without a Keychain password prompt; generate_keys created it and can export it.
umask 077
key="$dir/key"
"$bin/generate_keys" --account strics-hostbar -x "$key" >/dev/null
signature=$("$bin/sign_update" --ed-key-file "$key" "$zip")
rm -P "$key"

url="https://github.com/davidkrammer/hostbar/releases/download/v$version/$(basename "$zip")"
cat > "$(dirname "$zip")/appcast.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Hostbar</title>
    <link>https://github.com/davidkrammer/hostbar</link>
    <item>
      <title>Hostbar $version</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>$build</sparkle:version>
      <sparkle:shortVersionString>$version</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$minos</sparkle:minimumSystemVersion>
$notes
      <enclosure url="$url" type="application/octet-stream" $signature />
    </item>
  </channel>
</rss>
XML
echo "Wrote $(dirname "$zip")/appcast.xml for $version ($build)"
