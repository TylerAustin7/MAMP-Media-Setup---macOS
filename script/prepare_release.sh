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
printf '%s\n' "$output/$base.zip" "$output/appcast.xml"
