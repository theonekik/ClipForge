#!/bin/bash
# End-to-end regression for ClipForge. Needs at least one working model provider
# and the Edge voice. Writes, builds and exports a 45-second Short, checks it lands
# on length, makes thumbnails and a carousel, runs talking-head cuts if the test
# clip exists, then opens every app page and stage and checks memory.
# Usage: scripts/regress.sh            (from the repository root)
set -u -o pipefail
cd "$(dirname "$0")/.."
export SDKROOT=$(xcrun --sdk macosx --show-sdk-path)
build_dir="${CLIPFORGE_BUILD_DIR:-.build}"
swift_args=()
if [ "$build_dir" != ".build" ]; then
    cache_dir="$(dirname "$build_dir")"
    swift_args=(--disable-sandbox --build-system native --scratch-path "$build_dir" --cache-path "$cache_dir/cache" --config-path "$cache_dir/config" --security-path "$cache_dir/security" --jobs 4)
fi
swift build ${swift_args[@]+"${swift_args[@]}"} || exit 1
CLIPFORGE_BUILD_DIR="$build_dir" ./scripts/dev-sign.sh || exit 1
swift test ${swift_args[@]+"${swift_args[@]}"} || exit 1
# Offline runs the engine tests (including prepared looks) without model, speech,
# Keychain or app-launch access. Full regression still tests the real pipeline.
if [ "${1:-}" = "--offline" ]; then exit 0; fi
CLIPFORGE_BUILD_DIR="$build_dir" CLIPFORGE_REQUIRE_SIGNING=1 ./scripts/dev-sign.sh || exit 1

CLI="$build_dir/debug/clipforge-cli"
mkdir -p out
R=$(mktemp -d out/regression.XXXXXX)/regress-45s.clipforge || exit 1
LOG="$(dirname "$R")/regress.log"
: > "$LOG"
fails=0
t() { local n="$1"; shift; local t0=$(date +%s)
      if "$@" >> "$LOG" 2>&1; then echo "PASS $n ($(( $(date +%s)-t0 ))s)"; else echo "FAIL $n ($(( $(date +%s)-t0 ))s)"; fails=$((fails+1)); fi; }

t write       timeout 400 $CLI write "$R" "Why cats knock things off tables" --minutes 0.75
t build       timeout 500 $CLI faceless "$R" "$R/script.txt" --voice edge --formats 9:16,16:9
t export-9x16 timeout 300 $CLI export "$R" --aspect 9:16
t export-16x9 timeout 300 $CLI export "$R" --aspect 16:9
for shape in 9x16 16x9; do
  files=("$R"/exports/*" $shape.mp4")
  if [ ! -f "${files[0]}" ]; then echo "FAIL missing $shape export"; fails=$((fails+1)); fi
done
for f in "$R"/exports/*.mp4; do
  [ -f "$f" ] || continue
  d=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$f" 2>/dev/null)
  echo "     $(basename "$f"): ${d:-?} s (aim 45, allowed 40-50)"
  if ! awk -v d="$d" 'BEGIN {exit !(d ~ /^[0-9]+([.][0-9]+)?$/ && d >= 40 && d <= 50)}'; then
    echo "FAIL export duration"; fails=$((fails+1))
  fi
done
t thumbnails  timeout 400 $CLI thumbnails "$R"
t carousel    timeout 400 $CLI carousel "$R"
[ -d out/cuts-test.clipforge ] && t cuts timeout 300 $CLI cuts out/cuts-test.clipforge punchy --tighten
t models      timeout 60 $CLI models
t engines     timeout 60 $CLI engines
t styles      timeout 60 $CLI studio-styles
t cleanup     timeout 120 $CLI cleanup --dry-run

# Every page and stage: opens, stays alive, memory.
shot() { local name=$1; shift; env "$@" "$build_dir/debug/ClipForge" >/dev/null 2>&1 & local P=$!; sleep 9
         if kill -0 $P 2>/dev/null; then echo "PASS page $name $(footprint $P 2>/dev/null | grep -o 'Footprint: [0-9]* MB')"
         else echo "FAIL page $name (exited)"; fails=$((fails+1)); fi; kill $P 2>/dev/null; sleep 1; }
shot home CLIPFORGE_X=1
shot styles CLIPFORGE_PAGE=styles
for st in script voice pictures review deliver; do shot "$st" CLIPFORGE_OPEN="$PWD/$R" CLIPFORGE_STAGE=$st; done
pgrep -fl SecurityAgent >/dev/null && { echo "FAIL a Keychain prompt appeared"; fails=$((fails+1)); }

echo "done: $fails failed. Log: $LOG"
exit $fails
