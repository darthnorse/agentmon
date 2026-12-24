#!/bin/bash
# Fails if one of dev-hub.sh's ports is taken, and says by what.
set -euo pipefail

taken=0
while read -r pid port; do
  echo "port ${port##*:} is in use by process $pid, for $(ps -o etime=,command= -p "$pid" | sed 's/^ *//')" >&2
  taken=1
done < <(lsof -nP -iTCP:18378 -iTCP:8377 -sTCP:LISTEN 2>/dev/null | awk 'NR > 1 { print $2, $9 }' | sort -u)
exit $taken
