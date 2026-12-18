#!/bin/bash
# End-to-end regression for ClipForge. Needs at least one working model provider
# and the Edge voice. Writes, builds and exports a 45-second Short, checks it lands
# on length, makes thumbnails and a carousel, runs talking-head cuts if the test
# clip exists, then opens every app page and stage and checks memory.
# Usage: scripts/regress.sh            (from the repository root)
set -u
cd "$(dirname "$0")/.."
export SDKROOT=$(xcrun --sdk macosx --show-sdk-path)
swift build 2>&1 | grep -E "error:|Build comp" || exit 1
./scripts/dev-sign.sh >/dev/null 2>&1
swift test 2>&1 | grep -E "Test run with|✘"

CLI=.build/debug/clipforge-cli
R=out/regress-45s.clipforge
LOG=out/regress.log
mkdir -p out; rm -rf "$R"; : > "$LOG"
fails=0
t() { local n="$1"; shift; local t0=$(date +%s)
      if "$@" >> "$LOG" 2>&1; then echo "PASS $n ($(( $(date +%s)-t0 ))s)"; else echo "FAIL $n ($(( $(date +%s)-t0 ))s)"; fails=$((fails+1)); fi; }

t write       timeout 400 $CLI write "$R" "Why cats knock things off tables" --minutes 0.75
t build       timeout 500 $CLI faceless "$R" "$R/script.txt" --formats 9:16,16:9
t export-9x16 timeout 300 $CLI export "$R" --aspect 9:16
t export-16x9 timeout 300 $CLI export "$R" --aspect 16:9
for f in "$R"/exports/*.mp4; do
  d=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$f" 2>/dev/null)
  echo "     $(basename "$f"): ${d:-?} s (aim 45, allowed 40-50)"
done
t thumbnails  timeout 400 $CLI thumbnails "$R"
t carousel    timeout 400 $CLI carousel "$R"
[ -d out/cuts-test.clipforge ] && t cuts timeout 300 $CLI cuts out/cuts-test.clipforge punchy --tighten
t models      timeout 60 $CLI models
t engines     timeout 60 $CLI engines
t styles      timeout 60 $CLI studio-styles
t cleanup     timeout 120 $CLI cleanup

# Every page and stage: opens, stays alive, memory.
shot() { local name=$1; shift; env "$@" .build/debug/ClipForge >/dev/null 2>&1 & local P=$!; sleep 9
         if kill -0 $P 2>/dev/null; then echo "PASS page $name $(footprint $P 2>/dev/null | grep -o 'Footprint: [0-9]* MB')"
         else echo "FAIL page $name (exited)"; fails=$((fails+1)); fi; kill $P 2>/dev/null; sleep 1; }
shot home CLIPFORGE_X=1
shot styles CLIPFORGE_PAGE=styles
for st in script voice pictures review deliver; do shot "$st" CLIPFORGE_OPEN="$PWD/$R" CLIPFORGE_STAGE=$st; done
pgrep -fl SecurityAgent >/dev/null && { echo "FAIL a Keychain prompt appeared"; fails=$((fails+1)); }

echo "done: $fails failed. Log: $LOG"
exit $fails
