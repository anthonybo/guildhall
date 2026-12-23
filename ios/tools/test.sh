#!/bin/sh
# Generates the project and runs the unit and UI tests in an iOS simulator.
#   ios/tools/test.sh                 all tests
#   ios/tools/test.sh unit            unit tests only (GuildhallTests)
#   ios/tools/test.sh ui              UI tests only (GuildhallUITests)
#   ios/tools/test.sh unit desktop    several at once: one build and one simulator start
# Never touches a real phone or a real guildhall server: the tests use blank,
# separately named settings and hosts that do not exist.
set -eu
cd "$(dirname "$0")/.."

command -v xcodegen >/dev/null 2>&1 || { echo "xcodegen not found: brew install xcodegen"; exit 1; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

xcodegen generate --quiet

# An available iPhone on the newest installed iOS runtime. Picked at run time
# because simulator names and runtimes differ between machines and Xcode versions.
xcrun simctl list devices available -j > "$TMP/devices.json"
SIM="$(python3 - "$TMP/devices.json" <<'EOF'
import json, re, sys
devices = json.load(open(sys.argv[1]))["devices"]
def version(runtime):
    m = re.search(r"iOS-(\d+)-(\d+)", runtime)
    return (int(m.group(1)), int(m.group(2))) if m else None
best = None
for runtime, items in devices.items():
    v = version(runtime)
    if v is None:
        continue
    for d in items:
        if d.get("isAvailable") and d["name"].startswith("iPhone"):
            key = (v, d["name"])
            if best is None or key > best[0]:
                best = (key, d["udid"])
print(best[1] if best else "")
EOF
)"
[ -n "$SIM" ] || { echo "no available iPhone simulator: add one in Xcode > Settings > Components"; exit 1; }
echo "simulator: $(xcrun simctl list devices | grep "$SIM" | sed 's/^ *//')"

ONLY=""
[ $# -gt 0 ] || set -- all
for WHICH in "$@"; do
case "$WHICH" in
	unit) ONLY="$ONLY -only-testing:GuildhallTests" ;;
	ui) ONLY="$ONLY -only-testing:GuildhallUITests" ;;
	# Against a live server: run through tools/e2e.sh, which starts a throwaway one.
	e2e) ONLY="$ONLY -only-testing:GuildhallUITests/LiveServerUITests" ;;
	# Against a live server AND a scratch Claude session in a scratch cmux workspace;
	# it types, so it is never pointed at anyone's real session.
	terminal) ONLY="$ONLY -only-testing:GuildhallUITests/LiveTerminalUITests" ;;
	# A link on the scratch session's screen: copied from the menu, opened by a tap. Taps only.
	links) ONLY="$ONLY -only-testing:GuildhallUITests/LiveLinkUITests" ;;
	# The scratch session's backlog pane: its chip, a tap in it, the Backlog key. Taps only.
	backlog) ONLY="$ONLY -only-testing:GuildhallUITests/LiveBacklogUITests" ;;
	# Screenshots of every screen against the same server and scratch session; types, never sends.
	tour) ONLY="$ONLY -only-testing:GuildhallUITests/LiveTourUITests" ;;
	# Approving a control request on a throwaway server with control on and one request
	# waiting; set up by hand as LiveGrantsUITests says. Approves only the expected code.
	grants) ONLY="$ONLY -only-testing:GuildhallUITests/LiveGrantsUITests" ;;
	# Two throwaway servers, a request waiting on the second, approved from its link while
	# the first is in use. Set up as LiveComputersUITests says.
	computers) ONLY="$ONLY -only-testing:GuildhallUITests/LiveComputersUITests" ;;
	# The home screen's banner for a request waiting on a throwaway server; taps it, never
	# approves. Set up as LiveBannerUITests says.
	banner) ONLY="$ONLY -only-testing:GuildhallUITests/LiveBannerUITests" ;;
	# The desktop card and the process list against a throwaway server whose desktop
	# helper is the stand-in. Set up as LiveDesktopUITests says. Ends only invented processes.
	desktop) ONLY="$ONLY -only-testing:GuildhallUITests/LiveDesktopUITests" ;;
	# The message box returns to the bottom however the keyboard goes away. Needs no server.
	keyboard) ONLY="$ONLY -only-testing:GuildhallUITests/KeyboardGapUITests" ;;
	# A sent message leaves the box, whatever the keyboard still held. Needs no server.
	sending) ONLY="$ONLY -only-testing:GuildhallUITests/SentMessageUITests" ;;
	all) ONLY=""; break ;;
	*) echo "usage: $0 [unit|ui|e2e|terminal|links|backlog|tour|grants|computers|banner|desktop|keyboard|sending]"; exit 2 ;;
esac
done

# The build is kept between runs, so a run compiles what changed instead of the whole app:
# a new temp folder each time meant a clean build for every run. Safe to delete.
DD="${GUILDHALL_TEST_DD:-$HOME/Library/Caches/guildhall-ios-tests}"
mkdir -p "$DD"

# The exit status is xcodebuild's own, not a pipe's: nothing is piped here, so a
# failed build or test fails this script (see CLAUDE.md on `$?` after a pipe).
# shellcheck disable=SC2086
xcodebuild test -project Guildhall.xcodeproj -scheme Guildhall \
	-destination "id=$SIM" -derivedDataPath "$DD" \
	-resultBundlePath "$TMP/result.xcresult" \
	-quiet $ONLY > "$TMP/log.txt" 2>&1 || STATUS=$?
grep -E "error:|warning:" "$TMP/log.txt" || true

# GUILDHALL_KEEP_RESULT=<path> keeps the result bundle, screenshots and all, for
# `xcrun xcresulttool export attachments`; otherwise it goes with the temp directory.
[ -z "${GUILDHALL_KEEP_RESULT:-}" ] || cp -R "$TMP/result.xcresult" "$GUILDHALL_KEEP_RESULT"

# Counts and failures from the result bundle, which is what Xcode itself reads,
# rather than from scraping the log.
if xcrun xcresulttool get test-results summary --path "$TMP/result.xcresult" --compact > "$TMP/summary.json" 2>/dev/null; then
	python3 - "$TMP/summary.json" <<'EOF'
import json, sys
s = json.load(open(sys.argv[1]))
print("passed %s, failed %s, skipped %s" % (s.get("passedTests"), s.get("failedTests"), s.get("skippedTests")))
for f in s.get("testFailures", []):
    print("  FAILED %s: %s" % (f.get("testIdentifierString") or f.get("testName"), f.get("failureText")))
EOF
fi
if [ "${STATUS:-0}" -ne 0 ]; then
	grep -q "error:" "$TMP/log.txt" || tail -30 "$TMP/log.txt"
	echo "FAILED (xcodebuild exit ${STATUS})"
	exit "$STATUS"
fi
echo "tests passed"
