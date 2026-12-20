#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
TEMP_ROOT="$(mktemp -d)"
trap 'rm -rf -- "$TEMP_ROOT"' EXIT

mkdir -p "$TEMP_ROOT/tmp"
export TMPDIR="$TEMP_ROOT/tmp"
cd "$TEMP_ROOT"

CLEAN_SWEEP_ROOT="$ROOT"
source "$ROOT/lib/common.sh"

for bash_file in "$ROOT/cleansweep.sh" "$ROOT"/lib/*.sh; do
    bash -n "$bash_file"
done

[[ "$(parse_size 2M)" == "2097152" ]]
[[ "$(parse_size 1K)" == "1024" ]]
[[ "$(parse_size 1G)" == "1073741824" ]]
validate_positive_integer 7
validate_age_days 30
validate_path "$TEMP_ROOT"
if validate_positive_integer 0 || validate_age_days 0 || validate_size 1KB ||
    validate_path "" || validate_age_days 106751991167301 || parse_size 9223372036854775807G; then
    printf 'A zero or malformed numeric value passed validation\n' >&2
    exit 1
fi

CONFIG="$TEMP_ROOT/test.conf"
cat > "$CONFIG" <<EOF
TARGET_PATHS=("$TEMP_ROOT/target")
PROTECTED_PATHS=("$TEMP_ROOT/protected" "$TEMP_ROOT/target/protected-area")
LARGE_FILE_BYTES=1
OLD_FILE_DAYS=99999
TEMP_FILE_GLOBS=("*.tmp")
STATE_DIR="$TEMP_ROOT/state"
QUEUE_DIR="$TEMP_ROOT/queues"
LOG_DIR="$TEMP_ROOT/logs"
REPORT_DIR="$TEMP_ROOT/reports"
EOF
mkdir -p "$TEMP_ROOT/target/empty dir" "$TEMP_ROOT/target/protected-area/empty" \
    "$TEMP_ROOT/protected/empty" "$TEMP_ROOT/dupe-fixture/build" \
    "$TEMP_ROOT/dupe-fixture/.git/objects" "$TEMP_ROOT/-scan-target" \
    "$TEMP_ROOT/empty-target"
printf 'data' > "$TEMP_ROOT/target/large.dat"
head -c 2048 /dev/zero > "$TEMP_ROOT/target/big file.bin"
printf 'temp' > "$TEMP_ROOT/target/name with spaces.tmp"
newline_file="$TEMP_ROOT/target/$(printf 'line\nbreak.tmp')"
printf 'temp' > "$newline_file"
printf 'old' > "$TEMP_ROOT/target/stale.log"
touch -d '3 days ago' "$TEMP_ROOT/target/stale.log"
printf 'secret' > "$TEMP_ROOT/protected/hidden.tmp"
printf 'dupe' > "$TEMP_ROOT/dupe-fixture/copy-a.bin"
printf 'dupe' > "$TEMP_ROOT/dupe-fixture/copy-b.bin"
newline_duplicate="$TEMP_ROOT/dupe-fixture/$(printf 'line\nname.bin')"
printf 'dupe' > "$newline_duplicate"
printf 'nope' > "$TEMP_ROOT/dupe-fixture/unique.bin"
printf 'x' > "$TEMP_ROOT/dupe-fixture/tiny-a.bin"
printf 'x' > "$TEMP_ROOT/dupe-fixture/tiny-b.bin"
printf 'dupe' > "$TEMP_ROOT/dupe-fixture/build/generated.bin"
printf 'dupe' > "$TEMP_ROOT/dupe-fixture/.git/objects/generated.bin"
printf 'temp' > "$TEMP_ROOT/-scan-target/-leading.tmp"
printf 'temp' > "$TEMP_ROOT/-scan-target/bracket[1].tmp"
printf 'same' > "$TEMP_ROOT/-scan-target/-duplicate[1].bin"
printf 'same' > "$TEMP_ROOT/-scan-target/duplicate[2].bin"
long_basename="$(printf '%100s' '')"
long_basename="${long_basename// /x}.tmp"
printf 'long temporary fixture\n' > "$TEMP_ROOT/-scan-target/$long_basename"
long_dirname="${long_basename%.tmp}"
mkdir -p -- "$TEMP_ROOT/-scan-target/$long_dirname"

load_config "$CONFIG"
source "$ROOT/lib/guards.sh"
if guard_cleanup_path / "$TEMP_ROOT/target"; then
    printf 'Filesystem root was not blocked\n' >&2
    exit 1
else
    [[ $? -eq 4 ]]
fi
if guard_cleanup_path "$HOME" "$TEMP_ROOT/target"; then
    printf 'HOME was not blocked\n' >&2
    exit 1
else
    [[ $? -eq 4 ]]
fi
if guard_cleanup_path "$TEMP_ROOT/protected/hidden.tmp" "$TEMP_ROOT/protected"; then
    printf 'Configured protected path was not blocked\n' >&2
    exit 1
else
    [[ $? -eq 5 ]]
fi
if guard_cleanup_path "$TEMP_ROOT/target/large.dat" "$TEMP_ROOT/protected"; then
    printf 'Path outside the requested target root was accepted\n' >&2
    exit 1
else
    [[ $? -eq 3 ]]
fi
mkdir -p "$TEMP_ROOT/project/.git" "$TEMP_ROOT/project/src"
printf 'project' > "$TEMP_ROOT/project/Makefile"
printf 'project source' > "$TEMP_ROOT/project/src/data"
if guard_cleanup_path "$TEMP_ROOT/project/Makefile" "$TEMP_ROOT/project"; then
    printf 'Project-root marker was not blocked\n' >&2
    exit 1
else
    [[ $? -eq 6 ]]
fi
if guard_cleanup_path "$TEMP_ROOT/project/src/data" "$TEMP_ROOT/project"; then
    printf 'A file inside a project root was not blocked\n' >&2
    exit 1
else
    [[ $? -eq 6 ]]
fi
OVERRIDE_CONFIG="$TEMP_ROOT/override.conf"
cp "$CONFIG" "$OVERRIDE_CONFIG"
printf '\nALLOW_PROJECT_ROOT_CLEANUP=true\n' >> "$OVERRIDE_CONFIG"
load_config "$OVERRIDE_CONFIG"
guard_cleanup_path "$TEMP_ROOT/project/src/data" "$TEMP_ROOT/project"
[[ "$CLEANUP_CANONICAL_PATH" == "$TEMP_ROOT/project/src/data" ]]
mkdir -p "$TEMP_ROOT/outside"
printf 'outside' > "$TEMP_ROOT/outside/external.data"
if ln -s "$TEMP_ROOT/outside/external.data" "$TEMP_ROOT/target/external-link" 2>/dev/null &&
    [[ -L "$TEMP_ROOT/target/external-link" ]]; then
    if guard_cleanup_path "$TEMP_ROOT/target/external-link" "$TEMP_ROOT/target"; then
        printf 'Symlink escaping the target root was accepted\n' >&2
        exit 1
    else
        [[ $? -eq 3 ]]
    fi
fi

help_status=0
"$ROOT/cleansweep.sh" --help >/dev/null || help_status=$?
[[ "$help_status" -eq 0 ]]
version_status=0
version_output="$("$ROOT/cleansweep.sh" --version)" || version_status=$?
[[ "$version_status" -eq 0 ]]
grep -q '^CleanSweep ' <<< "$version_output"
banner_help_output="$("$ROOT/cleansweep.sh" --banner --help)"
if grep -Fq '+------------------------+' <<< "$banner_help_output"; then
    printf 'Banner was not suppressed for non-TTY output\n' >&2
    exit 1
fi
banner_tsv_output="$("$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" \
    --banner --tsv scan large)"
grep -q '^SIZE_BYTES[[:space:]]MODIFIED_EPOCH' <<< "$banner_tsv_output"
if grep -Fq '+------------------------+' <<< "$banner_tsv_output"; then
    printf 'Banner contaminated TSV output\n' >&2
    exit 1
fi
banner_json_output="$("$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" \
    --banner --json dupes)"
grep -q '^\[' <<< "$banner_json_output"
if grep -Fq '+------------------------+' <<< "$banner_json_output"; then
    printf 'Banner contaminated JSON output\n' >&2
    exit 1
fi

if (( EUID == 0 )); then
    if "$ROOT/cleansweep.sh" --config "$CONFIG" check-config >/dev/null 2>&1; then
        printf 'Root execution was not rejected\n' >&2
        exit 1
    fi
fi

"$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" check-config
"$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" check-config
no_color_output="$(NO_COLOR=1 "$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" check-config 2>&1)"
[[ "$no_color_output" != *$'\033'* ]]
leading_target_output="$("$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" \
    --target "-scan-target" scan temp --format tsv)"
printf -v escaped_leading_target '%q' './-scan-target/-leading.tmp'
printf -v escaped_bracket_target '%q' './-scan-target/bracket[1].tmp'
grep -Fq -- "$escaped_leading_target" <<< "$leading_target_output"
grep -Fq -- "$escaped_bracket_target" <<< "$leading_target_output"
leading_target_table="$("$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" \
    --target "-scan-target" scan temp)"
if ! awk 'length($0) > 80 { failed=1 } END { exit failed }' <<< "$leading_target_table"; then
    printf 'Scan table exceeded 80 columns\n' >&2
    exit 1
fi
grep -Fq '...' <<< "$leading_target_table"
leading_empty_table="$("$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" \
    --target "-scan-target" scan empty)"
if ! awk 'length($0) > 80 { failed=1 } END { exit failed }' <<< "$leading_empty_table"; then
    printf 'Empty-directory output exceeded 80 columns\n' >&2
    exit 1
fi
grep -Fq '...' <<< "$leading_empty_table"
leading_dupe_output="$("$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" \
    --target "-scan-target" --min-size 4 dupes --format tsv)"
printf -v escaped_leading_duplicate '%q' './-scan-target/-duplicate[1].bin'
printf -v escaped_bracket_duplicate '%q' './-scan-target/duplicate[2].bin'
grep -Fq -- "$escaped_leading_duplicate" <<< "$leading_dupe_output"
grep -Fq -- "$escaped_bracket_duplicate" <<< "$leading_dupe_output"
leading_dupe_table="$("$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" \
    --target "-scan-target" --min-size 4 dupes)"
if ! awk 'length($0) > 80 { failed=1 } END { exit failed }' <<< "$leading_dupe_table"; then
    printf 'Duplicate table exceeded 80 columns\n' >&2
    exit 1
fi

PATH_CONFIG="$TEMP_ROOT/path-fixture.conf"
cat > "$PATH_CONFIG" <<EOF
TARGET_PATHS=("$TEMP_ROOT/-scan-target")
PROTECTED_PATHS=("$TEMP_ROOT/protected")
LARGE_FILE_BYTES=1
OLD_FILE_DAYS=30
TEMP_FILE_GLOBS=("*.tmp")
STATE_DIR="$TEMP_ROOT/path-state"
QUEUE_DIR="$TEMP_ROOT/path-queues"
LOG_DIR="$TEMP_ROOT/path-logs"
REPORT_DIR="$TEMP_ROOT/path-reports"
EOF
"$ROOT/cleansweep.sh" --allow-root --config "$PATH_CONFIG" \
    queue add -- "-scan-target/-leading.tmp"
"$ROOT/cleansweep.sh" --allow-root --config "$PATH_CONFIG" --min-size 4 \
    queue add --from-scan --type dupe
path_queue_output="$("$ROOT/cleansweep.sh" --allow-root --config "$PATH_CONFIG" queue list)"
grep -Fq -- '-leading.tmp' <<< "$path_queue_output"
grep -Fq -- 'bracket' <<< "$path_queue_output"

EMPTY_CONFIG="$TEMP_ROOT/empty-target.conf"
cat > "$EMPTY_CONFIG" <<EOF
TARGET_PATHS=("$TEMP_ROOT/empty-target")
PROTECTED_PATHS=("$TEMP_ROOT/protected")
LARGE_FILE_BYTES=1
OLD_FILE_DAYS=30
TEMP_FILE_GLOBS=("*.tmp")
STATE_DIR="$TEMP_ROOT/empty-state"
QUEUE_DIR="$TEMP_ROOT/empty-queues"
LOG_DIR="$TEMP_ROOT/empty-logs"
REPORT_DIR="$TEMP_ROOT/empty-reports"
EOF
empty_root_output="$("$ROOT/cleansweep.sh" --allow-root --config "$EMPTY_CONFIG" \
    scan empty --format tsv)"
if grep -Fq -- "$TEMP_ROOT/empty-target" <<< "$empty_root_output"; then
    printf 'Empty-directory scan included the configured target root\n' >&2
    exit 1
fi
printf 'PATH\n%s\n' "$TEMP_ROOT/empty-target" > "$TEMP_ROOT/empty-state/last_scan.tsv"
if "$ROOT/cleansweep.sh" --allow-root --config "$EMPTY_CONFIG" \
    queue add --from-scan --type empty >/dev/null 2>&1; then
    printf 'Queue accepted a configured target root for removal\n' >&2
    exit 1
fi
"$ROOT/cleansweep.sh" --allow-root --config "$EMPTY_CONFIG" queue list >/dev/null
printf 'ID\tACTION\tSIZE_BYTES\tREASON\tCANONICAL_PATH\tSHA256_OR_DASH\n1\trmdir\t0\tempty\t%s\t-\n' \
    "$TEMP_ROOT/empty-target" > "$TEMP_ROOT/empty-queues/pending.queue"
if "$ROOT/cleansweep.sh" --allow-root --config "$EMPTY_CONFIG" queue list >/dev/null 2>&1; then
    printf 'Queue read accepted a configured target root for removal\n' >&2
    exit 1
fi
scan_output="$("$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" scan)"
grep -q 'large.dat' <<< "$scan_output"
if grep -q 'hidden.tmp' <<< "$scan_output"; then
    printf 'Protected path appeared in scan output\n' >&2
    exit 1
fi

override_output="$("$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" \
    --target "$TEMP_ROOT/protected" --protected "$TEMP_ROOT/target" scan)"
grep -q 'hidden.tmp' <<< "$override_output"
if "$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" --large-size 0M scan >/dev/null 2>&1; then
    printf 'Invalid size threshold was accepted\n' >&2
    exit 1
fi
small_threshold_output="$("$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" \
    --large-size 1K --age 1 scan)"
if grep -q 'large.dat' <<< "$small_threshold_output"; then
    printf 'CLI threshold overrides were not applied\n' >&2
    exit 1
fi
large_output="$("$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" \
    --min-size 1K scan large --format tsv)"
grep -Fq 'big\ file.bin' <<< "$large_output"
old_output="$("$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" \
    scan old --older-than 2 --format pipe)"
grep -Fq 'stale.log' <<< "$old_output"
temp_output="$("$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" scan temp --format tsv)"
printf -v escaped_newline '%q' "$newline_file"
grep -Fq "$escaped_newline" <<< "$temp_output"
empty_output="$("$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" scan empty --format tsv)"
grep -Fq 'empty\ dir' <<< "$empty_output"
if grep -Fq 'protected-area' <<< "$empty_output"; then
    printf 'Protected empty directory appeared in scan output\n' >&2
    exit 1
fi
summary_output="$("$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" scan summary --format tsv)"
grep -q '^TYPE[[:space:]]NAME' <<< "$summary_output"
grep -Fq $'directory\t' <<< "$summary_output"
summary_table_output="$("$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" scan summary)"
if ! awk 'length($0) > 80 { failed=1 } END { exit failed }' <<< "$summary_table_output"; then
    printf 'Summary table exceeded 80 columns\n' >&2
    exit 1
fi
json_scan_output="$("$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" \
    --target "$TEMP_ROOT/target" --json scan temp)"
grep -q '"size_bytes":' <<< "$json_scan_output"
printf -v json_newline_path '%s' "$newline_file"
json_newline_path="${json_newline_path//$'\n'/\\n}"
grep -Fq "\"path\":\"$json_newline_path\"" <<< "$json_scan_output"
json_summary_output="$("$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" scan summary --json)"
grep -q '"filesystems":\[' <<< "$json_summary_output"
grep -q '"top_directories":\[' <<< "$json_summary_output"
json_empty_output="$("$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" scan empty --json)"
grep -q '"path":' <<< "$json_empty_output"
tsv_scan_output="$("$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" --tsv scan large)"
grep -q '^SIZE_BYTES[[:space:]]MODIFIED_EPOCH' <<< "$tsv_scan_output"
snapshot_file="$TEMP_ROOT/state/last_scan.tsv"
snapshot_timestamp="$(head -n 1 "$snapshot_file")"
[[ "$snapshot_timestamp" =~ ^#\ generated_at_utc$'\t'[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]
grep -q '^SIZE_BYTES[[:space:]]MODIFIED_EPOCH' "$snapshot_file"

duplicates_output="$("$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" \
    --target "$TEMP_ROOT/dupe-fixture" --min-size 4 \
    --exclude-regex '(^|/)(build|\.git)(/|$)' --format tsv dupes)"
grep -Fq $'TYPE\tSET\tALGORITHM' <<< "$duplicates_output"
grep -Eq $'file\t[0-9]+\tSHA256\t[0-9a-f]+\t4\t3\t8\tKEEP' <<< "$duplicates_output"
grep -Eq $'file\t[0-9]+\tSHA256\t[0-9a-f]+\t4\t3\t8\tDUPLICATE' <<< "$duplicates_output"
grep -Fq $'total\t-\t-\t-\t-\t-\t8\t' <<< "$duplicates_output"
grep -Fq 'copy-a.bin' <<< "$duplicates_output"
grep -Fq 'copy-b.bin' <<< "$duplicates_output"
printf -v escaped_duplicate '%q' "$newline_duplicate"
grep -Fq "$escaped_duplicate" <<< "$duplicates_output"
if grep -Eq 'generated.bin|unique.bin|tiny-' <<< "$duplicates_output"; then
    printf 'Duplicate exclusions or size filtering failed\n' >&2
    exit 1
fi
json_dupe_output="$("$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" \
    --target "$TEMP_ROOT/dupe-fixture" --min-size 4 \
    --exclude-regex '(^|/)(build|\.git)(/|$)' --json dupes)"
grep -q '"type":"file"' <<< "$json_dupe_output"
grep -q '"type":"total","reclaimable_bytes":8' <<< "$json_dupe_output"
[[ "$(grep -c '"type":"file"' <<< "$json_dupe_output")" -eq 3 ]]
[[ "$(wc -l <<< "$json_dupe_output")" -eq 6 ]]
if "$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" --target "$TEMP_ROOT/dupe-fixture" \
    --exclude-regex '[' dupes >/dev/null 2>&1; then
    printf 'Invalid duplicate exclusion regex was accepted\n' >&2
    exit 1
fi
no_duplicate_output="$("$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" \
    --target "$TEMP_ROOT/dupe-fixture" --min-size 5 dupes --format tsv)"
if grep -Fq $'file\t' <<< "$no_duplicate_output"; then
    printf 'Duplicate minimum-size filter was not applied\n' >&2
    exit 1
fi
"$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" scan temp >/dev/null
"$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" queue add --from-scan --type temp
QUEUE_FILE="$TEMP_ROOT/queues/pending.queue"
grep -Fq '%0A' "$QUEUE_FILE"
temp_queue_output="$("$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" queue list)"
grep -Fq 'name\ with\ spaces.tmp' <<< "$temp_queue_output"
grep -Fq 'line\nbreak.tmp' <<< "$temp_queue_output"

"$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" scan empty >/dev/null
"$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" queue add --from-scan --type empty
grep -Fq $'\trmdir\t0\tempty\t' "$QUEUE_FILE"

"$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" --min-size 1K scan large >/dev/null
"$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" queue add --from-scan --type large
"$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" queue add "$TEMP_ROOT/target/big file.bin"
queue_output="$("$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" queue list)"
grep -Fq 'big\ file.bin' <<< "$queue_output"
[[ "$(grep -c 'big file.bin' "$QUEUE_FILE")" -eq 1 ]]
large_queue_id="$(awk -F '\t' '$2 == "delete_file" && $4 == "large" && $5 ~ /big file[.]bin/ { print $1; exit }' "$QUEUE_FILE")"
[[ -n "$large_queue_id" ]]
"$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" queue remove "$large_queue_id"
printf '999\tdelete_file\t6\tmanual\t%s\t-\n' "$TEMP_ROOT/protected/hidden.tmp" >> "$QUEUE_FILE"
if "$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" queue list >/dev/null 2>&1; then
    printf 'Queue listing accepted a newly protected path\n' >&2
    exit 1
fi
if unsafe_preview="$("$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" preview 2>&1)"; then
    printf 'Preview accepted a newly protected path\n' >&2
    exit 1
fi
grep -q 'Paths failing safety checks: 1' <<< "$unsafe_preview"
grep -q 'hidden.tmp' <<< "$unsafe_preview"
"$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" queue remove 999

if "$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" queue clear >/dev/null 2>&1; then
    printf 'Queue clear did not require confirmation\n' >&2
    exit 1
fi

DUPE_QUEUE_CONFIG="$TEMP_ROOT/dupe-queue.conf"
cat > "$DUPE_QUEUE_CONFIG" <<EOF
TARGET_PATHS=("$TEMP_ROOT/dupe-fixture")
PROTECTED_PATHS=("$TEMP_ROOT/protected")
LARGE_FILE_BYTES=1
OLD_FILE_DAYS=30
TEMP_FILE_GLOBS=("*.tmp")
ALLOW_PROJECT_ROOT_CLEANUP=true
STATE_DIR="$TEMP_ROOT/dupe-state"
QUEUE_DIR="$TEMP_ROOT/dupe-queues"
LOG_DIR="$TEMP_ROOT/dupe-logs"
REPORT_DIR="$TEMP_ROOT/dupe-reports"
EOF
"$ROOT/cleansweep.sh" --allow-root --config "$DUPE_QUEUE_CONFIG" \
    --exclude-regex '(^|/)(build|\.git)(/|$)' \
    queue add --from-scan --type dupe
dupe_queue_output="$("$ROOT/cleansweep.sh" --allow-root --config "$DUPE_QUEUE_CONFIG" queue list)"
grep -q 'copy-b.bin' <<< "$dupe_queue_output"
grep -Fq 'line\nname.bin' <<< "$dupe_queue_output"
[[ "$(awk -F '\t' 'NR > 1 { count++ } END { print count+0 }' "$TEMP_ROOT/dupe-queues/pending.queue")" -eq 3 ]]

cleanup_output="$("$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" preview 2>&1)"
grep -q 'Total queued items: 3' <<< "$cleanup_output"
grep -q 'Total bytes to reclaim: 8' <<< "$cleanup_output"
grep -Eq '^temp[[:space:]]+2[[:space:]]+8$' <<< "$cleanup_output"
if ! awk 'length($0) > 80 { failed=1 } END { exit failed }' <<< "$cleanup_output"; then
    printf 'Cleanup preview exceeded 80 columns\n' >&2
    exit 1
fi
[[ -f "$newline_file" && -f "$TEMP_ROOT/target/name with spaces.tmp" ]]
dry_run_output="$("$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" clean --dry-run 2>&1)"
grep -q 'deleted=0' <<< "$dry_run_output"
grep -q 'skipped=3' <<< "$dry_run_output"
grep -q 'failed=0' <<< "$dry_run_output"
dry_run_report="$(awk '/^Per-item report:/ { print $3 }' <<< "$dry_run_output")"
[[ "$(grep -c $'\tskipped\t' "$dry_run_report")" -eq 3 ]]
[[ -f "$newline_file" && -f "$TEMP_ROOT/target/name with spaces.tmp" ]]
if printf 'delete\n' | "$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" clean >/dev/null 2>&1; then
    printf 'Clean accepted a confirmation token other than DELETE\n' >&2
    exit 1
fi
[[ -f "$newline_file" && -f "$TEMP_ROOT/target/name with spaces.tmp" ]]
clean_output="$(printf 'DELETE\n' | "$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" clean)"
grep -q 'deleted=3' <<< "$clean_output"
grep -q 'skipped=0' <<< "$clean_output"
grep -q 'failed=0' <<< "$clean_output"
[[ ! -e "$newline_file" && ! -e "$TEMP_ROOT/target/name with spaces.tmp" ]]
[[ ! -d "$TEMP_ROOT/target/empty dir" ]]
before_snapshot="$(awk '/^Before snapshot:/ { print $3 }' <<< "$clean_output")"
after_snapshot="$(awk '/^After snapshot:/ { print $3 }' <<< "$clean_output")"
cleanup_report="$(awk '/^Per-item report:/ { print $3 }' <<< "$clean_output")"
[[ -f "$before_snapshot" && -f "$after_snapshot" && -f "$cleanup_report" ]]
grep -q $'^filesystem\t' "$before_snapshot"
grep -q $'^target_size\t' "$before_snapshot"
grep -q $'^filesystem\t' "$after_snapshot"
grep -q $'^target_size\t' "$after_snapshot"
grep -q $'\tdeleted\t' "$cleanup_report"
[[ -f "$TEMP_ROOT/target/large.dat" ]]
report_output="$("$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" report --format md 2>&1)"
report_file="$(awk '/Wrote cleanup report:/ { print $NF }' <<< "$report_output")"
[[ -f "$report_file" ]]
grep -q '^# CleanSweep Cleanup Report' "$report_file"
grep -q 'Total bytes reclaimed: 8' "$report_file"
grep -q 'Storage metrics' "$report_file"
grep -q 'Top reclaimed items' "$report_file"
grep -q 'Skipped, protected, or failed paths' "$report_file"
grep -q 'Caveats' "$report_file"
text_report_output="$("$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" report --format txt 2>&1)"
text_report_file="$(awk '/Wrote cleanup report:/ { print $NF }' <<< "$text_report_output")"
[[ -f "$text_report_file" ]]
grep -q '^CleanSweep Cleanup Report' "$text_report_file"
[[ -f "$TEMP_ROOT/logs/audit.log" ]]
grep -q $'^TIMESTAMP_UTC\tUSER\tSUBCOMMAND\tTARGET\tCOUNTS\tBYTES_RECLAIMED\tEXIT_CODE$' \
    "$TEMP_ROOT/logs/audit.log"
grep -q $'\tclean --dry-run\t' "$TEMP_ROOT/logs/audit.log"
awk -F '\t' '$3 == "clean" && $6 == 8 { found=1 } END { exit !found }' "$TEMP_ROOT/logs/audit.log"
awk -F '\t' '
    $3 == "scan temp" { scan=1 }
    $3 == "dupes" && $5 > 0 { dupes=1 }
    $3 == "queue add" && $5 > 0 { add=1 }
    $3 == "queue remove" && $5 == 1 { remove=1 }
    END { exit !(scan && dupes && add && remove) }
' "$TEMP_ROOT/logs/audit.log"
history_output="$("$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" history --limit 3)"
grep -q '^TIMESTAMP_UTC' <<< "$history_output"
[[ "$(wc -l <<< "$history_output")" -eq 4 ]]
"$ROOT/cleansweep.sh" --allow-root --config "$CONFIG" queue clear --yes
[[ "$(wc -l < "$QUEUE_FILE")" -eq 1 ]]

printf 'All CleanSweep tests passed.\n'
