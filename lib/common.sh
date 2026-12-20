#!/usr/bin/env bash

CLEAN_SWEEP_VERSION="0.1.0"
readonly CLEAN_SWEEP_VERSION

_log() {
    local level="$1" color="$2"
    shift 2
    if [[ -t 2 && ! ${NO_COLOR+x} ]]; then
        printf '\033[%smCleanSweep %s:\033[0m %s\n' "$color" "$level" "$*" >&2
    else
        printf 'CleanSweep %s: %s\n' "$level" "$*" >&2
    fi
}

log_info() {
    _log INFO 36 "$*"
}

log_success() {
    _log OK 32 "$*"
}

log_warn() {
    _log WARN 33 "$*"
}

log_error() {
    _log ERROR 31 "$*"
}

show_banner() {
    cat <<'EOF'
+------------------------+
|      CleanSweep        |
| safe disk visibility   |
+------------------------+
EOF
}

terminal_cell() {
    local value="$1" width="$2"
    if [[ ! "$width" =~ ^[0-9]+$ ]] || (( width < 1 )); then
        log_error "Terminal cell width must be a positive integer"
        return 2
    fi
    if (( ${#value} > width )); then
        if (( width <= 3 )); then
            printf '%s' "${value:0:width}"
        else
            printf '%s...' "${value:0:width-3}"
        fi
    else
        printf '%s' "$value"
    fi
}

terminal_path_cell() {
    local value="$1" width="$2" head_width tail_width
    if [[ ! "$width" =~ ^[0-9]+$ ]] || (( width < 1 )); then
        log_error "Terminal path width must be a positive integer"
        return 2
    fi
    if (( ${#value} <= width )); then
        printf '%s' "$value"
    elif (( width <= 3 )); then
        printf '%s' "${value: -width}"
    else
        head_width=$(((width - 3) / 2))
        tail_width=$((width - 3 - head_width))
        printf '%s...%s' "${value:0:head_width}" "${value: -tail_width}"
    fi
}

json_quote() {
    local value="${1-}" output='"' char char_code escaped index
    for (( index=0; index<${#value}; index+=1 )); do
        char="${value:index:1}"
        case "$char" in
            '"') output+='\"' ;;
            '\') output+='\\' ;;
            $'\b') output+='\b' ;;
            $'\f') output+='\f' ;;
            $'\n') output+='\n' ;;
            $'\r') output+='\r' ;;
            $'\t') output+='\t' ;;
            *)
                printf -v char_code '%d' "'$char"
                if (( char_code < 32 )); then
                    printf -v escaped '\\u%04x' "$char_code"
                    output+="$escaped"
                else
                    output+="$char"
                fi
                ;;
        esac
    done
    output+='"'
    printf '%s' "$output"
}

_normalize_decimal() {
    local value="$1"
    while [[ ${#value} -gt 1 && "${value:0:1}" == "0" ]]; do
        value="${value:1}"
    done
    printf '%s\n' "$value"
}

_decimal_exceeds() {
    local value="$1" limit="$2"
    if (( ${#value} > ${#limit} )); then
        return 0
    fi
    if (( ${#value} < ${#limit} )); then
        return 1
    fi
    [[ "$value" > "$limit" ]]
}

validate_positive_integer() {
    local value normalized max_value="9223372036854775807"
    value="${1-}"
    [[ "$value" =~ ^[0-9]+$ ]] || return 1
    normalized="$(_normalize_decimal "$value")"
    [[ "$normalized" != "0" ]] || return 1
    ! _decimal_exceeds "$normalized" "$max_value"
}

validate_age_days() {
    local value normalized max_days
    value="${1-}"
    validate_positive_integer "$value" || return 1
    normalized="$(_normalize_decimal "$value")"
    max_days="$((9223372036854775807 / 86400))"
    ! _decimal_exceeds "$normalized" "$max_days"
}

parse_size() {
    local value digits unit normalized multiplier max_value
    value="${1-}"
    [[ "$value" =~ ^([0-9]+)([KkMmGg]?)$ ]] || return 1
    digits="${BASH_REMATCH[1]}"
    unit="${BASH_REMATCH[2]}"
    normalized="$(_normalize_decimal "$digits")"
    [[ "$normalized" != "0" ]] || return 1

    case "${unit^^}" in
        K) multiplier=1024 ;;
        M) multiplier=1048576 ;;
        G) multiplier=1073741824 ;;
        *) multiplier=1 ;;
    esac

    max_value="$((9223372036854775807 / multiplier))"
    _decimal_exceeds "$normalized" "$max_value" && return 1
    printf '%s\n' "$((10#$normalized * multiplier))"
}

validate_size() {
    local ignored
    ignored="$(parse_size "${1-}")" || return 1
    [[ -n "$ignored" ]]
}

validate_path() {
    local path="${1-}"
    [[ -n "$path" ]] || return 1
    realpath -m -- "$path" >/dev/null 2>&1
}

resolve_runtime_dir() {
    local configured="$1"
    if [[ "$configured" == /* ]]; then
        printf '%s\n' "$configured"
    else
        printf '%s/%s\n' "$CLEAN_SWEEP_ROOT" "$configured"
    fi
}

configure_runtime_dirs() {
    STATE_DIR="$(resolve_runtime_dir "$STATE_DIR")"
    QUEUE_DIR="$(resolve_runtime_dir "$QUEUE_DIR")"
    LOG_DIR="$(resolve_runtime_dir "$LOG_DIR")"
    REPORT_DIR="$(resolve_runtime_dir "$REPORT_DIR")"
    QUEUE_FILE="$QUEUE_DIR/pending.queue"
}

_validate_config() {
    local path

    if (( ${#TARGET_PATHS[@]} == 0 )); then
        log_error "TARGET_PATHS must contain at least one path"
        return 1
    fi
    for path in "${TARGET_PATHS[@]}" "${PROTECTED_PATHS[@]}"; do
        if ! validate_path "$path"; then
            log_error "Invalid configured path: $path"
            return 1
        fi
    done
    if ! validate_size "$LARGE_FILE_BYTES"; then
        log_error "LARGE_FILE_BYTES must be a positive byte count or size with K, M, or G"
        return 1
    fi
    LARGE_FILE_BYTES="$(parse_size "$LARGE_FILE_BYTES")" || return 1
    if ! validate_age_days "$OLD_FILE_DAYS"; then
        log_error "OLD_FILE_DAYS must be a positive integer in days"
        return 1
    fi
    OLD_FILE_DAYS="$(_normalize_decimal "$OLD_FILE_DAYS")"
    case "$ALLOW_PROJECT_ROOT_CLEANUP" in
        true|false) ;;
        *)
            log_error "ALLOW_PROJECT_ROOT_CLEANUP must be true or false"
            return 1
            ;;
    esac

    for path in "$STATE_DIR" "$QUEUE_DIR" "$LOG_DIR" "$REPORT_DIR"; do
        if ! validate_path "$path"; then
            log_error "Invalid runtime directory: $path"
            return 1
        fi
    done
}

load_config() {
    local config_file="${1-}"

    TARGET_PATHS=("${HOME:-/tmp}/Downloads")
    PROTECTED_PATHS=(/etc /usr /var /boot /proc /sys /dev)
    LARGE_FILE_BYTES=104857600
    OLD_FILE_DAYS=30
    TEMP_FILE_GLOBS=("*.tmp" "*.temp" "*~" ".nfs*")
    ALLOW_PROJECT_ROOT_CLEANUP=false
    STATE_DIR="state"
    QUEUE_DIR="queues"
    LOG_DIR="logs"
    REPORT_DIR="reports"

    if [[ -n "$config_file" ]]; then
        if [[ ! -f "$config_file" || ! -r "$config_file" ]]; then
            log_error "Configuration file is missing or unreadable: $config_file"
            return 1
        fi
        # Configuration is executable Bash and must be trusted by the user.
        # shellcheck source=/dev/null
        source "$config_file"
    fi

    _validate_config || return 1
    configure_runtime_dirs
}

ensure_runtime_dirs() {
    mkdir -p -- "$STATE_DIR" "$QUEUE_DIR" "$LOG_DIR" "$REPORT_DIR"
}

path_is_protected() {
    local candidate protected resolved_candidate resolved_protected

    resolved_candidate="$(realpath -m -- "$1")" || return 1
    for protected in "${PROTECTED_PATHS[@]}"; do
        resolved_protected="$(realpath -m -- "$protected")" || continue
        if [[ "$resolved_candidate" == "$resolved_protected" ||
              "$resolved_candidate" == "$resolved_protected/"* ]]; then
            return 0
        fi
    done
    return 1
}

is_temp_file() {
    local basename pattern
    basename="${1##*/}"
    for pattern in "${TEMP_FILE_GLOBS[@]}"; do
        if [[ "$basename" == $pattern ]]; then
            return 0
        fi
    done
    return 1
}
