#!/bin/bash
# UI tests on several simulators at once, against a throwaway hub.
#   apple/scripts/ui-test.sh                   the usual devices
#   apple/scripts/ui-test.sh "iPhone Duo"      only this one
# ONLY="AgentMonUITests/FocusTests AgentMonUITests/KeyboardTests" narrows the tests.
set -euo pipefail
cd "$(dirname "$0")/.."
[ $# -gt 0 ] || set -- "iPhone Duo" "iPad Pro 11-inch (M5)" "iPhone 18 Pro"

# Another run still needs what is removed below.
scripts/check-ports.sh

out=$PWD/.build/ui-test
rm -rf "$out" && mkdir -p "$out/keys/status" "$out/keys/sent"
sessions=(asks)
conversations=()
for i in $(seq $#); do
  sessions+=("device$i" "claude$i" "side$i"{a,b,c,d,e})
  conversations+=("talk$i:claude" "talk${i}b:claude" "talk${i}c:codex" "talk${i}d:codex" "talk${i}-a-long-name-for-the-title-bar:claude")
done

export AGENTMON_PASSWORD=dev-password AGENTMON_KEYS=$out/keys AGENTMON_SESSIONS="${sessions[*]}"
export AGENTMON_CONVERSATIONS="${conversations[*]}" STANDIN_LOG=$out/keys/sent
# An agent is recognised by the name of its process, which a copied cat can't
# lend: the system refuses to run it.
cc -o "$out/claude" -x c - <<'EOF'
#include <unistd.h>
int main(void) {
  char bytes[4096];
  for (ssize_t n; (n = read(0, bytes, sizeof bytes)) > 0;) write(1, bytes, n);
}
EOF
cat > "$out/pane" <<'EOF'
session=$(tmux display-message -p '#S')
stty raw -echo
case $session in
  claude*)
    printf '⏺ Run this:\r\n\r\n  \033[38;5;153mecho copied\033[39m\r\n\r\n  That is all.\r\n\r\n❯ '
    exec "$AGENTMON_KEYS/../claude" > "$AGENTMON_KEYS/$session" ;;
  *)
    printf 'Push it?\r\n'
    exec cat > "$AGENTMON_KEYS/$session" ;;
esac
EOF
export AGENTMON_SHELL="exec bash '$out/pane'"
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
# A test changes a session's status by writing it to a file named after it.
(while sleep 0.2; do
  for file in "$out"/keys/status/*; do
    [ -s "$file" ] || continue
    "$status" "$(basename "$file")" "$(cat "$file")" > /dev/null
    rm "$file"
  done
done) & pids+=($!)
address=$(sed -n 's/^ready: \([^ ]*\).*/\1/p' "$out/hub.log")

only=()
for tests in ${ONLY:-}; do only+=(-only-testing:"$tests"); done
i=0
for device in "$@"; do
  i=$((i + 1))
  TEST_RUNNER_AGENTMON_HUB=$address TEST_RUNNER_AGENTMON_PASSWORD=$AGENTMON_PASSWORD TEST_RUNNER_AGENTMON_KEYS=$AGENTMON_KEYS \
    TEST_RUNNER_AGENTMON_SESSION=device$i \
    timeout 1500 xcodebuild test-without-building "${project[@]}" \
    -destination "platform=iOS Simulator,name=$device,OS=latest" \
    -collect-test-diagnostics never ${only[@]+"${only[@]}"} -resultBundlePath "$out/device$i.xcresult" > "$out/device$i.log" 2>&1 & pids+=($!)
done

failed=0
i=1
for device in "$@"; do
  if wait "${pids[$i]}"; then result=ok; else result=FAIL; failed=1; fi
  echo "$result  $device ($out/device$i.log)"
  grep -E "error: -|Test Case.*(passed|failed|skipped)|xcodebuild: error" "$out/device$i.log" | sort -u || true
  i=$((i + 1))
done

if [ -z "${ONLY:-}" ]; then
  device="iPad mini (A20 Pro)"
  if (cd AgentMonKit && timeout 590 xcodebuild test -scheme AgentMonKit-Package -destination "platform=iOS Simulator,name=$device,OS=latest" \
    -derivedDataPath ../.build/xcode-package -skipPackagePluginValidation -only-testing:AgentMonUITests) > "$out/package.log" 2>&1
  then result=ok; else result=FAIL; failed=1; fi
  echo "$result  package tests on $device ($out/package.log)"
  grep -E "error:|✘|Test run with" "$out/package.log" | sort -u || true
fi
exit $failed
