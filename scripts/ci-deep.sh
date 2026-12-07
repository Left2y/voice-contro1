#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

CI_HEADLESS=0
for arg in "$@"; do
  case "$arg" in
    --ci-headless) CI_HEADLESS=1 ;;
    *) echo "Unknown argument: $arg" >&2; exit 2 ;;
  esac
done

TMP_LOG_DIR="$(mktemp -d)"
cleanup() {
  rm -rf "$TMP_LOG_DIR"
}
trap cleanup EXIT

log_stage() {
  printf '\n========================================================================\n'
  printf '[DEEP CI] %s\n' "$1"
  printf '========================================================================\n'
}

assert_zero_source_warnings() {
  local logfile="$1"
  if grep -E "/(NotchMixer|NotchMixerTests)/.*warning:" "$logfile"; then
    echo "[FAIL] Source compiler warnings detected!" >&2
    exit 1
  fi
}

# ------------------------------------------------------------------------------
# Stage 1: Static Crash-Pattern & Privacy Gate
# ------------------------------------------------------------------------------
log_stage "Stage 1/7: Static Crash-Pattern & Privacy Gate"

git diff --check

if rg -n "Dictionary\s*\(\s*uniqueKeysWithValues:" NotchMixer/; then
  echo "[FAIL] Unsafe Dictionary(uniqueKeysWithValues:) found in NotchMixer/" >&2
  exit 1
fi

if rg -n "displayIfNeeded\s*\(|CATransaction\.flush\s*\(" NotchMixer/MixerUI/; then
  echo "[FAIL] Synchronous displayIfNeeded() or CATransaction.flush() found in MixerUI/" >&2
  exit 1
fi

while IFS= read -r file; do
  if ! rg -q "sizingOptions\s*=\s*\[\s*\]" "$file" \
    || ! rg -q "safeAreaRegions\s*=\s*\[\s*\]" "$file" \
    || ! rg -q "sceneBridgingOptions\s*=\s*\[\s*\]" "$file"; then
    echo "[FAIL] NSHostingView without sizingOptions/safeAreaRegions/sceneBridgingOptions = [] in $file" >&2
    exit 1
  fi
done < <(rg -l "NSHostingView\s*[<(]" NotchMixer/)

if rg -n "(window|panel|chromeWindow)\.(setFrame|setFrameOrigin|setFrameTopLeftPoint|setContentSize)\(" \
  NotchMixer/MixerUI/NotchIsland/NotchIslandWindowController.swift \
  NotchMixer/MixerUI/MenuBarFallback/MenuBarPanelController.swift; then
  echo "[FAIL] Raw NSWindow frame mutation found in window controller; must use applyManagedFrame()." >&2
  exit 1
fi

# Escaped character classes prevent this script from matching its own leak pattern.
LEAK_PATTERN="19[2]\.168\.|84[1]8|[g]itea|[G]itea|/Users/cy[l]eft|file:///Users/cy[l]eft|macos音量控制[b]ar"
if rg -n "$LEAK_PATTERN" --glob '!*.pbxproj' --glob '!.build/**' --glob '!build/**' .; then
  echo "[FAIL] Local path / private network reference leaked into repo!" >&2
  exit 1
fi
echo "[PASS] Stage 1 clean."

# ------------------------------------------------------------------------------
# Stage 2: XcodeGen + Full Debug Test Suite (0 Source Warnings)
# ------------------------------------------------------------------------------
log_stage "Stage 2/7: XcodeGen + Full Debug Unit & Stress Tests"
xcodegen generate
TEST_LOG="$TMP_LOG_DIR/stage2-test.log"
xcodebuild -project NotchMixer.xcodeproj -scheme NotchMixer -destination 'platform=macOS' test 2>&1 | tee "$TEST_LOG"
assert_zero_source_warnings "$TEST_LOG"
echo "[PASS] Stage 2 passed."

# ------------------------------------------------------------------------------
# Stage 3: AddressSanitizer + UndefinedBehaviorSanitizer
# ------------------------------------------------------------------------------
log_stage "Stage 3/7: AddressSanitizer + UndefinedBehaviorSanitizer Test Run"
ASAN_LOG="$TMP_LOG_DIR/stage3-asan.log"
xcodebuild -project NotchMixer.xcodeproj -scheme NotchMixer -destination 'platform=macOS' \
  -derivedDataPath '.build/ASanDerivedData' \
  -enableAddressSanitizer YES \
  -enableUndefinedBehaviorSanitizer YES test 2>&1 | tee "$ASAN_LOG"
assert_zero_source_warnings "$ASAN_LOG"
echo "[PASS] Stage 3 ASan + UBSan passed."

