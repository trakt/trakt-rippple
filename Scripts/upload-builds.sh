#!/bin/bash
set -Eeuo pipefail

usage() {
    cat <<'EOF'
Usage: Scripts/upload-builds.sh [--archive-only] [--foreground]
       Scripts/upload-builds.sh --status

Archives Rippple for iOS/iPadOS and Mac Catalyst, then uploads both builds to
App Store Connect. Runs detached by default and posts a notification when done.

  --archive-only  Build both archives but upload nothing.
  --foreground    Stay attached to the terminal instead of detaching.
  --status        Print the latest run's progress as JSON and exit. Exits 0
                  while running or after success, 1 after a failure or when no
                  run is recorded.

Progress is written to ~/Library/Logs/RipppleUpload/status.json as the run
goes. --status adds elapsed time and percentages estimated from the durations
of the previous run's steps. Upload percentages come from xcodebuild itself.

Authentication uses the account signed in to Xcode. To use an App Store Connect
API key instead, set ASC_KEY_PATH, ASC_KEY_ID and ASC_ISSUER_ID, either in the
environment or in ~/.appstoreconnect/rippple-upload.env.
EOF
}

LOG_DIR="$HOME/Library/Logs/RipppleUpload"
STATUS_FILE="$LOG_DIR/status.json"

print_status() {
    if [[ ! -f "$STATUS_FILE" ]]; then
        echo '{"state": "none"}'
        exit 1
    fi
    /usr/bin/python3 -I - "$STATUS_FILE" <<'EOF'
import json, os, sys, time

status = json.load(open(sys.argv[1]))
now = time.time()
if status["state"] == "running":
    try:
        os.kill(status["pid"], 0)
    except ProcessLookupError:
        status["state"] = "died"

expected = status.get("expectedSeconds", {})
completed = status.get("completedSteps", {})
step = status.get("step")
step_elapsed = 0
if step:
    end = status["updatedAt"] if status["state"] != "running" else now
    step_elapsed = max(0, end - step["startedAt"])
    step["elapsedSeconds"] = int(step_elapsed)
    step_expected = expected.get(step["key"])
    step["expectedSeconds"] = step_expected
    if status["state"] == "succeeded":
        step["percent"] = 100
    elif step["key"].startswith("upload") and status.get("percent") is not None:
        step["percent"] = status["percent"]
    elif step_expected:
        step["percent"] = min(99, int(step_elapsed / step_expected * 100))
    else:
        step["percent"] = None
status.pop("percent", None)

end = now if status["state"] == "running" else status["updatedAt"]
status["elapsedSeconds"] = int(end - status["startedAt"])

planned = status.get("plannedSteps", [])
if status["state"] == "succeeded":
    status["percent"] = 100
elif planned and all(key in expected for key in planned):
    total = sum(expected[key] for key in planned)
    done = sum(expected[key] for key in planned if key in completed)
    if step and step["key"] not in completed:
        done += min(step_elapsed, expected[step["key"]] * 0.99)
    status["percent"] = min(99, int(done / total * 100)) if total else None
else:
    status["percent"] = None

print(json.dumps(status, indent=2))
sys.exit(1 if status["state"] in ("failed", "died") else 0)
EOF
    exit $?
}

ARCHIVE_ONLY=0
FOREGROUND=0
for argument in "$@"; do
    case "$argument" in
        --archive-only) ARCHIVE_ONLY=1 ;;
        --foreground) FOREGROUND=1 ;;
        --status) print_status ;;
        -h | --help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT="$ROOT/Rippple.xcodeproj"
SCHEME="Rippple"
STAMP="$(date +%Y-%m-%d_%H-%M-%S)"
KEY_CONFIG="$HOME/.appstoreconnect/rippple-upload.env"
ARCHIVE_DIR="$HOME/Library/Developer/Xcode/Archives/$(date +%Y-%m-%d)"
IOS_ARCHIVE="$ARCHIVE_DIR/Rippple iOS $STAMP.xcarchive"
MAC_ARCHIVE="$ARCHIVE_DIR/Rippple Mac $STAMP.xcarchive"

mkdir -p "$LOG_DIR"
if [[ -f "$STATUS_FILE" ]] && grep -q '"state": "running"' "$STATUS_FILE"; then
    RUNNING_PID="$(plutil -extract pid raw -o - "$STATUS_FILE" 2>/dev/null || true)"
    if [[ -n "$RUNNING_PID" ]] && kill -0 "$RUNNING_PID" 2>/dev/null; then
        echo "Another upload is already running (pid $RUNNING_PID). Check it with: $0 --status" >&2
        exit 3
    fi
