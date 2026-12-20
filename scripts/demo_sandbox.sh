#!/usr/bin/env bash

set -euo pipefail

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
DEMO_ROOT="/tmp/cleansweep_demo"
TARGET_DIR="$DEMO_ROOT/target"
CONFIG_FILE="$DEMO_ROOT/cleansweep.conf"

if (( EUID == 0 )); then
    printf 'Refusing to prepare the demo as root; run as an unprivileged user.\n' >&2
    exit 1
fi

if [[ -e "$DEMO_ROOT" || -L "$DEMO_ROOT" ]]; then
    printf 'Refusing to overwrite existing demo path: %s\n' "$DEMO_ROOT" >&2
    printf 'Inspect or move that path yourself, then rerun this script.\n' >&2
    exit 1
fi

mkdir -m 700 -- "$DEMO_ROOT"
mkdir -p -- "$TARGET_DIR/empty-demo" "$TARGET_DIR/protected"

head -c 104857600 /dev/zero > "$TARGET_DIR/large-demo.bin"
printf 'Synthetic stale lab fixture.\n' > "$TARGET_DIR/stale-note.log"
touch -d '45 days ago' -- "$TARGET_DIR/stale-note.log"
printf 'Synthetic temporary session data.\n' > "$TARGET_DIR/session.tmp"
printf 'Synthetic cache entry.\n' > "$TARGET_DIR/thumbnail.cache"
printf 'Synthetic duplicate content for the lab demo.\n' > "$TARGET_DIR/duplicate-a.txt"
cp -- "$TARGET_DIR/duplicate-a.txt" "$TARGET_DIR/duplicate-b.txt"
printf 'This protected fixture should remain untouched.\n' > "$TARGET_DIR/protected/keep.tmp"

cat > "$CONFIG_FILE" <<EOF
TARGET_PATHS=("$TARGET_DIR")
PROTECTED_PATHS=("$TARGET_DIR/protected")
LARGE_FILE_BYTES=104857600
OLD_FILE_DAYS=30
TEMP_FILE_GLOBS=("*.tmp" "*.temp" "*~" ".nfs*" "*.cache")
ALLOW_PROJECT_ROOT_CLEANUP=false
STATE_DIR="$DEMO_ROOT/state"
QUEUE_DIR="$DEMO_ROOT/queues"
LOG_DIR="$DEMO_ROOT/logs"
REPORT_DIR="$DEMO_ROOT/reports"
EOF

printf 'CleanSweep demo sandbox is ready: %s\n' "$DEMO_ROOT"
printf 'Synthetic large file: %s\n' "$TARGET_DIR/large-demo.bin"
printf 'Protected fixture: %s\n\n' "$TARGET_DIR/protected/keep.tmp"
printf 'Run these commands from the repository root:\n\n'
printf 'cd -- %q\n' "$REPO_ROOT"
cat <<'EOF'

# 1. Validate the isolated demo configuration and inspect storage.
bash ./cleansweep.sh --config /tmp/cleansweep_demo/cleansweep.conf check-config
bash ./cleansweep.sh --config /tmp/cleansweep_demo/cleansweep.conf scan summary

# 2. Scan large, stale, temporary/cache, and empty-directory candidates.
bash ./cleansweep.sh --config /tmp/cleansweep_demo/cleansweep.conf scan large --min-size 100M
bash ./cleansweep.sh --config /tmp/cleansweep_demo/cleansweep.conf queue add --from-scan --type large
bash ./cleansweep.sh --config /tmp/cleansweep_demo/cleansweep.conf scan old --older-than 30
bash ./cleansweep.sh --config /tmp/cleansweep_demo/cleansweep.conf queue add --from-scan --type old
bash ./cleansweep.sh --config /tmp/cleansweep_demo/cleansweep.conf scan temp
bash ./cleansweep.sh --config /tmp/cleansweep_demo/cleansweep.conf queue add --from-scan --type temp
bash ./cleansweep.sh --config /tmp/cleansweep_demo/cleansweep.conf scan empty
bash ./cleansweep.sh --config /tmp/cleansweep_demo/cleansweep.conf queue add --from-scan --type empty

# 3. Detect the duplicate pair and queue only the suggested extra copy.
bash ./cleansweep.sh --config /tmp/cleansweep_demo/cleansweep.conf dupes --min-size 1
bash ./cleansweep.sh --config /tmp/cleansweep_demo/cleansweep.conf queue add --from-scan --type dupe

# 4. Review the complete queue; preview does not remove anything.
bash ./cleansweep.sh --config /tmp/cleansweep_demo/cleansweep.conf queue list
bash ./cleansweep.sh --config /tmp/cleansweep_demo/cleansweep.conf preview

# 5. Execute only after reviewing the preview. At the prompt, enter exactly:
bash ./cleansweep.sh --config /tmp/cleansweep_demo/cleansweep.conf clean
# Type DELETE at the prompt and press Enter; it is confirmation input, not a shell command.

# 6. Review the audit history and generate a Markdown cleanup report.
bash ./cleansweep.sh --config /tmp/cleansweep_demo/cleansweep.conf history --limit 20
bash ./cleansweep.sh --config /tmp/cleansweep_demo/cleansweep.conf report --format md
EOF
