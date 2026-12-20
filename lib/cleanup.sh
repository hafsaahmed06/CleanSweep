#!/usr/bin/env bash

if ! declare -F guard_cleanup_path >/dev/null 2>&1; then
    # shellcheck source=lib/guards.sh
    source "$CLEAN_SWEEP_ROOT/lib/guards.sh"
fi

_cleanup_add_total() {
    local current="$1" addition="$2" current_limit
    if [[ ! "$current" =~ ^[0-9]+$ || ! "$addition" =~ ^[0-9]+$ ]]; then
        log_error "Cleanup byte total exceeds the supported integer range"
        return 1
    fi
    current="$(_normalize_decimal "$current")"
    addition="$(_normalize_decimal "$addition")"
    if _decimal_exceeds "$current" 9223372036854775807; then
        log_error "Cleanup byte total exceeds the supported integer range"
        return 1
    fi
    current_limit="$((9223372036854775807 - 10#$current))"
    if _decimal_exceeds "$addition" "$current_limit"; then
        log_error "Cleanup byte total exceeds the supported integer range"
        return 1
    fi
    CLEANUP_SUM=$((current + addition))
}

cleanup_preview() {
    local line category size path validation_status preview_status=0 queue_header
    local total=0 valid=0 unsafe=0 reclaimable=0 index preview_line
    local -a preview_lines=()
    local -A category_counts=() category_bytes=()

    printf '%s\n' 'Cleanup queue preview'
    if [[ ! -f "$QUEUE_FILE" ]]; then
        printf 'Total queued items: 0\nBreakdown by category: none\n'
        printf 'Total bytes to reclaim: 0\nPaths failing safety checks: 0\n'
        return 0
    fi
    if ! IFS= read -r queue_header < "$QUEUE_FILE" || [[ "$queue_header" != "$QUEUE_HEADER" ]]; then
        log_error "Cleanup queue has an invalid or unsupported header: $QUEUE_FILE"
        return 1
    fi

    while IFS= read -r line; do
        [[ "$line" == "$QUEUE_HEADER" || -z "$line" ]] && continue
        total=$((total + 1))
        if ! _queue_parse_line "$line"; then
            category=invalid
            category_counts["$category"]=$(( ${category_counts["$category"]:-0} + 1 ))
            preview_lines+=("INVALID malformed cleanup queue record")
            unsafe=$((unsafe + 1))
            preview_status=1
            continue
        fi

        category="$QUEUE_REASON"
        if [[ ! "$category" =~ ^[a-z][a-z0-9,_-]*$ ]]; then
            category=invalid
        fi
        size="$QUEUE_SIZE"
        if [[ ! "$size" =~ ^[0-9]+$ ]]; then
            size=0
            category=invalid
        fi
        category_counts["$category"]=$(( ${category_counts["$category"]:-0} + 1 ))
        if _cleanup_add_total "${category_bytes["$category"]:-0}" "$size"; then
            category_bytes["$category"]="$CLEANUP_SUM"
        else
            category_bytes["$category"]="${category_bytes["$category"]:-0}"
            preview_status=1
        fi

        path="$QUEUE_PATH_FIELD"
        if _queue_decode_path "$QUEUE_PATH_FIELD"; then
            path="$QUEUE_DECODED_PATH"
        fi
        if _queue_validate_record "$QUEUE_ID" "$QUEUE_ACTION" "$QUEUE_SIZE" \
            "$QUEUE_REASON" "$QUEUE_PATH_FIELD" "$QUEUE_HASH" false; then
            valid=$((valid + 1))
            if _cleanup_add_total "$reclaimable" "$QUEUE_SIZE"; then
                reclaimable="$CLEANUP_SUM"
            else
                preview_status=1
            fi
            printf -v path '%q' "$QUEUE_VALID_PATH"
            printf -v preview_line 'READY #%s %-10.10s %s B %.12s' \
                "$QUEUE_ID" "$QUEUE_ACTION" "$QUEUE_SIZE" "$QUEUE_REASON"
            preview_lines+=("$preview_line")
            preview_lines+=("  path=$(terminal_path_cell "$path" 73)")
        else
            validation_status=$?
            unsafe=$((unsafe + 1))
            preview_status=1
            printf -v path '%q' "$path"
            preview_lines+=("UNSAFE #$QUEUE_ID status=$validation_status")
            preview_lines+=("  path=$(terminal_path_cell "$path" 73)")
        fi
    done < "$QUEUE_FILE"

    printf 'Total queued items: %s\n' "$total"
    printf '%-20s %8s %16s\n' 'CATEGORY' 'ITEMS' 'QUEUED_BYTES'
    if (( ${#category_counts[@]} == 0 )); then
        printf '%s\n' 'none'
    else
        while IFS= read -r category; do
            printf '%-20s %8s %16s\n' "$(terminal_cell "$category" 20)" \
                "${category_counts["$category"]}" "${category_bytes["$category"]:-0}"
        done < <(printf '%s\n' "${!category_counts[@]}" | LC_ALL=C sort)
    fi
    printf 'Valid queued items: %s\n' "$valid"
    printf 'Total bytes to reclaim: %s\n' "$reclaimable"
    printf 'Paths failing safety checks: %s\n' "$unsafe"
    for (( index=0; index<${#preview_lines[@]}; index+=1 )); do
        printf '%s\n' "${preview_lines[$index]}"
    done
    if (( preview_status != 0 )); then
        return 1
    fi
    return 0
}

_cleanup_capture_snapshot() {
    local destination="$1" timestamp target output line filesystem total used available percent mountpoint
    local record size path encoded_name encoded_path temp_file status=0
    timestamp="$(date -u '+%Y-%m-%dT%H:%M:%SZ')" || {
        log_error "Unable to timestamp cleanup snapshot"
        return 1
    }
    temp_file="$(mktemp "$STATE_DIR/.cleanup-snapshot.XXXXXX")" || {
        log_error "Unable to create temporary cleanup snapshot"
        return 1
    }
    {
        printf '# CleanSweep disk snapshot\n'
        printf '# generated_at_utc\t%s\n' "$timestamp"
        printf 'TYPE\tNAME\tTOTAL_BYTES\tUSED_BYTES\tAVAILABLE_BYTES\tUSE_PERCENT\tPATH\n'
    } > "$temp_file" || {
        rm -f -- "$temp_file"
        log_error "Unable to write cleanup snapshot header"
        return 1
    }

    for target in "${TARGET_PATHS[@]}"; do
        if output="$(df -P -B1 -- "$target" 2>/dev/null)"; then
            line="${output##*$'\n'}"
            read -r filesystem total used available percent mountpoint <<< "$line"
            encoded_name="$(_queue_encode_path "$filesystem")"
            encoded_path="$(_queue_encode_path "$mountpoint")"
            printf 'filesystem\t%s\t%s\t%s\t%s\t%s\t%s\n' "$encoded_name" \
                "$total" "$used" "$available" "$percent" "$encoded_path" >> "$temp_file"
        else
            encoded_path="$(_queue_encode_path "$target")"
            printf 'filesystem_unavailable\t-\t-\t-\t-\t-\t%s\n' "$encoded_path" >> "$temp_file"
            log_warn "Unable to capture filesystem usage for target: $target"
            status=1
        fi

        if IFS= read -r -d '' record < <(du -s -B1 --null -- "$target" 2>/dev/null); then
            size="${record%%$'\t'*}"
            path="${record#*$'\t'}"
            encoded_path="$(_queue_encode_path "$path")"
            printf 'target_size\t-\t%s\t-\t-\t-\t%s\n' "$size" "$encoded_path" >> "$temp_file"
        else
            encoded_path="$(_queue_encode_path "$target")"
            printf 'target_size_unavailable\t-\t-\t-\t-\t-\t%s\n' "$encoded_path" >> "$temp_file"
            log_warn "Unable to capture target size: $target"
            status=1
        fi
    done

    if ! mv -f -- "$temp_file" "$destination"; then
        rm -f -- "$temp_file"
        log_error "Unable to save cleanup snapshot: $destination"
        return 1
    fi
    return "$status"
}

_cleanup_report_item() {
    local report="$1" id="$2" item_status="$3" action="$4" size="$5" reason="$6"
    local path="$7" detail="$8" encoded_path encoded_detail
    encoded_path="$(_queue_encode_path "$path")"
    encoded_detail="$(_queue_encode_path "$detail")"
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$id" "$item_status" "$action" \
        "$size" "$reason" "$encoded_path" "$encoded_detail" >> "$report" || {
        log_error "Unable to record cleanup result for item $id"
        return 1
    }
}

_cleanup_report_records() {
    local report="$1" item_status="$2" detail="$3" line path count=0
    while IFS= read -r line; do
        [[ "$line" == "$QUEUE_HEADER" || -z "$line" ]] && continue
        count=$((count + 1))
        if _queue_parse_line "$line"; then
            path="$QUEUE_PATH_FIELD"
            if _queue_decode_path "$QUEUE_PATH_FIELD"; then
                path="$QUEUE_DECODED_PATH"
            fi
            _cleanup_report_item "$report" "$QUEUE_ID" "$item_status" \
                "$QUEUE_ACTION" "$QUEUE_SIZE" "$QUEUE_REASON" "$path" "$detail" || return 1
        else
            _cleanup_report_item "$report" "-" failed - 0 invalid "$line" \
                "Malformed queue record" || return 1
        fi
    done < "$QUEUE_FILE"
    CLEANUP_REPORTED_COUNT="$count"
}

cleanup_execute() (
    local dry_run="${1:-false}" timestamp run_id before_snapshot after_snapshot report_path
    local report_tmp pending_tmp line path item_status detail validation_status
    local confirmation deleted=0 skipped=0 failed=0 preview_status=0 snapshot_status=0
    local queue_status=0

    ensure_runtime_dirs
    _queue_initialize || exit 1
    timestamp="$(date -u '+%Y%m%dT%H%M%SZ')" || {
        log_error "Unable to timestamp cleanup run"
        exit 1
    }
    run_id="$timestamp-$$-$RANDOM"
    before_snapshot="$STATE_DIR/cleanup-$run_id-before.tsv"
    after_snapshot="$STATE_DIR/cleanup-$run_id-after.tsv"
    report_path="$LOG_DIR/cleanup-$run_id.tsv"

    if _cleanup_capture_snapshot "$before_snapshot"; then
        :
    else
        log_error "Before-snapshot was incomplete; cleanup was not started"
        exit 1
    fi

    printf 'Before snapshot: %s\n' "$before_snapshot"
    if cleanup_preview; then
        preview_status=0
    else
        preview_status=$?
    fi

    report_tmp="$(mktemp "$LOG_DIR/.cleanup-report.XXXXXX")" || {
        log_error "Unable to create cleanup result report"
        exit 1
    }
    pending_tmp=""
    cleanup_temp_files() {
        [[ -z "$report_tmp" ]] || rm -f -- "$report_tmp"
        [[ -z "$pending_tmp" ]] || rm -f -- "$pending_tmp"
    }
    trap cleanup_temp_files EXIT
    {
        printf '# CleanSweep cleanup report\n'
        printf '# generated_at_utc\t%s\n' "$timestamp"
        printf '# dry_run\t%s\n' "$dry_run"
        printf '# before_snapshot\t%s\n' "$before_snapshot"
        printf '# after_snapshot\t%s\n' "$after_snapshot"
        printf 'ID\tSTATUS\tACTION\tSIZE_BYTES\tREASON\tCANONICAL_PATH\tDETAIL\n'
    } > "$report_tmp" || {
        log_error "Unable to initialize cleanup result report"
        exit 1
    }

    if [[ "$dry_run" != true ]]; then
        printf 'Type DELETE to execute the queued cleanup: '
        if ! IFS= read -r confirmation; then
            confirmation=""
        fi
        if [[ "$confirmation" != DELETE ]]; then
            log_warn "Confirmation was not exactly DELETE; no queued item was removed"
            _cleanup_report_records "$report_tmp" skipped "Confirmation token not accepted" || exit 1
            skipped="$CLEANUP_REPORTED_COUNT"
            queue_status=2
        fi
    fi

    if [[ "$queue_status" -eq 0 ]]; then
        if [[ "$dry_run" != true ]]; then
            _queue_initialize || exit 1
            pending_tmp="$(mktemp "$QUEUE_DIR/.pending.XXXXXX")" || {
                log_error "Unable to create temporary pending queue"
                exit 1
            }
            printf '%s\n' "$QUEUE_HEADER" > "$pending_tmp" || {
                log_error "Unable to initialize temporary pending queue"
                exit 1
            }
        fi

        while IFS= read -r line; do
            [[ "$line" == "$QUEUE_HEADER" || -z "$line" ]] && continue
            if ! _queue_parse_line "$line"; then
                item_status=failed
                detail="Malformed queue record"
                failed=$((failed + 1))
                _cleanup_report_item "$report_tmp" "-" "$item_status" - 0 invalid "$line" "$detail" || exit 1
                if [[ "$dry_run" != true ]]; then
                    printf '%s\n' "$line" >> "$pending_tmp" || exit 1
                fi
                continue
            fi

            path="$QUEUE_PATH_FIELD"
            if _queue_decode_path "$QUEUE_PATH_FIELD"; then
                path="$QUEUE_DECODED_PATH"
            fi
            if _queue_validate_record "$QUEUE_ID" "$QUEUE_ACTION" "$QUEUE_SIZE" \
                "$QUEUE_REASON" "$QUEUE_PATH_FIELD" "$QUEUE_HASH"; then
                if [[ "$dry_run" == true ]]; then
                    item_status=skipped
                    detail="Dry run; no removal performed"
                    skipped=$((skipped + 1))
                else
                    case "$QUEUE_ACTION" in
                        delete_file)
                            if rm -- "$QUEUE_VALID_PATH"; then
                                item_status=deleted
                                detail="File removed"
                                deleted=$((deleted + 1))
                            else
                                item_status=failed
                                detail="File removal command failed"
                                failed=$((failed + 1))
                            fi
                            ;;
                        rmdir)
                            if rmdir -- "$QUEUE_VALID_PATH"; then
                                item_status=deleted
                                detail="Empty directory removed"
                                deleted=$((deleted + 1))
                            else
                                item_status=failed
                                detail="Directory removal command failed"
                                failed=$((failed + 1))
                            fi
                            ;;
                    esac
                fi
                path="$QUEUE_VALID_PATH"
            else
                validation_status=$?
                item_status=skipped
                detail="Safety or freshness validation failed (status $validation_status)"
                skipped=$((skipped + 1))
            fi

            _cleanup_report_item "$report_tmp" "$QUEUE_ID" "$item_status" \
                "$QUEUE_ACTION" "$QUEUE_SIZE" "$QUEUE_REASON" "$path" "$detail" || exit 1
            printf 'Item %s: %s (%s)\n' "$QUEUE_ID" "$item_status" \
                "$(terminal_path_cell "$(printf '%q' "$path")" 44)"
            if [[ "$dry_run" != true && "$item_status" != deleted ]]; then
                printf '%s\n' "$line" >> "$pending_tmp" || {
                    log_error "Unable to retain unfinished queue item $QUEUE_ID"
                    exit 1
                }
            fi
        done < "$QUEUE_FILE"
    fi

    if _cleanup_capture_snapshot "$after_snapshot"; then
        :
    else
        snapshot_status=1
    fi

    if [[ "$dry_run" != true && "$queue_status" -eq 0 ]]; then
        if mv -f -- "$pending_tmp" "$QUEUE_FILE"; then
            pending_tmp=""
        else
            log_error "Unable to update pending queue after cleanup"
            exit 1
        fi
    fi
    if ! mv -f -- "$report_tmp" "$report_path"; then
        log_error "Unable to save cleanup result report: $report_path"
        exit 1
    fi
    report_tmp=""

    printf 'After snapshot: %s\n' "$after_snapshot"
    printf 'Cleanup results: deleted=%s\n  skipped=%s\n  failed=%s\n' \
        "$deleted" "$skipped" "$failed"
    printf 'Per-item report: %s\n' "$report_path"
    if [[ "$dry_run" == true ]]; then
        log_info "Dry run complete; queued items were not removed"
    elif [[ "$queue_status" -ne 0 ]]; then
        log_warn "Cleanup was cancelled; queued items were not removed"
    fi

    if (( snapshot_status != 0 )); then
        exit 1
    fi
    if (( failed > 0 || (preview_status != 0 && queue_status == 0) )); then
        exit 1
    fi
    if (( queue_status != 0 )); then
        exit "$queue_status"
    fi
    if [[ "$dry_run" != true ]] && (( skipped > 0 )); then
        exit 1
    fi
)
