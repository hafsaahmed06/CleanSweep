#!/usr/bin/env bash

_duplicate_path_excluded() {
    local path="$1" regex
    for regex in "${duplicate_exclude_regexes[@]}"; do
        if [[ "$path" =~ $regex ]]; then
            return 0
        fi
    done
    return 1
}

_emit_duplicate_header() {
    local format="$1"
    case "$format" in
        table)
            printf '%-3s %-8s %8s %5s %9s %-9s %-32s\n' \
                'SET' 'HASH8' 'SIZE' 'FILES' 'RECLAIM' 'ROLE' 'PATH'
            ;;
        tsv)
            printf 'TYPE\tSET\tALGORITHM\tDIGEST\tSIZE_BYTES\tFILES\tRECLAIMABLE_BYTES\tROLE\tCANONICAL_PATH\tPATH\n'
            ;;
        pipe)
            printf 'TYPE|SET|ALGORITHM|DIGEST|SIZE_BYTES|FILES|RECLAIMABLE_BYTES|ROLE|CANONICAL_PATH|PATH\n'
            ;;
        json)
            printf '[\n'
            ;;
    esac
}

_emit_duplicate_file() {
    local format="$1" set_id="$2" algorithm="$3" digest="$4" size="$5"
    local file_count="$6" reclaimable="$7" role="$8" canonical="$9" path="${10}"
    local escaped_canonical escaped_path digest_prefix

    printf -v escaped_canonical '%q' "$canonical"
    printf -v escaped_path '%q' "$path"
    case "$format" in
        json)
            printf '{"type":"file","set_id":%s,"algorithm":%s,"digest":%s,"size_bytes":%s,"file_count":%s,"reclaimable_bytes":%s,"role":%s,"canonical_path":%s,"path":%s}' \
                "$set_id" "$(json_quote "$algorithm")" "$(json_quote "$digest")" \
                "$size" "$file_count" "$reclaimable" "$(json_quote "$role")" \
                "$(json_quote "$canonical")" "$(json_quote "$path")"
            ;;
        table)
            digest_prefix="${digest:0:8}"
            printf '%-3s %-8s %8s %5s %9s %-9s %-32s\n' \
                "$(terminal_cell "$set_id" 3)" \
                "$digest_prefix" \
                "$(terminal_cell "$(numfmt --to=iec-i --suffix=B "$size")" 8)" \
                "$(terminal_cell "$file_count" 5)" \
                "$(terminal_cell "$(numfmt --to=iec-i --suffix=B "$reclaimable")" 9)" \
                "$role" "$(terminal_path_cell "$escaped_path" 32)"
            ;;
        tsv)
            printf 'file\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
                "$set_id" "$algorithm" "$digest" "$size" "$file_count" \
                "$reclaimable" "$role" "$escaped_canonical" "$escaped_path"
            ;;
        pipe)
            printf 'file|%s|%s|%s|%s|%s|%s|%s|%s|%s\n' \
                "$set_id" "$algorithm" "$digest" "$size" "$file_count" \
                "$reclaimable" "$role" "$escaped_canonical" "$escaped_path"
            ;;
    esac
}

_emit_duplicate_total() {
    local format="$1" total="$2"
    case "$format" in
        json)
            printf '{"type":"total","reclaimable_bytes":%s}' "$total"
            ;;
        table)
            printf '\nTotal reclaimable: %s\n' "$(numfmt --to=iec-i --suffix=B "$total")"
            ;;
        tsv)
            printf 'total\t-\t-\t-\t-\t-\t%s\t-\t-\t-\n' "$total"
            ;;
        pipe)
            printf 'total|-|-|-|-|-|%s|-|-|-\n' "$total"
            ;;
    esac
}

