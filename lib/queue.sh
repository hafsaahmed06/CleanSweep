#!/usr/bin/env bash

if ! declare -F guard_cleanup_path >/dev/null 2>&1; then
    # shellcheck source=lib/guards.sh
    source "$CLEAN_SWEEP_ROOT/lib/guards.sh"
fi

QUEUE_HEADER=$'ID\tACTION\tSIZE_BYTES\tREASON\tCANONICAL_PATH\tSHA256_OR_DASH'

_queue_reject_configured_target_root() {
    local path="$1" target canonical_target
    for target in "${TARGET_PATHS[@]}"; do
        if ! IFS= read -r -d '' canonical_target < <(realpath -m -z -- "$target"); then
            log_error "Unable to resolve configured target path: $target"
            return 1
        fi
        if [[ "$path" == "$canonical_target" ]]; then
            _cleanup_reject 2 "Configured target root cannot be queued for removal" "$path" || true
            return 2
        fi
    done
    return 0
}

_queue_encode_path() {
    local value="$1" output="" char code index
    local LC_ALL=C
    for (( index=0; index<${#value}; index+=1 )); do
        char="${value:index:1}"
        printf -v code '%d' "'$char"
        if (( code < 32 || code == 37 || code == 127 )); then
            printf -v char '%%%02X' "$code"
        fi
        output+="$char"
    done
    printf '%s' "$output"
}

_queue_decode_path() {
    local value="$1" output="" char hex index
    local LC_ALL=C
    for (( index=0; index<${#value}; index+=1 )); do
        char="${value:index:1}"
        if [[ "$char" == "%" ]]; then
            (( index + 2 < ${#value} )) || return 2
            hex="${value:index+1:2}"
            [[ "$hex" =~ ^[[:xdigit:]]{2}$ ]] || return 2
            printf -v char '%b' "\\x$hex"
            index=$((index + 2))
        fi
        output+="$char"
    done
    QUEUE_DECODED_PATH="$output"
}

_queue_decode_scan_path() {
    local value="$1" output="" char escaped next hex octal index start number
    local LC_ALL=C
    local length=${#value}

    if [[ "${value:0:2}" == "\$'" ]]; then
        index=2
        while (( index < length )); do
            char="${value:index:1}"
            ((index += 1))
            if [[ "$char" == "'" ]]; then
                (( index == length )) || return 2
                QUEUE_DECODED_PATH="$output"
                return 0
            fi
            if [[ "$char" != "\\" ]]; then
                output+="$char"
                continue
            fi
            (( index < length )) || return 2
            escaped="${value:index:1}"
            ((index += 1))
            case "$escaped" in
                a) char=$'\a' ;;
                b) char=$'\b' ;;
                e|E) char=$'\033' ;;
                f) char=$'\f' ;;
                n) char=$'\n' ;;
                r) char=$'\r' ;;
                t) char=$'\t' ;;
                v) char=$'\v' ;;
                \\|\'|\"|\?) char="$escaped" ;;
                x)
                    start="$index"
                    hex=""
                    while (( index < length && index - start < 2 )); do
                        next="${value:index:1}"
                        [[ "$next" =~ ^[[:xdigit:]]$ ]] || break
                        hex+="$next"
                        ((index += 1))
                    done
                    [[ -n "$hex" ]] || return 2
                    printf -v char '%b' "\\x$hex"
                    ;;
                0|1|2|3|4|5|6|7)
                    octal="$escaped"
                    while (( index < length && ${#octal} < 3 )); do
                        next="${value:index:1}"
                        [[ "$next" =~ ^[0-7]$ ]] || break
                        octal+="$next"
                        ((index += 1))
                    done
                    printf -v char '%b' "\\0$octal"
                    ;;
                c)
                    (( index < length )) || return 2
                    next="${value:index:1}"
                    ((index += 1))
                    printf -v number '%d' "'$next"
                    printf -v char '%b' "\\x$(printf '%02x' "$((number % 32))")"
                    ;;
                *)
                    return 2
                    ;;
            esac
            output+="$char"
        done
        return 2
    fi

    for (( index=0; index<length; index+=1 )); do
        char="${value:index:1}"
        if [[ "$char" == "\\" ]]; then
            (( index + 1 < length )) || return 2
            ((index += 1))
            char="${value:index:1}"
        fi
        output+="$char"
    done
    QUEUE_DECODED_PATH="$output"
}

_queue_parse_line() {
    local line="$1" extra=""
    IFS=$'\t' read -r QUEUE_ID QUEUE_ACTION QUEUE_SIZE QUEUE_REASON \
        QUEUE_PATH_FIELD QUEUE_HASH extra <<< "$line"
    [[ -z "$extra" && -n "$QUEUE_ID" && -n "$QUEUE_ACTION" &&
        -n "$QUEUE_SIZE" && -n "$QUEUE_REASON" && -n "$QUEUE_PATH_FIELD" &&
        -n "$QUEUE_HASH" ]]
}

_queue_initialize() {
    ensure_runtime_dirs
    if [[ ! -e "$QUEUE_FILE" ]]; then
        printf '%s\n' "$QUEUE_HEADER" > "$QUEUE_FILE" || {
            log_error "Unable to initialize cleanup queue: $QUEUE_FILE"
            return 1
        }
    fi
    local header
    IFS= read -r header < "$QUEUE_FILE" || header=""
    if [[ "$header" != "$QUEUE_HEADER" ]]; then
        log_error "Cleanup queue has an invalid or unsupported header: $QUEUE_FILE"
        return 1
    fi
}

_queue_validate_record() {
    local id="$1" action="$2" size="$3" reason="$4" encoded_path="$5" hash="$6"
    local verify_hash="${7:-true}" guard_status child actual_size actual_hash

    if [[ ! "$id" =~ ^[0-9]+$ || "$id" =~ ^0+$ ||
        ! "$size" =~ ^[0-9]+$ ||
        ! "$reason" =~ ^[a-z][a-z0-9,_-]*$ ||
        ( "$action" != "delete_file" && "$action" != "rmdir" ) ||
        ( "$hash" != "-" && ! "$hash" =~ ^[[:xdigit:]]{64}$ ) ]]; then
        _cleanup_reject 2 "Malformed cleanup queue record" "$id" || true
        return 2
    fi
    if ! _queue_decode_path "$encoded_path"; then
        _cleanup_reject 2 "Malformed encoded path in cleanup queue" "$encoded_path" || true
        return 2
    fi
    QUEUE_VALID_PATH="$QUEUE_DECODED_PATH"
    if guard_cleanup_path "$QUEUE_VALID_PATH"; then
        :
    else
        guard_status=$?
        return "$guard_status"
    fi
    if [[ "$CLEANUP_CANONICAL_PATH" != "$QUEUE_VALID_PATH" ]]; then
        _cleanup_reject 2 "Queued path is no longer canonical" "$QUEUE_VALID_PATH" || true
        return 2
    fi
    if [[ -L "$QUEUE_VALID_PATH" ]]; then
        _cleanup_reject 2 "Symbolic links are not eligible for cleanup" "$QUEUE_VALID_PATH" || true
        return 2
    fi
    if [[ "$action" == "delete_file" ]]; then
        if [[ ! -f "$QUEUE_VALID_PATH" ]]; then
            _cleanup_reject 2 "Queued file is missing or is not a regular file" "$QUEUE_VALID_PATH" || true
            return 2
        fi
        if ! actual_size="$(stat -c '%s' -- "$QUEUE_VALID_PATH" 2>/dev/null)"; then
            _cleanup_reject 2 "Unable to verify queued file size" "$QUEUE_VALID_PATH" || true
            return 2
        fi
        if [[ "$actual_size" != "$size" ]]; then
            _cleanup_reject 2 "Queued file size changed since it was added" "$QUEUE_VALID_PATH" || true
            return 2
        fi
        if [[ "$hash" != "-" && "$verify_hash" == true ]]; then
            if ! command -v sha256sum >/dev/null 2>&1; then
                _cleanup_reject 2 "Unable to verify queued file hash (sha256sum unavailable)" \
                    "$QUEUE_VALID_PATH" || true
                return 2
            fi
            if ! actual_hash="$(sha256sum < "$QUEUE_VALID_PATH" 2>/dev/null)"; then
                _cleanup_reject 2 "Unable to verify queued file hash" "$QUEUE_VALID_PATH" || true
                return 2
            fi
            actual_hash="${actual_hash%% *}"
            if [[ "$actual_hash" != "$hash" ]]; then
                _cleanup_reject 2 "Queued file content changed since it was added" "$QUEUE_VALID_PATH" || true
                return 2
            fi
        fi
    else
        _queue_reject_configured_target_root "$QUEUE_VALID_PATH" || return $?
        if [[ "$size" != 0 ]]; then
            _cleanup_reject 2 "Queued directory size metadata is invalid" "$QUEUE_VALID_PATH" || true
            return 2
        fi
        if [[ ! -d "$QUEUE_VALID_PATH" ]]; then
            _cleanup_reject 2 "Queued directory is missing" "$QUEUE_VALID_PATH" || true
            return 2
        fi
        child="$(find "$QUEUE_VALID_PATH" -mindepth 1 -printf x -quit 2>/dev/null)" || {
            _cleanup_reject 2 "Unable to verify queued directory is empty" "$QUEUE_VALID_PATH" || true
            return 2
        }
        if [[ -n "$child" ]]; then
            _cleanup_reject 2 "Queued directory is no longer empty" "$QUEUE_VALID_PATH" || true
            return 2
        fi
    fi
}

_queue_next_id() {
    local line max_id=0 id
    while IFS= read -r line; do
        [[ "$line" == "$QUEUE_HEADER" ]] && continue
        [[ -n "$line" ]] || continue
        if ! _queue_parse_line "$line"; then
            log_error "Malformed record encountered while reading cleanup queue"
            return 1
        fi
        id="$QUEUE_ID"
        [[ "$id" =~ ^[0-9]+$ ]] || {
            log_error "Invalid cleanup queue ID: $id"
            return 1
        }
        id="$(_normalize_decimal "$id")"
        if (( id > max_id )); then
            max_id="$id"
        fi
    done < "$QUEUE_FILE"
    (( max_id < 9223372036854775807 )) || {
        log_error "Cleanup queue ID limit has been reached"
        return 1
    }
    QUEUE_NEXT_ID=$((max_id + 1))
}

_queue_find_path() {
    local wanted="$1" line
    while IFS= read -r line; do
        [[ "$line" == "$QUEUE_HEADER" ]] && continue
        [[ -n "$line" ]] || continue
        if ! _queue_parse_line "$line"; then
            log_error "Malformed record encountered while reading cleanup queue"
            return 2
        fi
        if [[ "$QUEUE_PATH_FIELD" == "$wanted" ]]; then
            return 0
        fi
    done < "$QUEUE_FILE"
    return 1
}

queue_add_candidate() {
    local path="$1" action="$2" reason="$3" expected_size="${4-}"
    local canonical size hash="-" encoded_path existing_status

    if [[ -L "$path" ]]; then
        _cleanup_reject 2 "Symbolic links are not eligible for the cleanup queue" "$path" || true
        return 2
    fi
    local guard_status
    if guard_cleanup_path "$path"; then
        :
    else
        guard_status=$?
        return "$guard_status"
    fi
    canonical="$CLEANUP_CANONICAL_PATH"
    case "$action" in
        delete_file)
            if [[ ! -f "$canonical" ]]; then
                _cleanup_reject 2 "Queue entries must be existing regular files" "$canonical" || true
                return 2
            fi
            size="$(stat -c '%s' -- "$canonical")" || {
                log_error "Unable to read file size: $canonical"
                return 1
            }
            if [[ -n "$expected_size" && "$size" != "$expected_size" ]]; then
                log_warn "Skipping file whose size changed since the scan: $canonical"
                return 1
            fi
            if command -v sha256sum >/dev/null 2>&1; then
                hash="$(sha256sum < "$canonical")" || {
                    log_error "Unable to hash queued file: $canonical"
                    return 1
                }
                hash="${hash%% *}"
            fi
            ;;
        rmdir)
            _queue_reject_configured_target_root "$canonical" || return $?
            if [[ ! -d "$canonical" ]]; then
                _cleanup_reject 2 "Queue entries must be existing directories" "$canonical" || true
                return 2
            fi
            if [[ -n "$(find "$canonical" -mindepth 1 -printf x -quit)" ]]; then
                _cleanup_reject 2 "Only empty directories may be queued for removal" "$canonical" || true
                return 2
            fi
            size=0
            ;;
        *)
            log_error "Unsupported cleanup queue action: $action"
            return 2
            ;;
    esac

    _queue_initialize || return 1
    encoded_path="$(_queue_encode_path "$canonical")"
    if _queue_find_path "$encoded_path"; then
        log_info "Already queued: $canonical"
        return 0
    else
        existing_status=$?
        (( existing_status == 1 )) || return "$existing_status"
    fi

    _queue_next_id || return 1
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$QUEUE_NEXT_ID" "$action" "$size" \
        "$reason" "$encoded_path" "$hash" >> "$QUEUE_FILE" || {
        log_error "Unable to append to cleanup queue: $QUEUE_FILE"
        return 1
    }
    AUDIT_COUNT=$(( ${AUDIT_COUNT:-0} + 1 ))
    printf -v canonical '%q' "$canonical"
    log_info "Added queue item $QUEUE_NEXT_ID: $canonical"
}

