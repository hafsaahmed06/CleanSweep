#!/usr/bin/env bash

_check_scan_format() {
    case "${1:-table}" in
        table|tsv|pipe|json) return 0 ;;
        *)
            log_error "Format must be table, tsv, pipe, or json: ${1-}"
            return 2
            ;;
    esac
}

_emit_file_header() {
    local format="$1"
    case "$format" in
        tsv) printf 'SIZE_BYTES\tMODIFIED_EPOCH\tREASONS\tPATH\n' ;;
        pipe) printf 'SIZE_BYTES|MODIFIED_EPOCH|REASONS|PATH\n' ;;
        table) printf '%-12s %-20s %-14s %-31s\n' 'SIZE' 'MODIFIED' 'REASONS' 'PATH' ;;
        json) printf '[\n' ;;
    esac
}

_emit_file_row() {
    local format="$1" size="$2" modified="$3" reasons="$4" path="$5" json_path="${6-}"
    local display_size display_date

    case "$format" in
        tsv) printf '%s\t%s\t%s\t%s\n' "$size" "$modified" "$reasons" "$path" ;;
        pipe) printf '%s|%s|%s|%s\n' "$size" "$modified" "$reasons" "$path" ;;
        json)
            printf '{"size_bytes":%s,"modified_epoch":%s,"reasons":%s,"path":%s}' \
                "$size" "$modified" "$(json_quote "$reasons")" "$json_path"
            ;;
        table)
            display_size="$(numfmt --to=iec-i --suffix=B "$size")"
            display_date="$(date -d "@$modified" '+%Y-%m-%d %H:%M:%S')"
            printf '%-12s %-20s %-14s %-31s\n' "$display_size" "$display_date" \
                "$(terminal_cell "$reasons" 14)" "$(terminal_path_cell "$path" 31)"
            ;;
    esac
}

_emit_directory_header() {
    local format="$1"
    case "$format" in
        tsv) printf 'SIZE_BYTES\tPATH\n' ;;
        pipe) printf 'SIZE_BYTES|PATH\n' ;;
        table) printf '%-12s %-67s\n' 'SIZE' 'DIRECTORY' ;;
        json) printf '[\n' ;;
    esac
}

_emit_directory_row() {
    local format="$1" size="$2" path="$3" json_path="${4-}"
    local display_size

    case "$format" in
        tsv) printf 'directory\t-\t%s\t-\t-\t-\t%s\n' "$size" "$path" ;;
        pipe) printf 'directory|-|%s|-|-|-|%s\n' "$size" "$path" ;;
        json) printf '{"size_bytes":%s,"path":%s}' "$size" "$json_path" ;;
        table)
            display_size="$(numfmt --to=iec-i --suffix=B "$size")"
            printf '%-12s %-67s\n' "$display_size" "$(terminal_path_cell "$path" 67)"
            ;;
    esac
}

