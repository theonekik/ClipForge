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

# Sign with the first Apple Development identity if there is one, else ad hoc.
identity=$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/{print $2; exit}')
codesign --force --options runtime --timestamp=none --sign "${identity:--}" $app
echo "built $app (signed: ${identity:-ad hoc})"
