#!/bin/bash
# Signs the debug and release builds in .build with the same Apple Development
# identity and identifiers as the installed app and tool. Without this, every
# rebuild is a new unsigned program and the Keychain asks again for the API keys.
# Run after `swift build` and before running anything from .build.
set -e
cd "$(dirname "$0")/.."
build_dir="${CLIPFORGE_BUILD_DIR:-.build}"
identity=$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/{print $2; exit}')
if [ -z "$identity" ]; then
    echo "no Apple Development identity; not signing"
    [ "${CLIPFORGE_REQUIRE_SIGNING:-0}" = 1 ] && exit 1
    exit 0
fi
for f in "$build_dir/debug/ClipForge" "$build_dir/release/ClipForge"; do
    [ -f "$f" ] && codesign --force --timestamp=none --identifier app.clipforge.ClipForge --sign "$identity" "$f"
done
for f in "$build_dir/debug/clipforge-cli" "$build_dir/release/clipforge-cli"; do
    [ -f "$f" ] && codesign --force --timestamp=none --identifier app.clipforge.cli --sign "$identity" "$f"
done
echo "signed dev builds"