queue_list() {
    local line first=true status=0
    if [[ ! -f "$QUEUE_FILE" ]]; then
        printf '%s\n' "$QUEUE_HEADER"
        return 0
    fi
    _queue_initialize || return 1
    printf '%s\n' "$QUEUE_HEADER"
    while IFS= read -r line; do
        [[ "$line" == "$QUEUE_HEADER" ]] && continue
        [[ -n "$line" ]] || continue
        if ! _queue_parse_line "$line"; then
            log_error "Malformed cleanup queue record"
            status=1
            continue
        fi
        if ! _queue_validate_record "$QUEUE_ID" "$QUEUE_ACTION" "$QUEUE_SIZE" \
            "$QUEUE_REASON" "$QUEUE_PATH_FIELD" "$QUEUE_HASH"; then
            status=1
            continue
        fi
        printf -v line '%q' "$QUEUE_VALID_PATH"
        printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$QUEUE_ID" "$QUEUE_ACTION" \
            "$QUEUE_SIZE" "$QUEUE_REASON" "$line" "$QUEUE_HASH"
        first=false
    done < "$QUEUE_FILE"
    [[ "$first" == false ]] || log_info "Queue is empty" >&2
    return "$status"
}

_queue_add_from_dupes() {
    local minimum_size="$1" output_file line first=true
    local type set_id algorithm digest size files reclaimable role canonical escaped_path extra
    local status=0
    output_file="$(mktemp)" || {
        log_error "Unable to create temporary duplicate scan output"
        return 1
    }
    if (( ${#cli_exclude_regexes[@]} > 0 )); then
        report_duplicates "$minimum_size" tsv "${cli_exclude_regexes[@]}" > "$output_file" || {
            rm -f -- "$output_file"
            return 1
        }
    else
        report_duplicates "$minimum_size" tsv > "$output_file" || {
            rm -f -- "$output_file"
            return 1
        }
    fi
    while IFS= read -r line; do
        if [[ "$first" == true ]]; then
            first=false
            continue
        fi
        IFS=$'\t' read -r type set_id algorithm digest size files reclaimable role \
            canonical escaped_path extra <<< "$line"
        [[ "$type" == file && "$role" == DUPLICATE ]] || continue
        if ! _queue_decode_scan_path "$escaped_path"; then
            log_error "Unable to decode duplicate scan path"
            status=1
            continue
        fi
        if ! queue_add_candidate "$QUEUE_DECODED_PATH" delete_file dupe "$size"; then
            status=1
        fi
    done < "$output_file"
    rm -f -- "$output_file"
    return "$status"
}

queue_add_from_scan() {
    local requested_type="${1:-all}" minimum_size="${2:-1}"
    local line header="" size modified reasons escaped_path extra path
    local action reason matched status=0

    case "$requested_type" in
        all|large|temp|old|empty|dupe) ;;
        *)
            log_error "Queue type must be large, temp, old, empty, or dupe: $requested_type"
            return 2
            ;;
    esac
    if [[ "$requested_type" == dupe ]]; then
        _queue_add_from_dupes "$minimum_size"
        return $?
    fi
    if [[ ! -f "$STATE_DIR/last_scan.tsv" ]]; then
        log_error "No scan snapshot found; run 'scan' before 'queue add --from-scan'"
        return 1
    fi

    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" || "$line" == \#* ]] && continue
        if [[ -z "$header" ]]; then
            header="$line"
            continue
        fi
        case "$header" in
            $'SIZE_BYTES\tMODIFIED_EPOCH\tREASONS\tPATH')
                IFS=$'\t' read -r size modified reasons escaped_path extra <<< "$line"
                [[ -z "$extra" && -n "$size" && -n "$reasons" && -n "$escaped_path" ]] || {
                    log_error "Malformed file record in scan snapshot"
                    status=1
                    continue
                }
                matched=true
                case "$requested_type" in
                    all) ;;
                    *)
                        case ",$reasons," in
                            *",$requested_type,"*) ;;
                            *) matched=false ;;
                        esac
                        ;;
                esac
                [[ "$matched" == true ]] || continue
                if ! _queue_decode_scan_path "$escaped_path"; then
                    log_error "Unable to decode path in scan snapshot"
                    status=1
                    continue
                fi
                if ! queue_add_candidate "$QUEUE_DECODED_PATH" delete_file "$reasons" "$size"; then
                    status=1
                fi
                ;;
            PATH)
                [[ "$requested_type" == all || "$requested_type" == empty ]] || continue
                if [[ "$requested_type" == all || "$requested_type" == empty ]]; then
                    if ! _queue_decode_scan_path "$line"; then
                        log_error "Unable to decode path in empty-directory snapshot"
                        status=1
                        continue
                    fi
                    if ! queue_add_candidate "$QUEUE_DECODED_PATH" rmdir empty 0; then
                        status=1
                    fi
                fi
                ;;
            *)
                log_error "Latest scan snapshot is not a supported candidate scan"
                return 2
                ;;
        esac
    done < "$STATE_DIR/last_scan.tsv"
    [[ -n "$header" ]] || {
        log_error "Scan snapshot is empty or missing its header"
        return 1
    }
    return "$status"
}

