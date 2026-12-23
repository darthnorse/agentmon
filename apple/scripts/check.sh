#!/bin/sh
# The gate: sharing rule, package tests, and a build for every platform.
# The last three are independent, so they run at the same time.
set -eu
cd "$(dirname "$0")/.."

./scripts/check-sharing.sh

logs=.build/check
mkdir -p "$logs"

# SwiftTerm ships a build plugin, which command-line builds refuse to run
# unless its interactive approval is skipped.
build() {
  timeout 1800 xcodebuild build -quiet \
    -project AgentMon/AgentMon.xcodeproj -scheme AgentMon \
    -destination "$2" -derivedDataPath ".build/xcode-$1" \
    -skipPackagePluginValidation CODE_SIGNING_ALLOWED=NO
}

timeout 900 swift test --package-path AgentMonKit >"$logs/tests.log" 2>&1 & tests=$!
build mac 'platform=macOS' >"$logs/mac.log" 2>&1 & mac=$!
build ios 'generic/platform=iOS Simulator' >"$logs/ios.log" 2>&1 & ios=$!

status=0
finish() {
  if wait "$2"; then
    echo "ok    $1"
  else
    echo "FAIL  $1 (apple/$logs/$1.log)"
    errors=$(grep -E 'error:|✘' "$logs/$1.log" | sort -u | head -40)
    if [ -n "$errors" ]; then echo "$errors"; else tail -40 "$logs/$1.log"; fi
    status=1
  fi
}
finish tests $tests
finish mac $mac
finish ios $ios
grep -E 'Test run with' "$logs/tests.log" || true
exit $status