fi

if [[ "$FOREGROUND" == 0 ]]; then
    LOG="$LOG_DIR/$STAMP.log"
    RIPPPLE_UPLOAD_LOG="$LOG" nohup "$0" --foreground "$@" >"$LOG" 2>&1 &
    echo "Started in the background (pid $!)."
    echo "Follow it with: tail -f \"$LOG\""
    echo "Progress as JSON: $0 --status"
    exit 0
fi

LOG="${RIPPPLE_UPLOAD_LOG:-}"
WORK_DIR="$(mktemp -d)"

json_string() {
    if [[ -z "$1" ]]; then
        printf 'null'
        return 0
    fi
    local value="${1//\\/\\\\}"
    value="${value//\"/\\\"}"
    value="${value//$'\t'/ }"
    value="${value//$'\r'/}"
    printf '"%s"' "$value"
}

# Durations of the 21 Nov 2026 run, used until a run on this Mac has timed a step.
DEFAULT_SECONDS=(check:7 archive-ios:215 archive-mac:377 upload-ios:343 upload-mac:205)
EXPECTED=""
for entry in "${DEFAULT_SECONDS[@]}"; do
    key="${entry%%:*}"
    seconds="$(plutil -extract "completedSteps.$key" raw -o - "$STATUS_FILE" 2>/dev/null ||
        plutil -extract "expectedSeconds.$key" raw -o - "$STATUS_FILE" 2>/dev/null || true)"
    [[ "$seconds" =~ ^[0-9]+$ ]] || seconds="${entry#*:}"
    EXPECTED+="${EXPECTED:+, }\"$key\": $seconds"
done

STEP_KEYS=(check archive-ios archive-mac)
if [[ "$ARCHIVE_ONLY" == 0 ]]; then
    STEP_KEYS+=(upload-ios upload-mac)
fi
PLANNED="$(printf '"%s", ' "${STEP_KEYS[@]}")"
PLANNED="${PLANNED%, }"

STATE="running"
STARTED_AT="$(date +%s)"
COMMIT=""
BRANCH=""
STEP_INDEX=0
STEP_KEY=""
STEP="Starting"
STEP_STARTED_AT="$STARTED_AT"
COMPLETED=""
DETAIL=""
PERCENT=""
ERROR=""

write_status() {
    local step_json="null"
    if [[ -n "$STEP_KEY" ]]; then
        step_json="{\"index\": $STEP_INDEX, \"count\": ${#STEP_KEYS[@]}, \"key\": \"$STEP_KEY\", \"title\": $(json_string "$STEP"), \"startedAt\": $STEP_STARTED_AT}"
    fi
    cat >"$STATUS_FILE.tmp" <<EOF
{
  "state": "$STATE",
  "pid": $$,
  "archiveOnly": $([[ "$ARCHIVE_ONLY" == 1 ]] && echo true || echo false),
  "branch": $(json_string "$BRANCH"),
  "commit": $(json_string "$COMMIT"),
  "log": $(json_string "$LOG"),
  "startedAt": $STARTED_AT,
  "updatedAt": $(date +%s),
  "plannedSteps": [$PLANNED],
  "step": $step_json,
  "detail": $(json_string "$DETAIL"),
  "percent": ${PERCENT:-null},
  "completedSteps": {$COMPLETED},
  "expectedSeconds": {$EXPECTED},
  "error": $(json_string "$ERROR")
}
EOF
    mv "$STATUS_FILE.tmp" "$STATUS_FILE"
}

notify() {
    osascript -e "display notification \"$1\" with title \"Rippple upload\"" >/dev/null 2>&1 || true
}

fail() {
    STATE="failed"
    ERROR="$(tail -n 3 "$WORK_DIR/errors.txt" 2>/dev/null | tr '\n' ' ' || true)"
    ERROR="${ERROR:-$STEP failed}"
    write_status
    notify "Failed: $STEP"
    echo "FAILED: $STEP" >&2
}
trap fail ERR

duration() {
    printf '%dm %02ds' $(($1 / 60)) $(($1 % 60))
}

