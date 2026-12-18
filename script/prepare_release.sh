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
developer_id='anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
for bundle in "$app" "$app/Contents/PlugIns/MAMP Local HTTPS.appex"; do
    if ! /usr/bin/codesign --verify --strict --test-requirement "=$developer_id" "$bundle"; then
        printf '%s\n' "Sign $bundle with a Developer ID Application certificate before preparing a release." >&2
        exit 1
    fi
    executable="$(/usr/bin/plutil -extract CFBundleExecutable raw "$bundle/Contents/Info.plist")"
    # Enhanced Security can add a pointer-authenticated slice to the extension.
    architectures="$(/usr/bin/lipo -archs "$bundle/Contents/MacOS/$executable")"
    if [[ "$architectures" != arm64 && "$architectures" != "arm64 arm64e" && "$architectures" != "arm64e arm64" ]]; then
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
staging="$(/usr/bin/mktemp -d "$output/.mamp-release.XXXXXXXX")"
trap '/bin/rm -rf "$staging"' EXIT
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$app" "$staging/$base.zip"
/bin/cp "$root/CHANGELOG.md" "$staging/$base.md"
"$tools/generate_appcast" --account "$account" --maximum-deltas 0 \
    --download-url-prefix "$repository/releases/download/v$version/" \
    --link "$repository/releases" --embed-release-notes "$staging"
/usr/bin/xmllint --noout "$staging/appcast.xml"
feed_id="$(/usr/bin/xmllint --xpath \
    'string(/rss/channel/*[local-name()="bundleIdentifier" and namespace-uri()="http://www.andymatuschak.org/xml-namespaces/sparkle"])' \
    "$staging/appcast.xml")"
if [[ "$feed_id" != "$identifier" ]]; then
    printf '%s\n' 'Generate the signed feed with Sparkle 2.11.0 or later and verify its bundle identifier.' >&2
    exit 1
fi
hardware="$(/usr/bin/xmllint --xpath \
    'string(/rss/channel/item/*[local-name()="hardwareRequirements" and namespace-uri()="http://www.andymatuschak.org/xml-namespaces/sparkle"])' \
    "$staging/appcast.xml")"
if [[ "$hardware" != arm64 ]]; then
    printf '%s\n' 'The Sparkle appcast must require Apple silicon.' >&2
    exit 1
fi
signature="$(/usr/bin/xmllint --xpath \
    'string(/rss/channel/item/enclosure/@*[local-name()="edSignature" and namespace-uri()="http://www.andymatuschak.org/xml-namespaces/sparkle"])' \
    "$staging/appcast.xml")"
if [[ ! "$signature" =~ ^[A-Za-z0-9+/]{86}==$ ]]; then
    printf '%s\n' 'The Sparkle appcast is missing the update archive signature.' >&2
    exit 1
fi
feed_signature="$(/usr/bin/xmllint --xpath \
    'string(/comment()[starts-with(., " sparkle-signatures:")][last()])' "$staging/appcast.xml")"
if ! /usr/bin/grep -Eq '^edSignature: [A-Za-z0-9+/]{86}==$' <<< "$feed_signature"; then
    printf '%s\n' 'The Sparkle appcast itself is unsigned.' >&2
    exit 1
fi
/bin/mv "$staging/$base.zip" "$staging/appcast.xml" "$output/"
printf '%s\n' "$output/$base.zip" "$output/appcast.xml"
