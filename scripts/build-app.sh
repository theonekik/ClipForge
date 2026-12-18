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
cp Support/HeaderLogo.png $app/Contents/Resources/HeaderLogo.png

# A shareable build (SEED=1, used by make-dmg.sh): every downloaded and imported style,
# the looks built in Studio and the style previews, copied in on the new Mac's first launch.
# Leaves out git history, node_modules, sample videos, build logs and briefs (they name local paths).
if [[ "${SEED:-0}" == 1 ]]; then
  support="$HOME/Library/Application Support/ClipForge"
  seed=$app/Contents/Resources/Seed
  mkdir -p $seed/Studio $seed/Looks
  ex=(--exclude .git --exclude node_modules --exclude '*.mp4' --exclude '*.mov' --exclude '*.webm' --exclude '*.mkv'
      --exclude '*.wav' --exclude 'studio-log*' --exclude BRIEF.md --exclude reference --exclude .DS_Store)
  rsync -a $ex "$support/Studio/sources" "$support/Studio/posters" $seed/Studio/
  rsync -a $ex "$support/Looks/" $seed/Looks/
  # Leave out looks still being built (or that never passed their check): no poster yet.
  for d in $seed/Looks/*(N/); do [[ -f $d/poster.png && -f $d/look.json ]] || rm -rf $d; done
  if grep -rIl "$USER" $seed >/dev/null 2>&1; then
    echo "warning: these seed files mention $USER:"; grep -rIl "$USER" $seed | head
  fi
fi

# App icon (Icon Composer document: light, dark, clear and tinted) and the accent
# colour → Assets.car, plus an .icns fallback.
xcrun actool --compile $app/Contents/Resources --platform macosx --minimum-deployment-target 26.0 \
  --app-icon AppIcon --accent-color AccentColor --output-partial-info-plist build/icon-partial.plist \
  Support/AppIcon.icon Support/Assets.xcassets >/dev/null

# Sign with the first Apple Development identity if there is one, else ad hoc.
identity=$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/{print $2; exit}')
# A shareable build is signed ad hoc: a development certificate carries the owner's name and email.
[[ "${SEED:-0}" == 1 ]] && identity=""
codesign --force --options runtime --timestamp=none --sign "${identity:--}" $app
# The command-line tool too, with the same identity, so the Keychain trusts both.
swift build -c release --product clipforge-cli >/dev/null
cli=$(swift build -c release --show-bin-path)/clipforge-cli
codesign --force --timestamp=none --identifier app.clipforge.cli --sign "${identity:--}" $cli
echo "built $app (signed: ${identity:-ad hoc})"
# Local builds too, so running them never triggers Keychain prompts.
"$(dirname "$0")/dev-sign.sh" >/dev/null || true