# ------------------------------------------------------------------------------
# Stage 4: ThreadSanitizer on Concurrency, Refresh & Stress Suites
# ------------------------------------------------------------------------------
log_stage "Stage 4/7: ThreadSanitizer Concurrency & Stress Run"
TSAN_LOG="$TMP_LOG_DIR/stage4-tsan.log"
xcodebuild -project NotchMixer.xcodeproj -scheme NotchMixer -destination 'platform=macOS' \
  -derivedDataPath '.build/TSanDerivedData' \
  -enableThreadSanitizer YES \
  -only-testing:NotchMixerTests/AICodingPluginTests \
  -only-testing:NotchMixerTests/DeepStabilityStressTests \
  -only-testing:NotchMixerTests/MixerVisualRefreshCoordinatorTests \
  -only-testing:NotchMixerTests/SystemMonitorTests \
  -only-testing:NotchMixerTests/SmartCleanerTests \
  -only-testing:NotchMixerTests/AppUpdateManagerTests \
  -only-testing:NotchMixerTests/PluginCoreTests test 2>&1 | tee "$TSAN_LOG"
assert_zero_source_warnings "$TSAN_LOG"
echo "[PASS] Stage 4 TSan passed."

# ------------------------------------------------------------------------------
# Stage 5: Release Static Analysis
# ------------------------------------------------------------------------------
log_stage "Stage 5/7: Release Static Analysis"
ANALYZE_LOG="$TMP_LOG_DIR/stage5-analyze.log"
xcodebuild -project NotchMixer.xcodeproj -scheme NotchMixer -configuration Release \
  -destination 'platform=macOS' analyze 2>&1 | tee "$ANALYZE_LOG"
assert_zero_source_warnings "$ANALYZE_LOG"
echo "[PASS] Stage 5 Static Analysis passed."

# ------------------------------------------------------------------------------
# Stage 6: Universal Release Build, Strict Signing, Dylib Audit & DMG Verify
# ------------------------------------------------------------------------------
log_stage "Stage 6/7: Universal Release, Strict Signing, Dylib Audit & DMG Verification"
make release
./scripts/package-dmg.sh '.build/ReleaseDerivedData/Build/Products/Release/Voice Contro1.app'

RELEASE_APP=".build/ReleaseDerivedData/Build/Products/Release/Voice Contro1.app"
RELEASE_BIN="$RELEASE_APP/Contents/MacOS/Voice Contro1"

ARCHS="$(lipo -archs "$RELEASE_BIN")"
if [[ "$ARCHS" != *"arm64"* || "$ARCHS" != *"x86_64"* ]]; then
  echo "[FAIL] Universal binary missing arm64 or x86_64: $ARCHS" >&2
  exit 1
fi
codesign --verify --deep --strict --verbose=2 "$RELEASE_APP"

for arch in arm64 x86_64; do
  BAD_DYLIBS="$(otool -arch "$arch" -L "$RELEASE_BIN" | tail -n +2 | awk '{print $1}' | grep -E '^/(Users|opt/homebrew|usr/local)/' || true)"
  if [[ -n "$BAD_DYLIBS" ]]; then
    echo "[FAIL] Non-system absolute dylib linkage in $arch slice: $BAD_DYLIBS" >&2
    exit 1
  fi
done
echo "[PASS] Stage 6 Universal Release & Dylib Audit passed ($ARCHS)."

# ------------------------------------------------------------------------------
# Stage 7: Local GUI Cold-Launch & Crash-Report Watch (skipped when --ci-headless)
# ------------------------------------------------------------------------------
if [[ "$CI_HEADLESS" -eq 1 ]]; then
  log_stage "Stage 7/7: Skipped (--ci-headless)"
  exit 0
fi

log_stage "Stage 7/7: Local GUI Release Cold-Launch & 15s Crash-Report Watch"
LOCAL_APP="$(cd "$ROOT_DIR/.." && pwd)/Voice Contro1.app"
pkill -x "Voice Contro1" || true
for _ in $(seq 1 20); do
  if ! pgrep -x "Voice Contro1" >/dev/null 2>&1; then
    break
  fi
  sleep 0.2
done

make install-local

BEFORE_VOL="$(osascript -e 'get volume settings')"
list_crash_reports() {
  ls -1 "$HOME/Library/Logs/DiagnosticReports"/Voice*Contro1*.ips \
        "/Library/Logs/DiagnosticReports"/Voice*Contro1*.ips 2>/dev/null || true
}
BEFORE_IPS="$(list_crash_reports)"

open "$LOCAL_APP"
sleep 15

if ! pgrep -x "Voice Contro1" >/dev/null 2>&1; then
  echo "[FAIL] Voice Contro1 exited within 15 seconds after cold launch!" >&2
  exit 1
fi

AFTER_IPS="$(list_crash_reports)"
NEW_IPS="$(comm -13 <(printf '%s\n' "$BEFORE_IPS" | sort) <(printf '%s\n' "$AFTER_IPS" | sort) || true)"
if [[ -n "$NEW_IPS" ]]; then
  echo "[FAIL] New crash reports detected after cold launch: $NEW_IPS" >&2
  exit 1
fi

AFTER_VOL="$(osascript -e 'get volume settings')"
if [[ "$BEFORE_VOL" != "$AFTER_VOL" ]]; then
  echo "[FAIL] System volume changed during launch ($BEFORE_VOL -> $AFTER_VOL)" >&2
  exit 1
fi

echo "[PASS] Stage 7 Cold-Launch healthy (15s alive, 0 new crash reports, volume intact)."