_queue_remove_id() {
    local wanted="$1" line temp_file found=false local_normalized_id
    [[ "$wanted" =~ ^[0-9]+$ ]] || {
        log_error "Queue ID must be a positive integer: $wanted"
        return 2
    }
    wanted="$(_normalize_decimal "$wanted")"
    [[ "$wanted" != "0" ]] || {
        log_error "Queue ID must be a positive integer: $wanted"
        return 2
    }
    _queue_initialize || return 1
    temp_file="$(mktemp "$QUEUE_DIR/.pending.XXXXXX")" || {
        log_error "Unable to create a temporary queue file"
        return 1
    }
    printf '%s\n' "$QUEUE_HEADER" > "$temp_file"
    while IFS= read -r line; do
        [[ "$line" == "$QUEUE_HEADER" ]] && continue
        [[ -n "$line" ]] || continue
        if ! _queue_parse_line "$line"; then
            rm -f -- "$temp_file"
            log_error "Malformed cleanup queue record"
            return 1
        fi
        local_normalized_id="$(_normalize_decimal "$QUEUE_ID")"
        if [[ "$local_normalized_id" == "$wanted" ]]; then
            found=true
            continue
        fi
        printf '%s\n' "$line" >> "$temp_file"
    done < "$QUEUE_FILE"
    if [[ "$found" != true ]]; then
        rm -f -- "$temp_file"
        log_error "Queue item not found: $wanted"
        return 1
    fi
    mv -f -- "$temp_file" "$QUEUE_FILE" || {
        rm -f -- "$temp_file"
        log_error "Unable to update cleanup queue"
        return 1
    }
    AUDIT_COUNT=$(( ${AUDIT_COUNT:-0} + 1 ))
    log_info "Removed queue item $wanted"
}