_scan_files() (
    local mode="$1" threshold="$2" age_days="$3" format="$4" snapshot_file="${5-}"
    local target find_target path size modified cutoff now reason escaped_path json_path record
    local records
    local json_first=true

    _check_scan_format "$format" || exit $?
    if [[ "$mode" == large ]] && ! validate_size "$threshold"; then
        log_error "Minimum size must be a positive byte count or use K, M, or G"
        exit 2
    fi
    if [[ "$mode" == stale ]] && ! validate_age_days "$age_days"; then
        log_error "Older-than threshold must be a positive number of days"
        exit 2
    fi

    records="$(mktemp)" || {
        log_error "Unable to create a temporary scan file"
        exit 1
    }
    trap 'rm -f -- "$records"' EXIT
    if [[ -n "$snapshot_file" ]]; then
        exec 3> "$snapshot_file"
        _emit_file_header tsv >&3
    fi
    now="$(date +%s)"
    cutoff=0
    if [[ "$mode" == stale || "$mode" == candidates ]]; then
        if [[ "$mode" == stale ]]; then
            cutoff=$((now - age_days * 86400))
        else
            cutoff=$((now - OLD_FILE_DAYS * 86400))
        fi
    fi

    for target in "${TARGET_PATHS[@]}"; do
        if [[ ! -d "$target" ]]; then
            log_warn "Skipping missing target directory: $target"
            continue
        fi
        find_target="$target"
        if [[ "$find_target" == -* ]]; then
            find_target="./$find_target"
        fi
        find "$find_target" -type f -print0 |
            while IFS= read -r -d '' path; do
                if path_is_protected "$path"; then
                    continue
                fi
                if ! size="$(stat -c '%s' -- "$path" 2>/dev/null)"; then
                    log_warn "Skipping file that could not be stat'ed: $path"
                    continue
                fi
                if ! modified="$(stat -c '%Y' -- "$path" 2>/dev/null)"; then
                    log_warn "Skipping file that could not be stat'ed: $path"
                    continue
                fi

                case "$mode" in
                    large)
                        (( size >= threshold )) || continue
                        reason="large"
                        ;;
                    stale)
                        (( modified <= cutoff )) || continue
                        reason="old"
                        ;;
                    temp)
                        is_temp_file "$path" || continue
                        reason="temp"
                        ;;
                    candidates)
                        reason=""
                        if (( size >= LARGE_FILE_BYTES )); then
                            reason="large"
                        fi
                        if (( modified <= cutoff )); then
                            if [[ -n "$reason" ]]; then
                                reason+=",old"
                            else
                                reason="old"
                            fi
                        fi
                        if is_temp_file "$path"; then
                            if [[ -n "$reason" ]]; then
                                reason+=",temp"
                            else
                                reason="temp"
                            fi
                        fi
                        [[ -n "$reason" ]] || continue
                        ;;
                esac

                printf -v escaped_path '%q' "$path"
                json_path="$(json_quote "$path")"
                printf '%s\t%s\t%s\t%s\t%s\0' \
                    "$size" "$modified" "$reason" "$escaped_path" "$json_path" >> "$records"
            done
    done

    _emit_file_header "$format"
    while IFS= read -r -d '' record; do
        IFS=$'\t' read -r size modified reason escaped_path json_path <<< "$record"
        if [[ "$format" == json ]]; then
            if [[ "$json_first" == false ]]; then
                printf ',\n'
            fi
            json_first=false
        fi
        _emit_file_row "$format" "$size" "$modified" "$reason" "$escaped_path" "$json_path"
        if [[ -n "$snapshot_file" ]]; then
            _emit_file_row tsv "$size" "$modified" "$reason" "$escaped_path" >&3
        fi
    done < <(LC_ALL=C sort -z -t $'\t' -k1,1nr -- "$records")
    if [[ "$format" == json ]]; then
        printf '\n]\n'
    fi
    if [[ -n "$snapshot_file" ]]; then
        exec 3>&-
    fi
)

scan_candidates() {
    _scan_files candidates "$LARGE_FILE_BYTES" "$OLD_FILE_DAYS" "${1:-table}" "${2-}"
}

scan_large_files() {
    local minimum_size="${1:-$LARGE_FILE_BYTES}"
    local format="${2:-table}"
    local snapshot_file="${3-}"
    minimum_size="$(parse_size "$minimum_size")" || {
        log_error "Invalid minimum file size: ${1-}"
        return 2
    }
    _scan_files large "$minimum_size" "$OLD_FILE_DAYS" "$format" "$snapshot_file"
}

scan_stale_files() {
    local older_than="${1:-$OLD_FILE_DAYS}"
    local format="${2:-table}"
    local snapshot_file="${3-}"
    validate_age_days "$older_than" || {
        log_error "Invalid older-than threshold: ${1-}"
        return 2
    }
    older_than="$(_normalize_decimal "$older_than")"
    _scan_files stale "$LARGE_FILE_BYTES" "$older_than" "$format" "$snapshot_file"
}

scan_temp_files() {
    _scan_files temp "$LARGE_FILE_BYTES" "$OLD_FILE_DAYS" "${1:-table}" "${2-}"
}

_emit_filesystem_header() {
    local format="$1"
    case "$format" in
        tsv) printf 'FILESYSTEM\tTOTAL_BYTES\tUSED_BYTES\tAVAILABLE_BYTES\tUSE_PERCENT\tMOUNTPOINT\n' ;;
        pipe) printf 'FILESYSTEM|TOTAL_BYTES|USED_BYTES|AVAILABLE_BYTES|USE_PERCENT|MOUNTPOINT\n' ;;
        table)
            printf '%-14s %9s %9s %9s %6s %-28s\n' \
                'FILESYSTEM' 'TOTAL' 'USED' 'AVAILABLE' 'USE%' 'MOUNTPOINT'
            ;;
    esac
}

