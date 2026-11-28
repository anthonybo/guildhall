#!/bin/sh
# Runs the app in the simulator against a REAL guildhall server — a throwaway one.
#
# The server is `guildhall --headless --demo`: the fictional office, never the real
# registry, listening on 127.0.0.1 only, with its own temporary config directory and a
# passcode generated for this run. Nothing here reads or changes ~/.config/guildhall,
# and no password of anyone's is typed anywhere.
#
# What it proves that the unit tests cannot: signing in with the passcode, the
# Bearer session, the event stream, and the list, all against the server's own code.
# The demo sessions have no terminals, so the terminal is not exercised here.
set -eu
cd "$(dirname "$0")/.."
ROOT="$(cd .. && pwd)"
[ -f "$ROOT/dist/main.mjs" ] || { echo "build guildhall first: npm run build"; exit 1; }

TMP="$(mktemp -d)"
SERVER=""
# Set before anything else can fail: the directory is about to hold this run's passcode,
# and a cleanup armed only after the server starts left it behind whenever an earlier
# line failed. INT and TERM exit, so the EXIT trap runs once and the script stops there
# rather than carrying on after the interrupt.
cleanup() {
	[ -z "$SERVER" ] || kill "$SERVER" 2>/dev/null || :
	rm -rf "$TMP"
}
trap cleanup EXIT
trap 'exit 130' INT TERM
PORT=$(( 47000 + $$ % 1000 ))
# A test value made for this run, never a real passcode.
CODE=$(printf '%04d' $(( $(od -An -N2 -tu2 /dev/urandom) % 10000 )))
printf '%s\n' "$CODE" > "$TMP/passcode"
chmod 600 "$TMP/passcode"
printf '{"serve":true,"host":"127.0.0.1","port":%s,"control":false}\n' "$PORT" > "$TMP/config.json"

GUILDHALL_CONFIG_DIR="$TMP" GUILDHALL_HOME="$TMP" \
	node "$ROOT/dist/main.mjs" --headless --demo --no-awake --port "$PORT" > "$TMP/server.log" 2>&1 &
SERVER=$!

# Up when it answers; the passcode page is a 200 or a redirect, either will do.
i=0
until curl -s -o /dev/null "http://127.0.0.1:$PORT/"; do
	i=$((i + 1))
	[ "$i" -lt 50 ] || { echo "the demo server did not start:"; cat "$TMP/server.log"; exit 1; }
	perl -e 'select(undef,undef,undef,0.2)'
done
echo "demo server on 127.0.0.1:$PORT (pid $SERVER)"

# xcodebuild hands TEST_RUNNER_-prefixed variables to the test process, prefix removed.
TEST_RUNNER_GUILDHALL_E2E_URL="http://127.0.0.1:$PORT" TEST_RUNNER_GUILDHALL_E2E_PASSCODE="$CODE" tools/test.sh e2e