_queue_clear() {
    local confirmed="${1:-false}" line count=0 answer temp_file
    if [[ ! -f "$QUEUE_FILE" ]]; then
        log_info "Queue is already empty"
        return 0
    fi
    _queue_initialize || return 1
    while IFS= read -r line; do
        [[ "$line" == "$QUEUE_HEADER" || -z "$line" ]] && continue
        ((count += 1))
    done < "$QUEUE_FILE"
    if (( count == 0 )); then
        log_info "Queue is already empty"
        return 0
    fi
    if [[ "$confirmed" != true ]]; then
        if [[ ! -r /dev/tty ]]; then
            log_error "Queue clear requires an interactive confirmation or --yes"
            return 2
        fi
        printf 'Clear %s queued item(s)? [y/N] ' "$count" > /dev/tty
        if ! IFS= read -r answer < /dev/tty; then
            log_error "Unable to read confirmation; use --yes for explicit non-interactive approval"
            return 2
        fi
        case "$answer" in
            y|Y|yes|YES) ;;
            *) log_info "Queue clear cancelled"; return 0 ;;
        esac
    fi
    temp_file="$(mktemp "$QUEUE_DIR/.pending.XXXXXX")" || {
        log_error "Unable to create a temporary queue file"
        return 1
    }
    printf '%s\n' "$QUEUE_HEADER" > "$temp_file" || {
        rm -f -- "$temp_file"
        log_error "Unable to clear cleanup queue"
        return 1
    }
    mv -f -- "$temp_file" "$QUEUE_FILE" || {
        rm -f -- "$temp_file"
        log_error "Unable to update cleanup queue"
        return 1
    }
    AUDIT_COUNT="$count"
    log_info "Cleared $count queued item(s)"
}

