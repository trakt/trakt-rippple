#!/bin/bash
set -Eeuo pipefail

usage() {
    cat <<'EOF'
Usage: Scripts/upload-builds.sh [--archive-only] [--foreground]

Archives Rippple for iOS/iPadOS and Mac Catalyst, then uploads both builds to
App Store Connect. Runs detached by default and posts a notification when done.

  --archive-only  Build both archives but upload nothing.
  --foreground    Stay attached to the terminal instead of detaching.

Authentication uses the account signed in to Xcode. To use an App Store Connect
API key instead, set ASC_KEY_PATH, ASC_KEY_ID and ASC_ISSUER_ID, either in the
environment or in ~/.appstoreconnect/rippple-upload.env.
EOF
}

ARCHIVE_ONLY=0
FOREGROUND=0
for argument in "$@"; do
    case "$argument" in
        --archive-only) ARCHIVE_ONLY=1 ;;
        --foreground) FOREGROUND=1 ;;
        -h | --help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT="$ROOT/Rippple.xcodeproj"
SCHEME="Rippple"
STAMP="$(date +%Y-%m-%d_%H-%M-%S)"
LOG_DIR="$HOME/Library/Logs/RipppleUpload"
KEY_CONFIG="$HOME/.appstoreconnect/rippple-upload.env"
ARCHIVE_DIR="$HOME/Library/Developer/Xcode/Archives/$(date +%Y-%m-%d)"
IOS_ARCHIVE="$ARCHIVE_DIR/Rippple iOS $STAMP.xcarchive"
MAC_ARCHIVE="$ARCHIVE_DIR/Rippple Mac $STAMP.xcarchive"

if [[ "$FOREGROUND" == 0 ]]; then
    mkdir -p "$LOG_DIR"
    LOG="$LOG_DIR/$STAMP.log"
    nohup "$0" --foreground "$@" >"$LOG" 2>&1 &
    echo "Started in the background (pid $!)."
    echo "Follow it with: tail -f \"$LOG\""
    exit 0
fi

notify() {
    osascript -e "display notification \"$1\" with title \"Rippple upload\"" >/dev/null 2>&1 || true
}

STEP="Starting"
trap 'notify "Failed: $STEP"; echo "FAILED: $STEP" >&2' ERR

step() {
    STEP="$1"
    echo
    echo "=== $(date +%H:%M:%S) $STEP ==="
}

if [[ -f "$KEY_CONFIG" ]]; then
    # shellcheck disable=SC1090
    source "$KEY_CONFIG"
fi

AUTHENTICATION=()
if [[ -n "${ASC_KEY_PATH:-}" ]]; then
    if [[ ! -f "$ASC_KEY_PATH" || -z "${ASC_KEY_ID:-}" || -z "${ASC_ISSUER_ID:-}" ]]; then
        echo "ASC_KEY_PATH must point to a key file, with ASC_KEY_ID and ASC_ISSUER_ID set." >&2
        exit 2
    fi
    AUTHENTICATION=(
        -authenticationKeyPath "$ASC_KEY_PATH"
        -authenticationKeyID "$ASC_KEY_ID"
        -authenticationKeyIssuerID "$ASC_ISSUER_ID"
    )
fi

archive() {
    caffeinate -i xcodebuild archive \
        -project "$PROJECT" \
        -scheme "$SCHEME" \
        -destination "$1" \
        -archivePath "$2" \
        -allowProvisioningUpdates \
        ${AUTHENTICATION[@]+"${AUTHENTICATION[@]}"}
}

upload() {
    caffeinate -i xcodebuild -exportArchive \
        -archivePath "$1" \
        -exportOptionsPlist "$EXPORT_OPTIONS" \
        -exportPath "$WORK_DIR/export" \
        -allowProvisioningUpdates \
        ${AUTHENTICATION[@]+"${AUTHENTICATION[@]}"}
}

step "Checking the working tree"
cd "$ROOT"
echo "Branch: $(git rev-parse --abbrev-ref HEAD) @ $(git rev-parse --short HEAD)"
if [[ -n "$(git status --porcelain --untracked-files=no)" ]]; then
    echo "WARNING: uncommitted changes will be part of these builds:"
    git status --short --untracked-files=no
fi
xcodebuild -project "$PROJECT" -scheme "$SCHEME" -showBuildSettings 2>/dev/null |
    grep -E "^ +(MARKETING_VERSION|CURRENT_PROJECT_VERSION) = " || true

WORK_DIR="$(mktemp -d)"
EXPORT_OPTIONS="$WORK_DIR/ExportOptions.plist"
cat >"$EXPORT_OPTIONS" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key>
    <string>app-store-connect</string>
    <key>destination</key>
    <string>upload</string>
    <key>signingStyle</key>
    <string>automatic</string>
    <key>uploadSymbols</key>
    <true/>
    <key>manageAppVersionAndBuildNumber</key>
    <true/>
</dict>
</plist>
EOF

step "Archiving iOS/iPadOS"
archive "generic/platform=iOS" "$IOS_ARCHIVE"

step "Archiving Mac Catalyst"
archive "generic/platform=macOS,variant=Mac Catalyst" "$MAC_ARCHIVE"

if [[ "$ARCHIVE_ONLY" == 1 ]]; then
    step "Done"
    echo "Archives are in $ARCHIVE_DIR. Nothing was uploaded."
    notify "Both archives built. Nothing uploaded."
    exit 0
fi

step "Uploading iOS/iPadOS"
upload "$IOS_ARCHIVE"

step "Uploading Mac Catalyst"
upload "$MAC_ARCHIVE"

step "Done"
echo "Both builds were uploaded to App Store Connect."
notify "Both builds uploaded to App Store Connect."
