#!/bin/bash
set -euo pipefail

mode="${1:-run}"
case "$mode" in
    run|--build|--verify|--debug|--logs|--telemetry) ;;
    *) printf 'Usage: %s [--build|--verify|--debug|--logs|--telemetry]\n' "$0" >&2; exit 2 ;;
esac

root="$(cd "$(dirname "$0")/.." && pwd)"
scheme="MAMP Media Setup"
product="$scheme Beta"
executable=MAMPMediaSetup
bundle_id=dev.tyleraustin.mamp-media-setup
derived_data="$root/.build/xcode"
app="$root/dist/$product.app"

/usr/bin/xcodebuild -quiet \
    -project "$root/$scheme.xcodeproj" \
    -scheme "$scheme" \
    -configuration Debug \
    -destination "platform=macOS,arch=arm64" \
    -derivedDataPath "$derived_data" \
    build

built_app="$derived_data/Build/Products/Debug/$product.app"
/usr/bin/codesign --verify --deep --strict "$built_app"
mkdir -p "$root/dist"
staging="$(/usr/bin/mktemp -d "$root/dist/.stage-media-setup.XXXXXXXX")"
trap '/bin/rm -rf "$staging"' EXIT
/usr/bin/ditto "$built_app" "$staging/$product.app"
if [[ -e "$app" ]]; then
    /bin/mv "$app" "$staging/previous.app"
fi
if ! /bin/mv "$staging/$product.app" "$app"; then
    if [[ -e "$staging/previous.app" ]]; then
        /bin/mv "$staging/previous.app" "$app"
    fi
    exit 1
fi

case "$mode" in
    --build) printf '%s\n' "$app" ;;
    run|--verify|--logs|--telemetry)
        /usr/bin/pkill -x "$executable" 2>/dev/null || true
        /usr/bin/open -n "$app"
        case "$mode" in
            --verify) sleep 1; /usr/bin/pgrep -x "$executable" ;;
            --logs) /usr/bin/log stream --info --style compact --predicate "process == '$executable'" ;;
            --telemetry) /usr/bin/log stream --info --style compact --predicate "subsystem == '$bundle_id'" ;;
        esac ;;
    --debug) /usr/bin/lldb -- "$app/Contents/MacOS/$executable" ;;
esac
