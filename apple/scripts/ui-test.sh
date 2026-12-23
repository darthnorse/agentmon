#!/bin/bash
# UI tests on several simulators at once, against a throwaway hub.
#   apple/scripts/ui-test.sh                   the usual devices
#   apple/scripts/ui-test.sh "iPhone Duo"      only this one
# ONLY=AgentMonUITests/KeyboardTests narrows the tests.
set -euo pipefail
cd "$(dirname "$0")/.."
[ $# -gt 0 ] || set -- "iPhone Duo" "iPad Pro 11-inch (M5)" "iPhone 18 Pro"

out=$PWD/.build/ui-test
rm -rf "$out" && mkdir -p "$out/keys" "$out/keys/status"
sessions=(asks)
for i in $(seq $#); do sessions+=("device$i" "side$i"{a,b,c,d,e}); done

export AGENTMON_PASSWORD=dev-password AGENTMON_KEYS=$out/keys AGENTMON_SESSIONS="${sessions[*]}"
# shellcheck disable=SC2016 # expanded by the shell in the pane
export AGENTMON_SHELL='printf "Push it?\r\n"; stty raw -echo; exec cat > "$AGENTMON_KEYS/$(tmux display-message -p "#S")"'
scripts/dev-hub.sh > "$out/hub.log" 2>&1 & hub=$!
pids=()
trap 'kill $hub ${pids[@]+"${pids[@]}"} 2>/dev/null; wait $hub 2>/dev/null || true' EXIT
trap 'exit 130' INT TERM

project=(-project AgentMon/AgentMon.xcodeproj -scheme AgentMon -derivedDataPath .build/xcode-ui -skipPackagePluginValidation)
timeout 400 xcodebuild build-for-testing -quiet "${project[@]}" -destination 'generic/platform=iOS Simulator' \
  > "$out/build.log" 2>&1 || { grep -E 'error:' "$out/build.log" | sort -u; exit 1; }
until grep -q '^status' "$out/hub.log"; do
  kill -0 $hub 2>/dev/null || { cat "$out/hub.log"; exit 1; }
  sleep 0.2
done

# Booted ones start their tests sooner, and a fresh install forgets the panes
# of the last run's hub.
bundle=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' \
  .build/xcode-ui/Build/Products/Debug-iphonesimulator/AgentMon.app/Info.plist)
booting=()
for device in "$@"; do
  (xcrun simctl boot "$device" 2>/dev/null || true
    timeout 120 xcrun simctl bootstatus "$device" > /dev/null
    xcrun simctl uninstall "$device" "$bundle") & booting+=($!)
done
wait "${booting[@]}"

status=$(sed -n 's/^status: \([^ ]*\).*/\1/p' "$out/hub.log")
"$status" asks blocked > /dev/null
# A test changes a session's status by writing it to a file named after it.
(while sleep 0.2; do
  for file in "$out"/keys/status/*; do
    [ -s "$file" ] || continue
    "$status" "$(basename "$file")" "$(cat "$file")" > /dev/null
    rm "$file"
  done
done) & pids+=($!)
address=$(sed -n 's/^ready: \([^ ]*\).*/\1/p' "$out/hub.log")

i=0
for device in "$@"; do
  i=$((i + 1))
  TEST_RUNNER_AGENTMON_HUB=$address TEST_RUNNER_AGENTMON_PASSWORD=$AGENTMON_PASSWORD TEST_RUNNER_AGENTMON_KEYS=$AGENTMON_KEYS \
    TEST_RUNNER_AGENTMON_SESSION=device$i \
    timeout 500 xcodebuild test-without-building "${project[@]}" \
    -destination "platform=iOS Simulator,name=$device,OS=latest" \
    -collect-test-diagnostics never ${ONLY:+-only-testing:"$ONLY"} -resultBundlePath "$out/device$i.xcresult" > "$out/device$i.log" 2>&1 & pids+=($!)
done

failed=0
i=1
for device in "$@"; do
  if wait "${pids[$i]}"; then result=ok; else result=FAIL; failed=1; fi
  echo "$result  $device ($out/device$i.log)"
  grep -E "error: -|Test Case.*(passed|failed)|xcodebuild: error" "$out/device$i.log" | sort -u || true
  i=$((i + 1))
done
exit $failed
