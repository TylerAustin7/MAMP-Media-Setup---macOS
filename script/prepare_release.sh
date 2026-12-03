#!/bin/bash
set -euo pipefail
umask 077

if [[ $# -ne 3 ]]; then
    printf 'Usage: %s <signed .app> <Sparkle bin directory> <empty output directory>\n' "$0" >&2
    exit 2
fi

app="$1"
tools="$2"
output="$3"
root="$(cd "$(dirname "$0")/.." && pwd)"
info="$app/Contents/Info.plist"
account=dev.tyleraustin.mamp-media-setup
repository=https://github.com/TylerAustin7/MAMP-Media-Setup---macOS

/usr/bin/codesign --verify --deep --strict "$app"
for bundle in "$app" "$app/Contents/PlugIns/MAMP Local HTTPS.appex"; do
    executable="$(/usr/bin/plutil -extract CFBundleExecutable raw "$bundle/Contents/Info.plist")"
    if [[ "$(/usr/bin/lipo -archs "$bundle/Contents/MacOS/$executable")" != arm64 ]]; then
        printf '%s\n' "The release requires an Apple silicon-only executable in $bundle." >&2
        exit 1
    fi
done
version="$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$info")"
identifier="$(/usr/bin/plutil -extract CFBundleIdentifier raw "$info")"
expected_key="$(/usr/bin/plutil -extract SUPublicEDKey raw "$info")"
actual_key="$("$tools/generate_keys" --account "$account" -p)"
if [[ "$identifier" != "$account" || ! "$version" =~ ^[0-9]+(\.[0-9]+){1,2}$ || "$expected_key" != "$actual_key" ]]; then
    printf '%s\n' 'The app identity, version, or Sparkle signing key does not match.' >&2
    exit 1
fi

mkdir -p "$output"
if [[ -n "$(/bin/ls -A "$output")" ]]; then
    printf '%s\n' 'Choose an empty output directory for this release.' >&2
    exit 1
fi
base="MAMP-Media-Setup-$version"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$app" "$output/$base.zip"
/bin/cp "$root/CHANGELOG.md" "$output/$base.md"
"$tools/generate_appcast" --account "$account" --maximum-deltas 0 \
    --download-url-prefix "$repository/releases/download/v$version/" \
    --link "$repository/releases" --embed-release-notes "$output"
/usr/bin/xmllint --noout "$output/appcast.xml"
hardware="$(/usr/bin/xmllint --xpath \
    'string(/rss/channel/item/*[local-name()="hardwareRequirements" and namespace-uri()="http://www.andymatuschak.org/xml-namespaces/sparkle"])' \
    "$output/appcast.xml")"
if [[ "$hardware" != arm64 ]]; then
    printf '%s\n' 'The Sparkle appcast must require Apple silicon.' >&2
    exit 1
fi
printf '%s\n' "$output/$base.zip" "$output/appcast.xml"