report_duplicates() (
    local minimum_size="${1:-1}" format="${2:-table}"
    local hash_command algorithm target find_target path metadata size inode index
    local count digest digest_line canonical_index
    local reclaimable set_id total_reclaimable duplicate_count
    local json_first=true
    local paths_file sizes_file digests_file
    local -a file_paths=() current_indices=()
    local -A size_counts=() size_indices=() seen_inodes=()
    local -A hash_counts=() hash_indices=()
    local LC_ALL=C

    if ! validate_size "$minimum_size"; then
        log_error "Minimum duplicate size must be a positive byte count or use K, M, or G"
        exit 2
    fi
    minimum_size="$(parse_size "$minimum_size")" || exit 2
    case "$format" in
        table|tsv|pipe|json) ;;
        *)
            log_error "Format must be table, tsv, pipe, or json: $format"
            exit 2
            ;;
    esac

    local -a duplicate_exclude_regexes=()
    if (( $# > 2 )); then
        duplicate_exclude_regexes=("${@:3}")
    fi
    local regex regex_status
    for regex in "${duplicate_exclude_regexes[@]}"; do
        if [[ -z "$regex" ]]; then
            log_error "Exclude regular expressions cannot be empty"
            exit 2
        fi
        if [[ "" =~ $regex ]]; then
            :
        else
            regex_status=$?
            if (( regex_status == 2 )); then
                log_error "Invalid exclude regular expression: $regex"
                exit 2
            fi
        fi
    done

    if command -v sha256sum >/dev/null 2>&1; then
        hash_command="sha256sum"
        algorithm="SHA256"
    elif command -v md5sum >/dev/null 2>&1; then
        hash_command="md5sum"
        algorithm="MD5"
        log_warn "sha256sum is unavailable; duplicate checks are using MD5"
    else
        log_error "Neither sha256sum nor md5sum is available"
        exit 1
    fi

    paths_file="$(mktemp)" || {
        log_error "Unable to create a temporary duplicate scan file"
        exit 1
    }
    sizes_file="$(mktemp)" || {
        rm -f -- "$paths_file"
        log_error "Unable to create a temporary size group file"
        exit 1
    }
    digests_file="$(mktemp)" || {
        rm -f -- "$paths_file" "$sizes_file"
        log_error "Unable to create a temporary digest group file"
        exit 1
    }
    trap 'rm -f -- "$paths_file" "$sizes_file" "$digests_file"' EXIT

    for target in "${TARGET_PATHS[@]}"; do
        if [[ ! -d "$target" ]]; then
            log_warn "Skipping missing target directory: $target"
            continue
        fi
        find_target="$target"
        if [[ "$find_target" == -* ]]; then
            find_target="./$find_target"
        fi
        find "$find_target" -type f -print0 >> "$paths_file"
    done

    while IFS= read -r -d '' path; do
        if path_is_protected "$path"; then
            continue
        fi
        if _duplicate_path_excluded "$path"; then
            continue
        fi
        if ! metadata="$(stat -c '%s %d:%i' -- "$path" 2>/dev/null)"; then
            log_warn "Skipping file that could not be stat'ed: $path"
            continue
        fi
        read -r size inode <<< "$metadata"
        (( size >= minimum_size )) || continue
        if [[ ${seen_inodes["$inode"]+present} ]]; then
            continue
        fi
        seen_inodes["$inode"]=1

        index="${#file_paths[@]}"
        file_paths+=("$path")
        if [[ ${size_counts["$size"]+present} ]]; then
            size_counts["$size"]=$((size_counts["$size"] + 1))
            size_indices["$size"]+=" $index"
        else
            size_counts["$size"]=1
            size_indices["$size"]="$index"
        fi
    done < "$paths_file"

    for size in "${!size_counts[@]}"; do
        count="${size_counts["$size"]}"
        if (( count > 1 )); then
            printf '%s\n' "$size" >> "$sizes_file"
        fi
    done

    _emit_duplicate_header "$format"
    total_reclaimable=0
    set_id=0
    while IFS= read -r size; do
        hash_counts=()
        hash_indices=()
        read -r -a current_indices <<< "${size_indices["$size"]}"

        for index in "${current_indices[@]}"; do
            path="${file_paths[$index]}"
            if ! digest_line="$("$hash_command" < "$path" 2>/dev/null)"; then
                log_warn "Unable to hash file: $path"
                continue
            fi
            digest="${digest_line%% *}"
            if [[ ${hash_counts["$digest"]+present} ]]; then
                hash_counts["$digest"]=$((hash_counts["$digest"] + 1))
                hash_indices["$digest"]+=" $index"
            else
                hash_counts["$digest"]=1
                hash_indices["$digest"]="$index"
            fi
        done

        : > "$digests_file"
        for digest in "${!hash_counts[@]}"; do
            count="${hash_counts["$digest"]}"
            if (( count > 1 )); then
                printf '%s\n' "$digest" >> "$digests_file"
            fi
        done

        while IFS= read -r digest; do
            duplicate_count="${hash_counts["$digest"]}"
            read -r -a current_indices <<< "${hash_indices["$digest"]}"
            canonical_index="${current_indices[0]}"
            for index in "${current_indices[@]}"; do
                if [[ "${file_paths[$index]}" < "${file_paths[$canonical_index]}" ]]; then
                    canonical_index="$index"
                fi
            done

            if (( size > 9223372036854775807 / (duplicate_count - 1) )); then
                log_error "Reclaimable byte count exceeds the supported integer range"
                exit 1
            fi
            reclaimable=$((size * (duplicate_count - 1)))
            if (( total_reclaimable > 9223372036854775807 - reclaimable )); then
                log_error "Total reclaimable bytes exceed the supported integer range"
                exit 1
            fi
            total_reclaimable=$((total_reclaimable + reclaimable))
            ((set_id += 1))

            for index in "${current_indices[@]}"; do
                if [[ "$format" == json ]]; then
                    if [[ "$json_first" == false ]]; then
                        printf ',\n'
                    fi
                    json_first=false
                fi
                if [[ "$index" == "$canonical_index" ]]; then
                    _emit_duplicate_file "$format" "$set_id" "$algorithm" "$digest" "$size" \
                        "$duplicate_count" "$reclaimable" KEEP "${file_paths[$canonical_index]}" \
                        "${file_paths[$index]}"
                else
                    _emit_duplicate_file "$format" "$set_id" "$algorithm" "$digest" "$size" \
                        "$duplicate_count" "$reclaimable" DUPLICATE "${file_paths[$canonical_index]}" \
                        "${file_paths[$index]}"
                fi
            done
        done < <(LC_ALL=C sort -- "$digests_file")
    done < <(LC_ALL=C sort -nr -- "$sizes_file")

    if [[ "$format" == json && "$json_first" == false ]]; then
        printf ',\n'
    fi
    _emit_duplicate_total "$format" "$total_reclaimable"
    if [[ "$format" == json ]]; then
        printf '\n]\n'
    fi
    if [[ -n "${DUPLICATE_AUDIT_RESULT_FILE:-}" ]]; then
        printf '%s\n' "$set_id" > "$DUPLICATE_AUDIT_RESULT_FILE" || {
            log_error "Unable to write duplicate scan count for audit logging"
            exit 1
        }
    fi
)
