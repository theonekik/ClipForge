#!/bin/zsh
# Builds a shareable ClipForge-<version>.dmg in build/: the app with every style and
# built look inside, the setup guide, and an Applications shortcut. No keys or videos.
set -euo pipefail
cd "${0:A:h}/.."
SEED=1 ./scripts/build-app.sh
version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Support/ClipForge-Info.plist)
stage=build/dmg; rm -rf $stage; mkdir -p $stage
ditto build/ClipForge.app $stage/ClipForge.app
ln -s /Applications $stage/Applications
textutil -convert rtf -output "$stage/Read Me First.rtf" docs/friend-setup.html
out=build/ClipForge-$version.dmg; rm -f $out
hdiutil create -volname "ClipForge $version" -srcfolder $stage -ov -format ULFO $out >/dev/null
rm -rf $stage
echo "made $out ($(du -h $out | cut -f1))"
