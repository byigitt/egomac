#!/usr/bin/env bash
# Runs the ScreenshotTests UI test (ios/UITests) against the live EGO API and
# writes one PNG per screen to ios/screenshots/.
#
# Usage:
#   bash ios/screenshots.sh                    # simulator "iPhone 17 Pro"
#   bash ios/screenshots.sh --sim "iPhone Air"
#   bash ios/screenshots.sh --device baris     # connected iPhone (keep it unlocked)
#   TRIP_DESTINATION="Kızılay" bash ios/screenshots.sh --device baris
set -euo pipefail
cd "$(dirname "$0")"

MODE="${1:---sim}"
NAME="${2:-iPhone 17 Pro}"
RESULT="$(mktemp -d)/screens.xcresult"
# xcodebuild passes TEST_RUNNER_-prefixed variables to the UI test process.
export TEST_RUNNER_TRIP_DESTINATION="${TRIP_DESTINATION:-}"
OUT="screenshots"

xcodegen generate --quiet

case "$MODE" in
  --device)
    xcodebuild test -project EGO.xcodeproj -scheme EGO \
      -destination "platform=iOS,name=$NAME" -resultBundlePath "$RESULT" \
      -allowProvisioningUpdates -allowProvisioningDeviceRegistration -quiet
    ;;
  --sim)
    UDID=$(xcrun simctl list devices available | grep -m1 "$NAME (" | grep -oE '[0-9A-F-]{36}')
    [[ -n "$UDID" ]] || { echo "✗ simulator '$NAME' not found" >&2; exit 1; }
    xcrun simctl boot "$UDID" 2>/dev/null || true
    xcrun simctl bootstatus "$UDID" -b >/dev/null
    xcrun simctl location "$UDID" set 39.920769,32.854137        # Kızılay
    xcrun simctl privacy "$UDID" grant location-always com.byigitt.ego
    xcrun simctl status_bar "$UDID" override --time 9:41 --batteryState charged --batteryLevel 100
    xcodebuild test -project EGO.xcodeproj -scheme EGO \
      -destination "id=$UDID" -resultBundlePath "$RESULT" \
      CODE_SIGNING_ALLOWED=NO -quiet
    ;;
  *)
    echo "✗ usage: $0 [--sim NAME | --device NAME]" >&2
    exit 1
    ;;
esac

rm -rf "$OUT" && mkdir -p "$OUT"
EXPORT="$(mktemp -d)"
xcrun xcresulttool export attachments --path "$RESULT" --output-path "$EXPORT" >/dev/null
# manifest.json maps exported file names to the names given in the test.
python3 - "$EXPORT" "$OUT" <<'PY'
import json, shutil, sys, pathlib
src, dst = map(pathlib.Path, sys.argv[1:])
for test in json.loads((src / "manifest.json").read_text()):
    for a in test["attachments"]:
        name = a["suggestedHumanReadableName"].split("_")[0]
        shutil.copy(src / a["exportedFileName"], dst / f"{name}.png")
PY
ls "$OUT"
