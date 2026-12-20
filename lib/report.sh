#!/usr/bin/env bash

AUDIT_HEADER=$'TIMESTAMP_UTC\tUSER\tSUBCOMMAND\tTARGET\tCOUNTS\tBYTES_RECLAIMED\tEXIT_CODE'

report_audit_append() {
    local subcommand="$1" target="$2" counts="$3" bytes="$4" exit_code="$5"
    local timestamp user audit_file header encoded_user encoded_command encoded_target

    ensure_runtime_dirs
    audit_file="$LOG_DIR/audit.log"
    if [[ ! -e "$audit_file" ]]; then
        printf '%s\n' "$AUDIT_HEADER" > "$audit_file" || {
            log_error "Unable to initialize audit log: $audit_file"
            return 1
        }
    fi
    IFS= read -r header < "$audit_file" || header=""
    if [[ "$header" != "$AUDIT_HEADER" ]]; then
        log_error "Audit log has an invalid or unsupported header: $audit_file"
        return 1
    fi
    timestamp="$(date -u '+%Y-%m-%dT%H:%M:%SZ')" || {
        log_error "Unable to timestamp audit record"
        return 1
    }
    user="$(id -un)" || {
        log_error "Unable to determine current user for audit record"
        return 1
    }
    encoded_user="$(_queue_encode_path "$user")"
    encoded_command="$(_queue_encode_path "$subcommand")"
    encoded_target="$(_queue_encode_path "$target")"
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$timestamp" "$encoded_user" \
        "$encoded_command" "$encoded_target" "$counts" "$bytes" "$exit_code" \
        >> "$audit_file" || {
        log_error "Unable to append audit record: $audit_file"
        return 1
    }
}

