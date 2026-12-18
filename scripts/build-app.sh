#!/bin/zsh
# Builds ClipForge.app into build/. Usage: scripts/build-app.sh [debug|release]
set -euo pipefail
cd "${0:A:h}/.."
config=${1:-release}
# Use Xcode's SDK (the Command Line Tools default can point at a missing SDK).
export SDKROOT=$(xcrun --sdk macosx --show-sdk-path)
swift build -c $config --product ClipForge
bin=$(swift build -c $config --show-bin-path)

app=build/ClipForge.app
rm -rf $app
mkdir -p $app/Contents/MacOS $app/Contents/Resources
cp $bin/ClipForge $app/Contents/MacOS/
cp Support/ClipForge-Info.plist $app/Contents/Info.plist
rsync -a --delete --exclude '.DS_Store' Templates/ $app/Contents/Resources/Templates/
rsync -a --delete --exclude '.DS_Store' Skills/ $app/Contents/Resources/Skills/
rsync -a --delete --exclude '.DS_Store' Looks/ $app/Contents/Resources/Looks/

# App icon (Icon Composer document: light, dark, clear and tinted) and the accent
# colour → Assets.car, plus an .icns fallback.
xcrun actool --compile $app/Contents/Resources --platform macosx --minimum-deployment-target 26.0 \
  --app-icon AppIcon --accent-color AccentColor --output-partial-info-plist build/icon-partial.plist \
  Support/AppIcon.icon Support/Assets.xcassets >/dev/null

# Sign with the first Apple Development identity if there is one, else ad hoc.
identity=$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/{print $2; exit}')
codesign --force --options runtime --timestamp=none --sign "${identity:--}" $app
# The command-line tool too, with the same identity, so the Keychain trusts both.
swift build -c release --product clipforge-cli >/dev/null
cli=$(swift build -c release --show-bin-path)/clipforge-cli
codesign --force --timestamp=none --identifier app.clipforge.cli --sign "${identity:--}" $cli
echo "built $app (signed: ${identity:-ad hoc})"
# Local builds too, so running them never triggers Keychain prompts.
"$(dirname "$0")/dev-sign.sh" >/dev/null || true