FINISHED=""
finish_step() {
    FINISHED=""
    if [[ -z "$STEP_KEY" ]]; then
        return 0
    fi
    local seconds=$(($(date +%s) - STEP_STARTED_AT))
    COMPLETED+="${COMPLETED:+, }\"$STEP_KEY\": $seconds"
    case "$STEP_KEY" in
        archive-ios) FINISHED="iOS/iPadOS archived in $(duration $seconds)" ;;
        archive-mac) FINISHED="Mac Catalyst archived in $(duration $seconds)" ;;
        upload-ios) FINISHED="iOS/iPadOS uploaded in $(duration $seconds)" ;;
        upload-mac) FINISHED="Mac Catalyst uploaded in $(duration $seconds)" ;;
    esac
}

step() {
    finish_step
    STEP_KEY="$1"
    STEP="$2"
    STEP_INDEX=$((STEP_INDEX + 1))
    STEP_STARTED_AT="$(date +%s)"
    DETAIL=""
    PERCENT=""
    write_status
    if [[ "$STEP_KEY" == archive-ios ]]; then
        notify "Started from $BRANCH @ $COMMIT. $STEP…"
    elif [[ "$STEP_KEY" != check ]]; then
        notify "${FINISHED:+$FINISHED. }$STEP…"
    fi
    echo
    echo "=== $(date +%H:%M:%S) $STEP ==="
}

track() {
    local line written_at=0 target_pattern="\(in target '([^']+)' from project" progress_pattern="Progress ([0-9]+)%: (.*)$"
    while IFS= read -r line; do
        printf '%s\n' "$line"
        if [[ "$line" == *"error:"* ]]; then
            printf '%s\n' "$line" >>"$WORK_DIR/errors.txt"
        fi
        if [[ "$line" =~ $progress_pattern ]]; then
            if [[ "${BASH_REMATCH[2]}" != *"is complete"* ]] && ((BASH_REMATCH[1] >= ${PERCENT:-0})); then
                PERCENT="${BASH_REMATCH[1]}"
            fi
            DETAIL="${BASH_REMATCH[2]}"
        elif [[ "$line" =~ $target_pattern ]]; then
            DETAIL="${line%% *} in ${BASH_REMATCH[1]}"
        else
            continue
        fi
        if ((SECONDS > written_at)); then
            written_at=$SECONDS
            write_status
        fi
    done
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
        ${AUTHENTICATION[@]+"${AUTHENTICATION[@]}"} 2>&1 | track
}

upload() {
    caffeinate -i xcodebuild -exportArchive \
        -archivePath "$1" \
        -exportOptionsPlist "$EXPORT_OPTIONS" \
        -exportPath "$WORK_DIR/export" \
        -allowProvisioningUpdates \
        ${AUTHENTICATION[@]+"${AUTHENTICATION[@]}"} 2>&1 | track
}

cd "$ROOT"
BRANCH="$(git rev-parse --abbrev-ref HEAD)"
COMMIT="$(git rev-parse --short HEAD)"
step check "Checking the working tree"
echo "Branch: $BRANCH @ $COMMIT"
if [[ -n "$(git status --porcelain --untracked-files=no)" ]]; then
    echo "WARNING: uncommitted changes will be part of these builds:"
    git status --short --untracked-files=no
fi
xcodebuild -project "$PROJECT" -scheme "$SCHEME" -showBuildSettings 2>/dev/null |
    grep -E "^ +(MARKETING_VERSION|CURRENT_PROJECT_VERSION) = " || true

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

step archive-ios "Archiving iOS/iPadOS"
archive "generic/platform=iOS" "$IOS_ARCHIVE"

step archive-mac "Archiving Mac Catalyst"
archive "generic/platform=macOS,variant=Mac Catalyst" "$MAC_ARCHIVE"

if [[ "$ARCHIVE_ONLY" == 0 ]]; then
    step upload-ios "Uploading iOS/iPadOS"
    upload "$IOS_ARCHIVE"

    step upload-mac "Uploading Mac Catalyst"
    upload "$MAC_ARCHIVE"
fi

finish_step
STATE="succeeded"
DETAIL=""
PERCENT=""
write_status
echo
echo "=== $(date +%H:%M:%S) Done ==="
if [[ "$ARCHIVE_ONLY" == 1 ]]; then
    echo "Archives are in $ARCHIVE_DIR. Nothing was uploaded."
    notify "$FINISHED. Both archives built in $(duration $(($(date +%s) - STARTED_AT))). Nothing uploaded."
else
    echo "Both builds were uploaded to App Store Connect."
    notify "$FINISHED. Both builds uploaded to App Store Connect in $(duration $(($(date +%s) - STARTED_AT)))."
fi
