#!/bin/sh
# Builds the app and installs it on the iPhone paired with this Mac (plugged in, or
# on the same Wi-Fi once paired). Same approach as a free-Apple-ID install from
# Xcode, without opening Xcode.
#
# With a free Apple ID the install stops opening after 7 days: run this again.
# The app keeps its settings and Keychain items across a reinstall.
#
#   ios/tools/install.sh [team id] [bundle id]
#     team id     default: the first team in Xcode > Settings > Accounts
#     bundle id   default: dev.guildhall.app; pass your own if Apple says it is taken
#
# The team id is read here and passed on the command line, never written into
# project.yml: the repository is public.
set -eu
cd "$(dirname "$0")/.."
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
# A tool that reinstalls before the 7 days run out can pass a folder it keeps, so a refresh
# rebuilds incrementally instead of from scratch.
DD="${RENEW_DERIVED_DATA:-$TMP/dd}"

TEAM="${1:-$(defaults read com.apple.dt.Xcode IDEProvisioningTeamByIdentifier 2>/dev/null | sed -nE 's/.*teamID = ([A-Z0-9]{10});/\1/p' | head -1)}"
[ -n "$TEAM" ] || { echo "no team: add your Apple ID in Xcode > Settings > Accounts"; exit 1; }
BUNDLE="${2:-dev.guildhall.app}"

command -v xcodegen >/dev/null 2>&1 || { echo "xcodegen not found: brew install xcodegen"; exit 1; }
xcodegen generate --quiet

xcrun devicectl list devices --json-output "$TMP/dev.json" >/dev/null
set -- $(python3 - "$TMP/dev.json" <<'EOF'
import json, sys
d = [x for x in json.load(open(sys.argv[1]))["result"]["devices"]
     if x["hardwareProperties"].get("platform") == "iOS"]
print(d[0]["identifier"], d[0]["hardwareProperties"]["udid"]) if d else None
EOF
)
[ "$#" -eq 2 ] || { echo "no iPhone found: plug it in and unlock it"; exit 1; }

xcodebuild -project Guildhall.xcodeproj -scheme Guildhall -configuration Release -destination "id=$2" \
	-derivedDataPath "$DD" -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
	DEVELOPMENT_TEAM="$TEAM" PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE" \
	-quiet build
xcrun devicectl device install app --device "$1" "$DD/Build/Products/Release-iphoneos/Guildhall.app" >/dev/null
echo "installed on the iPhone; with a free Apple ID, run this again within 7 days"