_emit_filesystem_row() {
    local format="$1" filesystem="$2" total="$3" used="$4" available="$5" percent="$6" mountpoint="$7"
    local escaped_filesystem escaped_mountpoint total_display used_display available_display

    printf -v escaped_filesystem '%q' "$filesystem"
    printf -v escaped_mountpoint '%q' "$mountpoint"
    case "$format" in
        json)
            printf '{"filesystem":%s,"total_bytes":%s,"used_bytes":%s,"available_bytes":%s,"use_percent":%s,"mountpoint":%s}' \
                "$(json_quote "$filesystem")" "$total" "$used" "$available" \
                "$(json_quote "$percent")" "$(json_quote "$mountpoint")"
            ;;
        tsv)
            printf 'filesystem\t%s\t%s\t%s\t%s\t%s\t%s\n' \
                "$escaped_filesystem" "$total" "$used" "$available" "$percent" "$escaped_mountpoint"
            ;;
        pipe)
            printf 'filesystem|%s|%s|%s|%s|%s|%s\n' \
                "$escaped_filesystem" "$total" "$used" "$available" "$percent" "$escaped_mountpoint"
            ;;
        table)
            total_display="$(numfmt --to=iec-i --suffix=B "$total")"
            used_display="$(numfmt --to=iec-i --suffix=B "$used")"
            available_display="$(numfmt --to=iec-i --suffix=B "$available")"
            printf '%-14s %9s %9s %9s %6s %-28s\n' \
                "$(terminal_cell "$escaped_filesystem" 14)" \
                "$(terminal_cell "$total_display" 9)" \
                "$(terminal_cell "$used_display" 9)" \
                "$(terminal_cell "$available_display" 9)" \
                "$(terminal_cell "$percent" 6)" \
                "$(terminal_path_cell "$escaped_mountpoint" 28)"
            ;;
    esac
}

scan_summary() (
    local format="${1:-table}" snapshot_file="${2-}"
    local target find_target output line filesystem total used available percent mountpoint key
    local child raw_record size path escaped_path json_path record rank
    local directories
    local -A seen_fs=()
    local json_fs_first=true json_dir_first=true
    _check_scan_format "$format" || exit $?

    if [[ -n "$snapshot_file" ]]; then
        exec 3> "$snapshot_file"
        printf 'TYPE\tNAME\tTOTAL_BYTES\tUSED_BYTES\tAVAILABLE_BYTES\tUSE_PERCENT\tPATH\n' >&3
    fi
    if [[ "$format" == json ]]; then
        printf '{"filesystems":['
    elif [[ "$format" == table ]]; then
        printf '%s\n' 'Filesystem usage'
        _emit_filesystem_header "$format"
    else
        case "$format" in
            tsv) printf 'TYPE\tNAME\tTOTAL_BYTES\tUSED_BYTES\tAVAILABLE_BYTES\tUSE_PERCENT\tPATH\n' ;;
            pipe) printf 'TYPE|NAME|TOTAL_BYTES|USED_BYTES|AVAILABLE_BYTES|USE_PERCENT|PATH\n' ;;
        esac
    fi
    for target in "${TARGET_PATHS[@]}"; do
        if [[ ! -d "$target" ]]; then
            log_warn "Skipping missing target directory: $target"
            continue
        fi
        find_target="$target"
        if [[ "$find_target" == -* ]]; then
            find_target="./$find_target"
        fi
        if ! output="$(df -P -B1 -- "$target")"; then
            log_warn "Unable to read filesystem usage for: $target"
            continue
        fi
        line="${output##*$'\n'}"
        read -r filesystem total used available percent mountpoint <<< "$line"
        key="$filesystem"$'\t'"$mountpoint"
        if [[ ${seen_fs["$key"]+present} ]]; then
            continue
        fi
        seen_fs["$key"]=1
        if [[ "$format" == json ]]; then
            if [[ "$json_fs_first" == false ]]; then
                printf ','
            fi
            json_fs_first=false
        fi
        _emit_filesystem_row "$format" "$filesystem" "$total" "$used" "$available" "$percent" "$mountpoint"
        if [[ -n "$snapshot_file" ]]; then
            _emit_filesystem_row tsv "$filesystem" "$total" "$used" "$available" "$percent" "$mountpoint" >&3
        fi
    done

    if [[ "$format" == json ]]; then
        printf '],"top_directories":['
    elif [[ "$format" == table ]]; then
        printf '\n%s\n' 'Top subdirectories by size (up to 10)'
        _emit_directory_header "$format"
    fi
    directories="$(mktemp)" || {
        log_error "Unable to create a temporary summary file"
        exit 1
    }
    trap 'rm -f -- "$directories"' EXIT

    for target in "${TARGET_PATHS[@]}"; do
        if [[ ! -d "$target" ]]; then
            continue
        fi
        find_target="$target"
        if [[ "$find_target" == -* ]]; then
            find_target="./$find_target"
        fi
        find "$find_target" -mindepth 1 -maxdepth 1 -type d -print0 |
            while IFS= read -r -d '' child; do
                if path_is_protected "$child"; then
                    continue
                fi
                du -s -B1 --null -- "$child" |
                    while IFS= read -r -d '' raw_record; do
                        size="${raw_record%%$'\t'*}"
                        path="${raw_record#*$'\t'}"
                        printf -v escaped_path '%q' "$path"
                        json_path="$(json_quote "$path")"
                        printf '%s\t%s\t%s\0' "$size" "$escaped_path" "$json_path" >> "$directories"
                    done
            done
    done

    rank=0
    while IFS= read -r -d '' record; do
        IFS=$'\t' read -r size escaped_path json_path <<< "$record"
        if [[ "$format" == json ]]; then
            if [[ "$json_dir_first" == false ]]; then
                printf ','
            fi
            json_dir_first=false
        fi
        _emit_directory_row "$format" "$size" "$escaped_path" "$json_path"
        if [[ -n "$snapshot_file" ]]; then
            _emit_directory_row tsv "$size" "$escaped_path" >&3
        fi
        ((rank += 1))
        if (( rank >= 10 )); then
            break
        fi
        :
    done < <(LC_ALL=C sort -z -t $'\t' -k1,1nr -- "$directories")
    if [[ "$format" == json ]]; then
        printf ']}\n'
    fi
    if [[ -n "$snapshot_file" ]]; then
        exec 3>&-
    fi
)

