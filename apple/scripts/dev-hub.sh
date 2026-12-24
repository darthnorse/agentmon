#!/bin/bash
# A throwaway hub, agent and tmux server on this Mac, for trying the app.
# Everything lives in a temporary folder and is removed on exit.
#   AGENTMON_PASSWORD=... apple/scripts/dev-hub.sh
# Sign in at http://localhost:18378 as "dev".
# AGENTMON_CONVERSATIONS="talk:claude other:codex" also creates these
# conversations, with stand-ins for the programs. With STANDIN_LOG=<folder>, what
# each one is sent is added to a file there with the conversation's name.
set -euo pipefail
: "${AGENTMON_PASSWORD:?set AGENTMON_PASSWORD to the password to sign in with}"
cd "$(dirname "$0")/../.."

socket=agentmon-dev
hub=http://localhost:18378
apple/scripts/check-ports.sh

root=$(mktemp -d /tmp/agentmon-dev.XXXXXX)
export GOCACHE="${GOCACHE:-$(go env GOCACHE)}" GOMODCACHE="${GOMODCACHE:-$(go env GOMODCACHE)}"
pids=()
cleanup() {
  trap - EXIT
  trap '' INT TERM
  [ ${#pids[@]} -eq 0 ] || kill "${pids[@]}" 2>/dev/null || true
  tmux -L "$socket" kill-server 2>/dev/null || true
  rm -rf "$root"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

mkdir -p "$root/home" "$root/data"
go build -o "$root/hubd" ./hubd/cmd/agentmon-hubd
go build -o "$root/agentmon-agent" ./agent/cmd/agentmon-agent
export HOME="$root/home"

cat > "$root/hub.yaml" <<EOF
listen: "127.0.0.1:18378"
external_origin: "$hub"
data_dir: "$root/data"
state_poll_interval: 1s
session_cookie: { name: "agentmon_session", ttl: "168h" }
login_rate_limit: { max_attempts: 100, window: "1m" }
enroll_rate_limit: { max_attempts: 100, window: "1m" }
EOF
"$root/hubd" user set-password --username dev --config "$root/hub.yaml" >/dev/null
"$root/hubd" --config "$root/hub.yaml" >"$root/hub.log" 2>&1 & pids+=($!)

await() {
  local answer
  for _ in $(seq 100); do
    if answer=$(curl -fsS "$1" 2>/dev/null) && [[ $answer == *"${2:-}"* ]]; then return; fi
    sleep 0.1
  done
  echo "$1 did not answer${2:+ with $2}" >&2
  cat "$root"/*.log >&2
  exit 1
}
await "$hub/healthz"

reply=$(curl -fsS -X POST -H 'Content-Type: application/json' \
  -d '{"hostname":"devhost","os":"darwin","arch":"arm64","agentVersion":"dev","target":{"osUser":"dev","socket":"'"$socket"'","label":"default"}}' \
  "$(sed 's/localhost/127.0.0.1/' <<<"$hub")/api/v1/enroll")
field() { sed -E 's/.*"'"$1"'":"([^"]*)".*/\1/' <<<"$reply"; }

umask 077
field bearer > "$root/hub_token"
field signingKey > "$root/signing_key"
printf 'dev-hook-token' > "$root/hook_token"
cat > "$root/agent.toml" <<EOF
listen = "127.0.0.1:8377"
server_id = "devhost"
hub_token = "file:$root/hub_token"
directive_key = "file:$root/signing_key"
hook_token = "file:$root/hook_token"
scrollback_lines = 5000
[[targets]]
  os_user = "dev"
  socket_name = "$socket"
  label = "default"
EOF

if [ -n "${AGENTMON_CONVERSATIONS:-}" ]; then
  unset CLAUDE_CONFIG_DIR CODEX_HOME ZDOTDIR
  mkdir -p "$root/programs" "$HOME/.claude" "$HOME/.codex"
  go build -o "$root/programs/claude" ./agent/cmd/agentmon-standin
  # tmux names a process after what a symlink leads to.
  ln "$root/programs/claude" "$root/programs/codex"
  echo "PATH='$root/programs':\$PATH" | tee "$HOME/.zprofile" > "$HOME/.bash_profile"
  for settings in claude:.claude/settings.json codex:.codex/hooks.json; do
    "$root/agentmon-agent" hooks install --config "$root/agent.toml" --provider "${settings%%:*}" --settings "$HOME/${settings#*:}" >/dev/null
  done
fi

for name in ${AGENTMON_SESSIONS:-one two three four}; do
  tmux -L "$socket" -f /dev/null new-session -d -s "$name" -x 120 -y 40 -c "$root/home" "${AGENTMON_SHELL:-/bin/bash --norc}"
done
"$root/agentmon-agent" --config "$root/agent.toml" >"$root/agent.log" 2>&1 & pids+=($!)
await http://127.0.0.1:8377/healthz
"$root/hubd" server approve --config "$root/hub.yaml" devhost >/dev/null

if [ -n "${AGENTMON_CONVERSATIONS:-}" ]; then
  await http://127.0.0.1:8377/healthz '"claude","codex"'
  ask() {
    printf %s "$2" | curl -fsS -b "$root/cookies" -c "$root/cookies" -H 'Content-Type: application/json' -H "X-CSRF-Token: ${csrf:-}" -d @- "$hub/api/v1/$1"
  }
  password=$(sed 's/[\\"]/\\&/g' <<<"$AGENTMON_PASSWORD")
  reply=$(ask auth/login '{"username":"dev","password":"'"$password"'"}')
  csrf=$(field csrfToken)
  for conversation in $AGENTMON_CONVERSATIONS; do
    name=${conversation%%:*}
    mkdir "$HOME/$name"
    ask servers/devhost/sessions '{"name":"'"$name"'","agent":"'"${conversation#*:}"'","cwd":"'"$HOME/$name"'"}' >/dev/null
  done
fi

cat > "$root/status" <<EOF
#!/bin/sh
# usage: status <session> <blocked|working|done>
case "\$2" in
  blocked) set -- "\$1" Notification permission_prompt ;;
  working) set -- "\$1" UserPromptSubmit "" ;;
  done) set -- "\$1" Stop "" ;;
  *) echo "usage: status <session> <blocked|working|done>" >&2; exit 2 ;;
esac
pane=\$(tmux -L $socket display-message -p -t "=\$1:" '#{pane_id}')
TMUX=\$(tmux -L $socket display-message -p '#{socket_path},0,0') exec "$root/agentmon-agent" \\
  hook-test --config "$root/agent.toml" --pane "\$pane" --event "\$2" --notification-kind "\$3"
EOF
chmod +x "$root/status"

echo "ready: $hub  user: dev  tmux: tmux -L $socket"
echo "status: $root/status <session> <blocked|working|done>"
wait
