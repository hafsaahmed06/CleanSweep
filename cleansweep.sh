#!/usr/bin/env bash

set -euo pipefail

CLEAN_SWEEP_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=lib/common.sh
source "$CLEAN_SWEEP_ROOT/lib/common.sh"
# shellcheck source=lib/scan.sh
source "$CLEAN_SWEEP_ROOT/lib/scan.sh"
# shellcheck source=lib/duplicates.sh
source "$CLEAN_SWEEP_ROOT/lib/duplicates.sh"
# shellcheck source=lib/queue.sh
source "$CLEAN_SWEEP_ROOT/lib/queue.sh"
# shellcheck source=lib/cleanup.sh
source "$CLEAN_SWEEP_ROOT/lib/cleanup.sh"
# shellcheck source=lib/report.sh
source "$CLEAN_SWEEP_ROOT/lib/report.sh"

usage() {
    cat <<'EOF'
Usage: cleansweep.sh [OPTIONS] COMMAND [ARGS...]

Commands:
  scan [MODE]          Scan targets (summary, large, old, empty, temp, all)
  dupes                Find duplicate content (default minimum 1 byte)
  queue add PATH       Add a file to the cleanup queue
  queue add --from-scan [--type TYPE]
                       Queue candidates from the latest scan (large, temp, old,
                       empty, or dupe)
  queue list           List queued items and revalidate their safety
  queue remove ID      Remove one queued item
  queue clear [--yes]  Clear queued items (asks for confirmation by default)
  preview              Preview queued cleanup candidates
  clean [--dry-run]     Confirm and execute queued safe removals
  report --format md|txt
                       Write a timestamped cleanup report
  history [--limit N]  View recent audit-log entries (default 20)
  --banner             Show the CleanSweep banner on a terminal
  --help               Show this help
  --version            Show version information

Options:
  --config FILE        Load a Bash configuration file
  --target PATH        Override target paths (repeatable)
  --protected PATH     Override protected paths (repeatable)
  --min-size SIZE      Threshold: large scans default 100M; dupes default 1 byte
  --older-than DAYS    Stale-file age threshold (default from configuration)
  --format FORMAT      Output as table, tsv, pipe, or json (default table)
                       For report, use md or txt (default md)
  --json               Shortcut for --format json
  --tsv                Shortcut for --format tsv
  --exclude-regex RE   Exclude matching paths from dupes (repeatable)
  --large-size SIZE    Alias for --min-size
  --age DAYS           Alias for --older-than
  --state-dir PATH     Override runtime state directory
  --queue-dir PATH     Override queue directory
  --log-dir PATH       Override log directory
  --report-dir PATH    Override report directory
  --allow-root         Permit execution with effective UID 0
  --dry-run            Preview clean items without removing them
  --limit N            Limit history output to the most recent N runs
EOF
}

fail_usage() {
    log_error "$1"
    usage >&2
    exit 2
}

config_file=""
allow_root=false
command=""
cli_large_size=""
cli_age_days=""
cli_format="table"
cli_report_format="md"
cli_pending_format=""
cli_history_limit="20"
cli_banner=false
interactive_menu=false
cli_state_dir=""
cli_queue_dir=""
cli_log_dir=""
cli_report_dir=""
cli_target_paths=()
cli_protected_paths=()
cli_exclude_regexes=()
command_args=()
options_ended=false

