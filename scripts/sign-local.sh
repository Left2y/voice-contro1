#!/bin/sh

set -eu

app_path=${1:?"Usage: scripts/sign-local.sh '/path/to/Voice Contro1.app'"}
bundle_id=${2:-com.cyleft.NotchMixer}
script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
requirements_path="$script_dir/../NotchMixer/Resources/NotchMixer.requirements"

if [ ! -d "$app_path" ]; then
    echo "Application bundle not found: $app_path" >&2
    exit 1
fi

if [ "$bundle_id" != "com.cyleft.NotchMixer" ]; then
    echo "Unsupported local signing bundle ID: $bundle_id" >&2
    exit 1
fi

# Xcode's default ad-hoc signature uses the binary CDHash as its identity.
# Supplying a stable designated requirement keeps the local Audio Capture
# permission valid when the executable changes between development builds.
codesign \
    --force \
    --deep \
    --sign - \
    --options runtime \
    --requirements "$requirements_path" \
    "$app_path"

codesign --verify --deep --strict --verbose=2 "$app_path"
