#!/bin/bash
# Builds a signed copy and installs it on this Mac's paired devices.
#   apple/scripts/install-devices.sh <device identifier>...
# Devices must be reachable and unlocked. Config/Local.xcconfig holds the signing team.
set -uo pipefail
cd "$(dirname "$0")/.."
[ $# -gt 0 ] || { echo "usage: $0 <device identifier>..." >&2; xcrun devicectl list devices | grep physical; exit 2; }
failed=0
for device in "$@"; do
  log=.build/install-${device// /-}.log
  mkdir -p .build
  if timeout 500 xcodebuild build -quiet -project AgentMon/AgentMon.xcodeproj -scheme AgentMon \
      -destination "id=$device" -derivedDataPath .build/xcode-device -skipPackagePluginValidation \
      -allowProvisioningUpdates > "$log" 2>&1 &&
    timeout 120 xcrun devicectl device install app --device "$device" \
      .build/xcode-device/Build/Products/Debug-iphoneos/AgentMon.app >> "$log" 2>&1; then
    echo "ok    $device"
  else
    echo "FAIL  $device ($log)"
    grep -E 'error:|ERROR|locked|cannot be' "$log" | sort -u | head -5
    failed=1
  fi
done
exit $failed
