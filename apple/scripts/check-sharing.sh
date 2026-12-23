#!/bin/sh
# Enforces the sharing rule: platform-specific code lives only in the UI
# package's Platform folder and in the app target.
cd "$(dirname "$0")/.." || exit 2

status=0
report() {
  if [ -n "$2" ]; then
    printf '%s:\n%s\n' "$1" "$2"
    status=1
  fi
}

platform='^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*(#(if|elseif).*(os\(|canImport\((UIKit|AppKit)|targetEnvironment\()|((public|internal|private|fileprivate|package)[[:space:]]+)?import[[:space:]]+(UIKit|AppKit)([[:space:].]|$))'
ui='^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*((public|internal|private|fileprivate|package)[[:space:]]+)?import[[:space:]]+(SwiftUI|SwiftTerm)([[:space:].]|$)'

report "platform code outside Platform/" \
  "$(grep -rnE --include='*.swift' "$platform" AgentMonKit/Sources | grep -v '^AgentMonKit/Sources/AgentMonUI/Platform/')"
report "UI framework in AgentMonCore" \
  "$(grep -rnE --include='*.swift' "$ui" AgentMonKit/Sources/AgentMonCore)"

exit $status
