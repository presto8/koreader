#!/bin/bash
# Install the spike on the attached device, start it, and stream PASS/FAIL lines.
# First run: tap "Pick folder" on the device and choose a folder that contains a few books.
set -euo pipefail
cd "$(dirname "$0")"
source "$HOME/.local/share/android-sdk/env.sh"
adb install -r build/saf-spike.apk
adb shell getprop ro.product.model
adb shell getprop ro.build.version.release
adb logcat -c
adb shell am start -n org.koreader.safspike/.MainActivity --ez autorun true
echo "--- streaming results (Ctrl-C to stop); MediaProvider denials are shown too"
adb logcat -v brief SAFSPIKE:I MediaProvider:E FuseDaemon:E '*:S' | tee "results-$(date +%Y%m%d-%H%M%S).log"
