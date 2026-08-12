#!/bin/sh

set -eu

usage() {
    echo "Usage: scripts/notarize-release.sh '/path/to/Voice Contro1.app' KEYCHAIN_PROFILE" >&2
    exit 64
}

app_path=${1:-}
keychain_profile=${2:-}
[ -n "$app_path" ] && [ -n "$keychain_profile" ] || usage

if [ ! -d "$app_path" ]; then
    echo "Application bundle not found: $app_path" >&2
    exit 1
fi

signature=$(codesign -d --verbose=4 "$app_path" 2>&1)
echo "$signature" | grep -F "Identifier=com.cyleft.NotchMixer" >/dev/null || {
    echo "Unexpected application identifier." >&2
    exit 1
}
echo "$signature" | grep -F "Authority=Developer ID Application:" >/dev/null || {
    echo "Notarization requires a Developer ID Application signature." >&2
    exit 1
}
codesign --verify --deep --strict --verbose=2 "$app_path"

temporary_directory=$(mktemp -d "${TMPDIR:-/tmp}/voice-contro1-notary.XXXXXX")
[ -n "$temporary_directory" ] && [ -d "$temporary_directory" ] || {
    echo "Unable to create a temporary notarization directory." >&2
    exit 1
}
archive_path="$temporary_directory/Voice Contro1.zip"
cleanup() {
    rm -f -- "$archive_path"
    rmdir -- "$temporary_directory" 2>/dev/null || true
}
trap cleanup EXIT HUP INT TERM

ditto -c -k --keepParent "$app_path" "$archive_path"
xcrun notarytool submit "$archive_path" \
    --keychain-profile "$keychain_profile" \
    --wait
xcrun stapler staple "$app_path"
xcrun stapler validate "$app_path"
spctl --assess --type execute --verbose=4 "$app_path"

echo "Notarized and stapled: $app_path"