queue_command() {
    local action="${1:-list}" type=all from_scan=false confirmed=false arg
    local -a remaining=()
    if (( $# > 0 )); then
        shift
    fi
    case "$action" in
        add)
            while (( $# > 0 )); do
                arg="$1"
                shift
                case "$arg" in
                    --from-scan) from_scan=true ;;
                    --type)
                        (( $# > 0 )) || {
                            log_error "--type requires a value"
                            return 2
                        }
                        type="$1"
                        shift
                        ;;
                    *) remaining+=("$arg") ;;
                esac
            done
            if [[ "$from_scan" == true ]]; then
                (( ${#remaining[@]} == 0 )) || {
                    log_error "queue add --from-scan does not accept a path"
                    return 2
                }
                queue_add_from_scan "$type" "${cli_large_size:-1}"
            else
                [[ "$type" == all && ${#remaining[@]} -eq 1 ]] || {
                    log_error "Usage: queue add <path> or queue add --from-scan [--type TYPE]"
                    return 2
                }
                queue_add_candidate "${remaining[0]}" delete_file manual
            fi
            ;;
        list)
            (( $# == 0 )) || {
                log_error "queue list does not accept extra arguments"
                return 2
            }
            queue_list
            ;;
        remove)
            (( $# == 1 )) || {
                log_error "Usage: queue remove <id>"
                return 2
            }
            _queue_remove_id "$1"
            ;;
        clear)
            while (( $# > 0 )); do
                case "$1" in
                    --yes) confirmed=true ;;
                    *)
                        log_error "Unknown queue clear option: $1"
                        return 2
                        ;;
                esac
                shift
            done
            _queue_clear "$confirmed"
            ;;
        *)
            if (( $# == 0 )); then
                queue_add_candidate "$action" delete_file manual
            else
                log_error "Usage: queue [add|list|remove|clear]"
                return 2
            fi
            ;;
    esac
}
