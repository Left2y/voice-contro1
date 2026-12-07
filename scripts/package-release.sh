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

output_dir="$repo_root/build"
mkdir -p "$output_dir"

dmg_name="Voice.Contro1-${short_version}-build${build_version}.dmg"
zip_name="Voice.Contro1-${short_version}-build${build_version}.zip"
output_dmg="$output_dir/$dmg_name"
output_zip="$output_dir/$zip_name"
checksum_file="$output_dir/SHA256SUMS.txt"

"$script_dir/package-dmg.sh" "$app_source" "$output_dmg"

stage_dir=$(mktemp -d "${TMPDIR:-/tmp}/VoiceContro1-zip.XXXXXX")
cleanup() {
    rm -rf "$stage_dir"
}
trap cleanup EXIT INT TERM

staged_app="$stage_dir/Voice Contro1.app"
ditto "$app_source" "$staged_app"
"$script_dir/sign-local.sh" "$staged_app"

rm -f "$output_zip"
ditto -c -k --sequesterRsrc --keepParent "$staged_app" "$output_zip"

(
    cd "$output_dir"
    shasum -a 256 "$zip_name" "$dmg_name" > "$checksum_file"
)

echo "ZIP: $output_zip"
ls -lh "$output_zip"
echo "Checksums ($checksum_file):"
cat "$checksum_file"
