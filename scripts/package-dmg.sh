#!/bin/sh

set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo_root=$(CDPATH= cd -- "$script_dir/.." && pwd)

app_source=${1:-"$repo_root/.build/ReleaseDerivedData/Build/Products/Release/Voice Contro1.app"}

if [ ! -d "$app_source" ]; then
    echo "Application bundle not found: $app_source" >&2
    exit 1
fi

info_plist="$app_source/Contents/Info.plist"
if [ ! -f "$info_plist" ]; then
    echo "Info.plist not found: $info_plist" >&2
    exit 1
fi

short_version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$info_plist")
build_version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$info_plist")

default_output="$repo_root/build/Voice.Contro1-${short_version}-build${build_version}.dmg"
output_dmg=${2:-"$default_output"}

output_dir=$(dirname -- "$output_dmg")
mkdir -p "$output_dir"

stage_dir=$(mktemp -d "${TMPDIR:-/tmp}/VoiceContro1-dmg.XXXXXX")
cleanup() {
    rm -rf "$stage_dir"
}
trap cleanup EXIT INT TERM

staged_app="$stage_dir/Voice Contro1.app"
ditto "$app_source" "$staged_app"
"$script_dir/sign-local.sh" "$staged_app"
ln -s /Applications "$stage_dir/Applications"

rm -f "$output_dmg"
hdiutil create \
    -volname "Voice Contro1" \
    -srcfolder "$stage_dir" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "$output_dmg"

hdiutil verify "$output_dmg"

executable_name=$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "$staged_app/Contents/Info.plist")
echo "DMG: $output_dmg"
ls -lh "$output_dmg"
lipo -info "$staged_app/Contents/MacOS/$executable_name"
shasum -a 256 "$output_dmg"