find_empty_directories() (
    local format="${1:-table}" snapshot_file="${2-}" target find_target path escaped_path json_path
    local paths_file json_first=true
    _check_scan_format "$format" || exit $?
    paths_file="$(mktemp)" || {
        log_error "Unable to create a temporary empty-directory scan file"
        exit 1
    }
    trap 'rm -f -- "$paths_file"' EXIT
    if [[ -n "$snapshot_file" ]]; then
        exec 3> "$snapshot_file"
        printf 'PATH\n' >&3
    fi
    case "$format" in
        tsv) printf 'PATH\n' ;;
        pipe) printf 'PATH\n' ;;
        table) printf '%s\n' 'Empty directories' ;;
        json) printf '[\n' ;;
    esac
    for target in "${TARGET_PATHS[@]}"; do
        if [[ ! -d "$target" ]]; then
            log_warn "Skipping missing target directory: $target"
            continue
        fi
        find_target="$target"
        if [[ "$find_target" == -* ]]; then
            find_target="./$find_target"
        fi
        find "$find_target" -mindepth 1 -type d -empty -print0 >> "$paths_file"
    done
    while IFS= read -r -d '' path; do
        if path_is_protected "$path"; then
            continue
        fi
        printf -v escaped_path '%q' "$path"
        if [[ "$format" == json ]]; then
            if [[ "$json_first" == false ]]; then
                printf ',\n'
            fi
            json_first=false
            json_path="$(json_quote "$path")"
            printf '{"path":%s}' "$json_path"
        else
            if [[ "$format" == table ]]; then
                printf '%s\n' "$(terminal_path_cell "$escaped_path" 80)"
            else
                printf '%s\n' "$escaped_path"
            fi
        fi
        if [[ -n "$snapshot_file" ]]; then
            printf '%s\n' "$escaped_path" >&3
        fi
    done < "$paths_file"
    if [[ "$format" == json ]]; then
        printf '\n]\n'
    fi
    if [[ -n "$snapshot_file" ]]; then
        exec 3>&-
    fi
)