report_count_last_scan() {
    local file="$1" line header_seen=false count=0
    [[ -f "$file" ]] || {
        AUDIT_COUNT=0
        return 0
    }
    while IFS= read -r line; do
        [[ -z "$line" || "$line" == \#* ]] && continue
        if [[ "$header_seen" == false ]]; then
            header_seen=true
            continue
        fi
        count=$((count + 1))
    done < "$file"
    AUDIT_COUNT="$count"
}

report_cleanup_audit_metrics() {
    local log_dir="$1" pid="$2" candidate latest="" line id status action size reason path detail extra
    local count=0 bytes=0
    for candidate in "$log_dir"/cleanup-*-"$pid"-*.tsv; do
        [[ -f "$candidate" ]] || continue
        if [[ -z "$latest" || "$candidate" -nt "$latest" ]]; then
            latest="$candidate"
        fi
    done
    if [[ -z "$latest" ]]; then
        AUDIT_COUNT=0
        AUDIT_BYTES_RECLAIMED=0
        return 0
    fi
    while IFS= read -r line; do
        [[ -z "$line" || "$line" == \#* || "$line" == ID$'\t'STATUS* ]] && continue
        IFS=$'\t' read -r id status action size reason path detail extra <<< "$line"
        count=$((count + 1))
        if [[ "$status" == deleted && "$size" =~ ^[0-9]+$ ]]; then
            if _cleanup_add_total "$bytes" "$size"; then
                bytes="$CLEANUP_SUM"
            else
                return 1
            fi
        fi
    done < "$latest"
    AUDIT_COUNT="$count"
    AUDIT_BYTES_RECLAIMED="$bytes"
}

report_audit_complete() {
    local exit_code="$1" target index
    AUDIT_COUNT="${AUDIT_COUNT:-0}"
    AUDIT_BYTES_RECLAIMED=0

    case "${AUDIT_KIND:-}" in
        scan)
            if (( exit_code == 0 )); then
                report_count_last_scan "$STATE_DIR/last_scan.tsv" || return 1
            else
                AUDIT_COUNT=0
            fi
            ;;
        dupes)
            if (( exit_code == 0 )) && [[ -n "${DUPLICATE_AUDIT_RESULT_FILE:-}" &&
                -f "$DUPLICATE_AUDIT_RESULT_FILE" ]]; then
                IFS= read -r AUDIT_COUNT < "$DUPLICATE_AUDIT_RESULT_FILE" || AUDIT_COUNT=0
            else
                AUDIT_COUNT=0
            fi
            ;;
        clean)
            report_cleanup_audit_metrics "$LOG_DIR" "$$" || return 1
            ;;
    esac

    if (( ${#TARGET_PATHS[@]} == 1 )); then
        target="${TARGET_PATHS[0]}"
    else
        target="["
        for (( index=0; index<${#TARGET_PATHS[@]}; index+=1 )); do
            (( index == 0 )) || target+=","
            target+="$(json_quote "${TARGET_PATHS[$index]}")"
        done
        target+="]"
    fi
    report_audit_append "$AUDIT_SUBCOMMAND" "$target" "$AUDIT_COUNT" \
        "$AUDIT_BYTES_RECLAIMED" "$exit_code"
}

report_audit_exit() {
    local exit_code="$?" audit_status=0
    trap - EXIT
    if [[ -n "${AUDIT_SUBCOMMAND:-}" ]]; then
        if report_audit_complete "$exit_code"; then
            :
        else
            audit_status=$?
            log_error "Audit record could not be written"
        fi
    fi
    if [[ -n "${DUPLICATE_AUDIT_RESULT_FILE:-}" ]]; then
        rm -f -- "$DUPLICATE_AUDIT_RESULT_FILE" || log_warn "Unable to remove temporary duplicate audit count"
    fi
    if (( exit_code == 0 && audit_status != 0 )); then
        exit_code=1
    fi
    exit "$exit_code"
}

show_history() {
    local limit="${1:-20}" header
    validate_positive_integer "$limit" || {
        log_error "History limit must be a positive integer"
        return 2
    }
    limit="$(_normalize_decimal "$limit")"
    if [[ ! -f "$LOG_DIR/audit.log" ]]; then
        log_info "No audit history found"
        return 0
    fi
    IFS= read -r header < "$LOG_DIR/audit.log" || header=""
    if [[ "$header" != "$AUDIT_HEADER" ]]; then
        log_error "Audit log has an invalid or unsupported header: $LOG_DIR/audit.log"
        return 1
    fi
    printf '%s\n' "$AUDIT_HEADER"
    tail -n +2 -- "$LOG_DIR/audit.log" | tail -n "$limit"
}

_report_snapshot_rows() {
    local file="$1" line type name total used available percent path extra
    while IFS= read -r line; do
        [[ -z "$line" || "$line" == \#* || "$line" == TYPE$'\t'NAME* ]] && continue
        IFS=$'\t' read -r type name total used available percent path extra <<< "$line"
        case "$type" in
            target_size)
                printf 'target\t%s\t%s\n' "$path" "$total"
                ;;
            filesystem)
                printf 'filesystem\t%s\t%s\t%s\t%s\n' "$path" "$used" "$available" "$name"
                ;;
        esac
    done < "$file"
}

_report_markdown_escape() {
    local value="$1"
    value="${value//$'\r'/\\r}"
    value="${value//$'\n'/\\n}"
    value="${value//\\/\\\\}"
    value="${value//|/\\|}"
    value="${value//\`/\\\`}"
    printf '%s' "$value"
}

_report_display_path() {
    local value
    if _queue_decode_path "$1"; then
        value="$QUEUE_DECODED_PATH"
    else
        value="$1"
    fi
    if [[ "$2" == md ]]; then
        _report_markdown_escape "$value"
    else
        printf '%q' "$value"
    fi
}

_report_delta() {
    local before="$1" after="$2"
    if [[ ! "$before" =~ ^[0-9]+$ || ! "$after" =~ ^[0-9]+$ ]]; then
        printf '%s' '-'
        return 0
    fi
    before="$(_normalize_decimal "$before")"
    after="$(_normalize_decimal "$after")"
    if (( before >= after )); then
        printf '%s' "$((before - after))"
    else
        printf -- '-%s' "$((after - before))"
    fi
}

write_cleanup_report() (
    local format="${1:-md}" candidate latest="" line before_snapshot="" after_snapshot=""
    local dry_run="false" timestamp output_file temp_file top_file
    local type key a b c id status action size reason path detail extra display_path before after delta
    local count=0 skipped=0 failed=0 top_count=0 reclaimed_total=0
    local -A before_targets=() after_targets=() before_fs_used=() after_fs_used=()
    local -A before_fs_available=() after_fs_available=() before_fs_name=() after_fs_name=()
    local -A seen=()
    local -a keys=()

    case "$format" in
        md|txt) ;;
        *)
            log_error "Report format must be md or txt: $format"
            exit 2
            ;;
    esac
    ensure_runtime_dirs
    for candidate in "$LOG_DIR"/cleanup-*.tsv; do
        [[ -f "$candidate" ]] || continue
        if [[ -z "$latest" || "$candidate" -nt "$latest" ]]; then
            latest="$candidate"
        fi
    done
    if [[ -z "$latest" ]]; then
        log_error "No cleanup run is available to report; run clean first"
        exit 1
    fi

    while IFS= read -r line; do
        case "$line" in
            '# before_snapshot'$'\t'*) before_snapshot="${line#*$'\t'}" ;;
            '# after_snapshot'$'\t'*) after_snapshot="${line#*$'\t'}" ;;
            '# dry_run'$'\t'*) dry_run="${line#*$'\t'}" ;;
        esac
    done < "$latest"
    if [[ ! -f "$before_snapshot" || ! -f "$after_snapshot" ]]; then
        log_error "Cleanup run is missing its before/after storage snapshots: $latest"
        exit 1
    fi

    while IFS=$'\t' read -r type key a b c; do
        case "$type" in
            target) before_targets["$key"]="$a" ;;
            filesystem)
                before_fs_used["$key"]="$a"
                before_fs_available["$key"]="$b"
                before_fs_name["$key"]="$c"
                ;;
        esac
    done < <(_report_snapshot_rows "$before_snapshot")
    while IFS=$'\t' read -r type key a b c; do
        case "$type" in
            target) after_targets["$key"]="$a" ;;
            filesystem)
                after_fs_used["$key"]="$a"
                after_fs_available["$key"]="$b"
                after_fs_name["$key"]="$c"
                ;;
        esac
    done < <(_report_snapshot_rows "$after_snapshot")

    timestamp="$(date -u '+%Y%m%dT%H%M%SZ')" || {
        log_error "Unable to timestamp cleanup report"
        exit 1
    }
    output_file="$REPORT_DIR/cleansweep-$timestamp-$$-$RANDOM.$format"
    temp_file="$(mktemp "$REPORT_DIR/.cleanup-report.XXXXXX")" || {
        log_error "Unable to create report output"
        exit 1
    }
    top_file="$(mktemp "$REPORT_DIR/.top-reclaimed.XXXXXX")" || {
        rm -f -- "$temp_file"
        log_error "Unable to create top-reclaimed-item list"
        exit 1
    }
    cleanup_report_temps() {
        [[ -z "$temp_file" ]] || rm -f -- "$temp_file"
        [[ -z "$top_file" ]] || rm -f -- "$top_file"
    }
    trap cleanup_report_temps EXIT

    while IFS= read -r line; do
        [[ -z "$line" || "$line" == \#* || "$line" == ID$'\t'STATUS* ]] && continue
        IFS=$'\t' read -r id status action size reason path detail extra <<< "$line"
        count=$((count + 1))
        if [[ "$status" == skipped ]]; then
            skipped=$((skipped + 1))
        elif [[ "$status" == failed ]]; then
            failed=$((failed + 1))
        elif [[ "$status" == deleted && "$size" =~ ^[0-9]+$ ]]; then
            if _cleanup_add_total "$reclaimed_total" "$size"; then
                reclaimed_total="$CLEANUP_SUM"
            else
                exit 1
            fi
            printf '%s\t%s\t%s\t%s\t%s\n' "$size" "$id" "$reason" "$path" "$action" >> "$top_file" || {
                log_error "Unable to prepare top-reclaimed-item list"
                exit 1
            }
        fi
    done < "$latest"

    if [[ "$format" == md ]]; then
        {
            printf '# CleanSweep Cleanup Report\n\n'
            printf -- '- Cleanup run: `%s`\n' "$latest"
            printf -- '- Dry run: `%s`\n' "$dry_run"
            printf -- '- Before snapshot: `%s`\n' "$(_report_markdown_escape "$before_snapshot")"
            printf -- '- After snapshot: `%s`\n' "$(_report_markdown_escape "$after_snapshot")"
            printf -- '- Items: %s; skipped: %s; failed: %s\n' "$count" "$skipped" "$failed"
            printf -- '- Total bytes reclaimed: %s\n\n' "$reclaimed_total"
            printf '## Storage metrics\n\n'
            printf '### Target directory sizes (bytes)\n\n'
            printf '| Target | Before | After | Reclaimed |\n|---|---:|---:|---:|\n'
        } > "$temp_file" || exit 1
    else
        {
            printf 'CleanSweep Cleanup Report\n'
            printf 'Cleanup run: %s\nDry run: %s\nBefore snapshot: %s\nAfter snapshot: %s\n' \
                "$latest" "$dry_run" "$before_snapshot" "$after_snapshot"
            printf 'Items: %s; skipped: %s; failed: %s\nTotal bytes reclaimed: %s\n\n' \
                "$count" "$skipped" "$failed" "$reclaimed_total"
            printf 'STORAGE METRICS - TARGET DIRECTORY SIZES (BYTES)\n'
            printf 'TARGET\tBEFORE\tAFTER\tRECLAIMED\n'
        } > "$temp_file" || exit 1
    fi

    keys=("${!before_targets[@]}" "${!after_targets[@]}")
    while IFS= read -r key; do
        [[ -n "$key" ]] || continue
        [[ ${seen["$key"]+present} ]] && continue
        seen["$key"]=1
        before="${before_targets["$key"]-}"
        after="${after_targets["$key"]-}"
        if [[ -n "$before" && -n "$after" ]]; then
            delta="$(_report_delta "$before" "$after")"
        else
            before="${before:--}"
            after="${after:--}"
            delta="-"
        fi
        display_path="$(_report_display_path "$key" "$format")"
        if [[ "$format" == md ]]; then
            printf '| %s | %s | %s | %s |\n' "$display_path" "$before" "$after" "$delta" >> "$temp_file"
        else
            printf '%s\t%s\t%s\t%s\n' "$display_path" "$before" "$after" "$delta" >> "$temp_file"
        fi
    done < <(printf '%s\n' "${keys[@]}" | LC_ALL=C sort -u)

    if [[ "$format" == md ]]; then
        printf '\n### Filesystem usage (bytes)\n\n| Filesystem | Mountpoint | Used before | Used after | Available before | Available after |\n|---|---|---:|---:|---:|---:|\n' >> "$temp_file"
    else
        printf '\nFILESYSTEM USAGE (BYTES)\nFILESYSTEM\tMOUNTPOINT\tUSED_BEFORE\tUSED_AFTER\tAVAILABLE_BEFORE\tAVAILABLE_AFTER\n' >> "$temp_file"
    fi
    keys=("${!before_fs_used[@]}" "${!after_fs_used[@]}")
    seen=()
    while IFS= read -r key; do
        [[ -n "$key" ]] || continue
        [[ ${seen["$key"]+present} ]] && continue
        seen["$key"]=1
        before="${before_fs_used["$key"]-}"
        after="${after_fs_used["$key"]-}"
        local before_available="${before_fs_available["$key"]-}"
        local after_available="${after_fs_available["$key"]-}"
        local filesystem="${before_fs_name["$key"]-${after_fs_name["$key"]-}}"
        before="${before:--}"
        after="${after:--}"
        before_available="${before_available:--}"
        after_available="${after_available:--}"
        display_path="$(_report_display_path "$key" "$format")"
        filesystem="$(_report_display_path "$filesystem" "$format")"
        if [[ "$format" == md ]]; then
            printf '| %s | %s | %s | %s | %s | %s |\n' "$filesystem" "$display_path" \
                "$before" "$after" "$before_available" "$after_available" >> "$temp_file"
        else
            printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$filesystem" "$display_path" \
                "$before" "$after" "$before_available" "$after_available" >> "$temp_file"
        fi
    done < <(printf '%s\n' "${keys[@]}" | LC_ALL=C sort -u)

    if [[ "$format" == md ]]; then
        printf '\n## Top reclaimed items\n\n| Size (bytes) | ID | Category | Action | Path |\n|---:|---:|---|---|---|\n' >> "$temp_file"
    else
        printf '\nTOP RECLAIMED ITEMS\nSIZE_BYTES\tID\tCATEGORY\tACTION\tPATH\n' >> "$temp_file"
    fi
    while IFS=$'\t' read -r size id reason path action; do
        ((top_count += 1))
        (( top_count <= 10 )) || break
        display_path="$(_report_display_path "$path" "$format")"
        if [[ "$format" == md ]]; then
            reason="$(_report_markdown_escape "$reason")"
            printf '| %s | %s | %s | %s | %s |\n' "$size" "$id" "$reason" "$action" "$display_path" >> "$temp_file"
        else
            printf '%s\t%s\t%s\t%s\t%s\n' "$size" "$id" "$reason" "$action" "$display_path" >> "$temp_file"
        fi
    done < <(LC_ALL=C sort -t $'\t' -k1,1nr "$top_file")
    if (( top_count == 0 )); then
        printf '%s\n' 'None' >> "$temp_file"
    fi

    if [[ "$format" == md ]]; then
        printf '\n## Skipped, protected, or failed paths\n\n| ID | Status | Category | Detail | Path |\n|---:|---|---|---|---|\n' >> "$temp_file"
    else
        printf '\nSKIPPED, PROTECTED, OR FAILED PATHS\nID\tSTATUS\tCATEGORY\tDETAIL\tPATH\n' >> "$temp_file"
    fi
    local found_skipped=false
    while IFS= read -r line; do
        [[ -z "$line" || "$line" == \#* || "$line" == ID$'\t'STATUS* ]] && continue
        IFS=$'\t' read -r id status action size reason path detail extra <<< "$line"
        [[ "$status" == skipped || "$status" == failed ]] || continue
        found_skipped=true
        display_path="$(_report_display_path "$path" "$format")"
        if [[ "$format" == md ]]; then
            reason="$(_report_markdown_escape "$reason")"
            detail="$(_report_markdown_escape "$detail")"
            printf '| %s | %s | %s | %s | %s |\n' "$id" "$status" "$reason" "$detail" "$display_path" >> "$temp_file"
        else
            printf '%s\t%s\t%s\t%s\t%s\n' "$id" "$status" "$reason" "$detail" "$display_path" >> "$temp_file"
        fi
    done < "$latest"
    if [[ "$found_skipped" == false ]]; then
        printf '%s\n' 'None' >> "$temp_file"
    fi

    if [[ "$format" == md ]]; then
        printf '\n## Caveats\n\n' >> "$temp_file"
        printf '%s\n' \
            '- Disk and directory sizes are snapshots; activity by other processes may change them between measurements.' \
            '- Filesystem free-space changes may differ from queued file sizes due to sparse files, metadata, open files, or filesystem behavior.' \
            '- Protected, stale, or changed queue entries are skipped; review the per-item cleanup log before retrying.' \
            '- Dry-run results do not represent actual reclaimed space.' >> "$temp_file"
    else
        printf '\nCAVEATS\n' >> "$temp_file"
        printf '%s\n' \
            '- Disk and directory sizes are snapshots; activity by other processes may change them between measurements.' \
            '- Filesystem free-space changes may differ from queued file sizes due to sparse files, metadata, open files, or filesystem behavior.' \
            '- Protected, stale, or changed queue entries are skipped; review the per-item cleanup log before retrying.' \
            '- Dry-run results do not represent actual reclaimed space.' >> "$temp_file"
    fi

    if ! mv -f -- "$temp_file" "$output_file"; then
        log_error "Unable to save cleanup report: $output_file"
        exit 1
    fi
    temp_file=""
    log_info "Wrote cleanup report: $output_file"
)
