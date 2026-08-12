#!/bin/sh

set -eu

usage() {
    echo "Usage: scripts/verify-release-app.sh '/path/to/Voice Contro1.app' [--allow-local] [--version VERSION] [--build BUILD]" >&2
    exit 64
}

app_path=${1:-}
[ -n "$app_path" ] || usage
shift

allow_local=0
expected_version=""
expected_build=""

while [ "$#" -gt 0 ]; do
    case "$1" in
        --allow-local)
            allow_local=1
            shift
            ;;
        --version)
            [ "$#" -ge 2 ] || usage
            expected_version=$2
            shift 2
            ;;
        --build)
            [ "$#" -ge 2 ] || usage
            expected_build=$2
            shift 2
            ;;
        *)
            usage
            ;;
    esac
done

if [ ! -d "$app_path" ]; then
    echo "Application bundle not found: $app_path" >&2
    exit 1
fi

plist_path="$app_path/Contents/Info.plist"
binary_path="$app_path/Contents/MacOS/Voice Contro1"
if [ ! -f "$plist_path" ] || [ ! -x "$binary_path" ]; then
    echo "Application bundle is incomplete: $app_path" >&2
    exit 1
fi

plist_read() {
    /usr/libexec/PlistBuddy -c "Print :$1" "$plist_path"
}

bundle_id=$(plist_read CFBundleIdentifier)
version=$(plist_read CFBundleShortVersionString)
build=$(plist_read CFBundleVersion)
usage_description=$(plist_read NSAudioCaptureUsageDescription)

[ "$bundle_id" = "com.cyleft.NotchMixer" ] || {
    echo "Unexpected bundle identifier: $bundle_id" >&2
    exit 1
}
[ -n "$usage_description" ] || {
    echo "NSAudioCaptureUsageDescription is missing" >&2
    exit 1
}
if [ -n "$expected_version" ] && [ "$version" != "$expected_version" ]; then
    echo "Version mismatch: expected $expected_version, found $version" >&2
    exit 1
fi
if [ -n "$expected_build" ] && [ "$build" != "$expected_build" ]; then
    echo "Build mismatch: expected $expected_build, found $build" >&2
    exit 1
fi

architectures=$(lipo -archs "$binary_path")
case " $architectures " in
    *" arm64 "*) ;;
    *)
        echo "Universal binary is missing arm64: $architectures" >&2
        exit 1
        ;;
esac
case " $architectures " in
    *" x86_64 "*) ;;
    *)
        echo "Universal binary is missing x86_64: $architectures" >&2
        exit 1
        ;;
esac

codesign --verify --deep --strict --verbose=2 "$app_path"
signature=$(codesign -d --verbose=4 "$app_path" 2>&1)
echo "$signature" | grep -F "Identifier=com.cyleft.NotchMixer" >/dev/null

if [ "$allow_local" -eq 1 ]; then
    echo "Verified local candidate: Voice Contro1 $version ($build), $architectures"
    exit 0
fi

echo "$signature" | grep -F "Authority=Developer ID Application:" >/dev/null || {
    echo "Public Beta requires a Developer ID Application signature." >&2
    exit 1
}
spctl --assess --type execute --verbose=4 "$app_path"
xcrun stapler validate "$app_path"

echo "Verified public Beta artifact: Voice Contro1 $version ($build), $architectures"