while (( $# > 0 )); do
    arg="$1"
    shift

    if [[ "$options_ended" == false && "$arg" == "--" ]]; then
        options_ended=true
        continue
    fi

    if [[ "$options_ended" == false ]]; then
        case "$arg" in
            --help|-h)
                command="--help"
                break
                ;;
            --version)
                command="--version"
                break
                ;;
            --json)
                cli_format="json"
                continue
                ;;
            --tsv)
                cli_format="tsv"
                continue
                ;;
            --banner)
                cli_banner=true
                continue
                ;;
            --allow-root)
                allow_root=true
                continue
                ;;
            --from-scan|--yes)
                if [[ "$command" == queue || -z "$command" ]]; then
                    command_args+=("$arg")
                    continue
                fi
                fail_usage "$arg is only valid with the queue command"
                ;;
            --dry-run)
                if [[ "$command" == clean || -z "$command" ]]; then
                    command_args+=("$arg")
                    continue
                fi
                fail_usage "--dry-run is only valid with the clean command"
                ;;
            --type)
                if [[ "$command" != queue && -n "$command" ]]; then
                    fail_usage "--type is only valid with the queue command"
                fi
                if (( $# == 0 )); then
                    fail_usage "--type requires a value"
                fi
                command_args+=("$arg" "$1")
                shift
                continue
                ;;
            --limit)
                if [[ "$command" != history && -n "$command" ]]; then
                    fail_usage "--limit is only valid with history"
                fi
                if (( $# == 0 )); then
                    fail_usage "--limit requires a value"
                fi
                validate_positive_integer "$1" || fail_usage "History limit must be a positive integer"
                cli_history_limit="$(_normalize_decimal "$1")"
                shift
                continue
                ;;
            --format)
                if (( $# == 0 )); then
                    fail_usage "--format requires a value"
                fi
                value="$1"
                shift
                if [[ -z "$command" ]]; then
                    cli_pending_format="$value"
                elif [[ "$command" == report ]]; then
                    case "$value" in
                        md|txt) cli_report_format="$value" ;;
                        *) fail_usage "Format must be table, tsv, pipe, json, md, or txt: $value" ;;
                    esac
                else
                    case "$value" in
                        table|tsv|pipe|json) cli_format="$value" ;;
                        *) fail_usage "Format must be table, tsv, pipe, or json: $value" ;;
                    esac
                fi
                continue
                ;;
            --config|--target|--protected|--large-size|--min-size|--age|--older-than|--exclude-regex|--state-dir|--queue-dir|--log-dir|--report-dir)
                if (( $# == 0 )); then
                    fail_usage "$arg requires a value"
                fi
                value="$1"
                shift
                case "$arg" in
                    --config) config_file="$value" ;;
                    --target)
                        validate_path "$value" || fail_usage "Invalid target path: $value"
                        cli_target_paths+=("$value")
                        ;;
                    --protected)
                        validate_path "$value" || fail_usage "Invalid protected path: $value"
                        cli_protected_paths+=("$value")
                        ;;
                    --large-size|--min-size)
                        cli_large_size="$(parse_size "$value")" ||
                            fail_usage "Invalid size threshold: $value"
                        ;;
                    --age|--older-than)
                        validate_age_days "$value" ||
                            fail_usage "Age must be a positive integer number of days: $value"
                        cli_age_days="$(_normalize_decimal "$value")"
                        ;;
                    --exclude-regex)
                        cli_exclude_regexes+=("$value")
                        ;;
                    --state-dir)
                        validate_path "$value" || fail_usage "Invalid state directory: $value"
                        cli_state_dir="$value"
                        ;;
                    --queue-dir)
                        validate_path "$value" || fail_usage "Invalid queue directory: $value"
                        cli_queue_dir="$value"
                        ;;
                    --log-dir)
                        validate_path "$value" || fail_usage "Invalid log directory: $value"
                        cli_log_dir="$value"
                        ;;
                    --report-dir)
                        validate_path "$value" || fail_usage "Invalid report directory: $value"
                        cli_report_dir="$value"
                        ;;
                esac
                continue
                ;;
            --*)
                fail_usage "Unknown option: $arg"
                ;;
        esac
    fi

    if [[ -z "$command" ]]; then
        command="$arg"
    else
        command_args+=("$arg")
    fi
done

if [[ -z "$command" ]]; then
    command="--help"
    interactive_menu=true
fi

if [[ -n "$cli_pending_format" ]]; then
    if [[ "$command" == report ]]; then
        case "$cli_pending_format" in
            md|txt) cli_report_format="$cli_pending_format" ;;
            *) fail_usage "Report format must be md or txt: $cli_pending_format" ;;
        esac
    else
        case "$cli_pending_format" in
            table|tsv|pipe|json) cli_format="$cli_pending_format" ;;
            *) fail_usage "Format must be table, tsv, pipe, or json: $cli_pending_format" ;;
        esac
    fi
fi

if [[ "$cli_banner" == true || "$interactive_menu" == true ]]; then
    if [[ -t 1 && "$cli_format" == table ]]; then
        show_banner
    fi
fi

case "$command" in
    --help|help)
        usage
        exit 0
        ;;
    --version)
        printf 'CleanSweep %s\n' "$CLEAN_SWEEP_VERSION"
        exit 0
        ;;
esac

if (( ${#cli_exclude_regexes[@]} > 0 )) &&
    [[ "$command" != dupes && "$command" != duplicates && "$command" != queue ]]; then
    fail_usage "--exclude-regex is only valid with the dupes command or queue"
fi

if (( EUID == 0 )) && [[ "$allow_root" != true ]]; then
    log_error "Refusing to run as root. Pass --allow-root to explicitly override."
    exit 2
fi

if [[ -z "$config_file" ]]; then
    if [[ -r "$CLEAN_SWEEP_ROOT/config/cleansweep.conf" ]]; then
        config_file="$CLEAN_SWEEP_ROOT/config/cleansweep.conf"
    else
        config_file="$CLEAN_SWEEP_ROOT/config/cleansweep.conf.example"
    fi
fi
load_config "$config_file"

if (( ${#cli_target_paths[@]} > 0 )); then
    TARGET_PATHS=("${cli_target_paths[@]}")
fi
if (( ${#cli_protected_paths[@]} > 0 )); then
    PROTECTED_PATHS=("${cli_protected_paths[@]}")
fi
if [[ -n "$cli_large_size" ]]; then
    LARGE_FILE_BYTES="$cli_large_size"
fi
if [[ -n "$cli_age_days" ]]; then
    OLD_FILE_DAYS="$cli_age_days"
fi
if [[ -n "$cli_state_dir" ]]; then
    STATE_DIR="$cli_state_dir"
fi
if [[ -n "$cli_queue_dir" ]]; then
    QUEUE_DIR="$cli_queue_dir"
fi
if [[ -n "$cli_log_dir" ]]; then
    LOG_DIR="$cli_log_dir"
fi
if [[ -n "$cli_report_dir" ]]; then
    REPORT_DIR="$cli_report_dir"
fi
_validate_config
configure_runtime_dirs

run_scan_mode() {
    local mode="$1" format="$2" snapshot_file="${3-}"
    case "$mode" in
        all|candidates) scan_candidates "$format" "$snapshot_file" ;;
        summary) scan_summary "$format" "$snapshot_file" ;;
        large|large-files) scan_large_files "$LARGE_FILE_BYTES" "$format" "$snapshot_file" ;;
        old|stale) scan_stale_files "$OLD_FILE_DAYS" "$format" "$snapshot_file" ;;
        empty|empty-dirs) find_empty_directories "$format" "$snapshot_file" ;;
        temp|temporary) scan_temp_files "$format" "$snapshot_file" ;;
        *) fail_usage "Unknown scan mode: $mode" ;;
    esac
}

run_scan_with_snapshot() (
    local mode="$1" format="$2" snapshot_data snapshot_file="" timestamp
    ensure_runtime_dirs
    snapshot_data="$(mktemp)" || {
        log_error "Unable to create a temporary scan snapshot"
        exit 1
    }
    cleanup_snapshot_files() {
        rm -f -- "$snapshot_data"
        if [[ -n "$snapshot_file" ]]; then
            rm -f -- "$snapshot_file"
        fi
    }
    trap cleanup_snapshot_files EXIT

    run_scan_mode "$mode" "$format" "$snapshot_data"
    timestamp="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    snapshot_file="$(mktemp "$STATE_DIR/.last_scan.XXXXXX")" || {
        log_error "Unable to create the latest scan snapshot file"
        exit 1
    }
    {
        printf '# generated_at_utc\t%s\n' "$timestamp"
        cat -- "$snapshot_data"
    } > "$snapshot_file"
    mv -f -- "$snapshot_file" "$STATE_DIR/last_scan.tsv"
    snapshot_file=""
    log_info "Saved latest scan snapshot: $STATE_DIR/last_scan.tsv"
)

AUDIT_KIND=""
AUDIT_SUBCOMMAND=""
AUDIT_COUNT=0
AUDIT_BYTES_RECLAIMED=0
DUPLICATE_AUDIT_RESULT_FILE=""
case "$command" in
    scan)
        AUDIT_KIND=scan
        AUDIT_SUBCOMMAND="scan ${command_args[0]-all}"
        ;;
    dupes|duplicates)
        AUDIT_KIND=dupes
        AUDIT_SUBCOMMAND=dupes
        ;;
    queue)
        case "${command_args[0]-list}" in
            add)
                AUDIT_KIND=queue
                AUDIT_SUBCOMMAND="queue add"
                ;;
            remove|clear)
                AUDIT_KIND=queue
                AUDIT_SUBCOMMAND="queue ${command_args[0]}"
                ;;
            list)
                ;;
            *)
                if (( ${#command_args[@]} > 0 )); then
                    AUDIT_KIND=queue
                    AUDIT_SUBCOMMAND="queue add"
                fi
                ;;
        esac
        ;;
    clean)
        AUDIT_KIND=clean
        if [[ "${command_args[0]-}" == "--dry-run" ]]; then
            AUDIT_SUBCOMMAND="clean --dry-run"
        else
            AUDIT_SUBCOMMAND=clean
        fi
        ;;
esac
if [[ -n "$AUDIT_SUBCOMMAND" ]]; then
    if [[ "$AUDIT_KIND" == dupes ]]; then
        ensure_runtime_dirs
        DUPLICATE_AUDIT_RESULT_FILE="$(mktemp "$STATE_DIR/.audit-duplicates.XXXXXX")" || {
            log_error "Unable to initialize duplicate audit count file"
            exit 1
        }
    fi
    trap report_audit_exit EXIT
fi

case "$command" in
    scan)
        scan_mode="${command_args[0]-all}"
        (( ${#command_args[@]} <= 1 )) || fail_usage "scan accepts one mode"
        run_scan_with_snapshot "$scan_mode" "$cli_format"
        ;;
    dupes|duplicates)
        (( ${#command_args[@]} == 0 )) || fail_usage "dupes does not accept positional arguments"
        duplicate_min_size="${cli_large_size:-1}"
        if (( ${#cli_exclude_regexes[@]} > 0 )); then
            report_duplicates "$duplicate_min_size" "$cli_format" "${cli_exclude_regexes[@]}"
        else
            report_duplicates "$duplicate_min_size" "$cli_format"
        fi
        ;;
    queue)
        queue_command "${command_args[@]}"
        ;;
    queue-list)
        (( ${#command_args[@]} == 0 )) || fail_usage "queue-list does not accept positional arguments"
        queue_list
        ;;
    preview|cleanup)
        (( ${#command_args[@]} == 0 )) || fail_usage "preview does not accept positional arguments"
        cleanup_preview
        ;;
    clean)
        if (( ${#command_args[@]} == 0 )); then
            cleanup_execute false
        elif (( ${#command_args[@]} == 1 )) && [[ "${command_args[0]}" == "--dry-run" ]]; then
            cleanup_execute true
        else
            fail_usage "Usage: clean [--dry-run]"
        fi
        ;;
    report)
        (( ${#command_args[@]} == 0 )) || fail_usage "report does not accept positional arguments"
        write_cleanup_report "$cli_report_format"
        ;;
    history)
        (( ${#command_args[@]} == 0 )) || fail_usage "history does not accept positional arguments"
        show_history "$cli_history_limit"
        ;;
    check-config)
        (( ${#command_args[@]} == 0 )) || fail_usage "check-config does not accept positional arguments"
        log_success "Configuration is valid: $config_file"
        ;;
    *)
        fail_usage "Unknown command: $command"
        ;;
esac
