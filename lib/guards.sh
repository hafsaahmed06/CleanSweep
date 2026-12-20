#!/usr/bin/env bash

_cleanup_resolve_path() {
    local resolved
    if ! IFS= read -r -d '' resolved < <(realpath -m -z -- "$1"); then
        local escaped_path
        printf -v escaped_path '%q' "$1"
        log_error "Unable to resolve canonical path: $escaped_path"
        return 2
    fi
    CLEANUP_RESOLVED_PATH="$resolved"
}

_cleanup_reject() {
    local status="$1" reason="$2" path="$3" escaped_path
    printf -v escaped_path '%q' "$path"
    log_error "$reason: $escaped_path"
    return "$status"
}

_cleanup_path_parent() {
    local path="$1"
    if [[ "$path" == */* ]]; then
        CLEANUP_PARENT_PATH="${path%/*}"
        [[ -n "$CLEANUP_PARENT_PATH" ]] || CLEANUP_PARENT_PATH="/"
    else
        CLEANUP_PARENT_PATH="."
    fi
}

_cleanup_within_target() {
    local path="$1" root="$2"
    if [[ "$root" == "/" ]]; then
        [[ "$path" == /* ]]
    else
        [[ "$path" == "$root" || "$path" == "$root/"* ]]
    fi
}

_cleanup_overlaps_protected() {
    local path="$1" protected="$2"
    if [[ "$protected" == "/" ]]; then
        [[ "$path" == "/" ]]
    else
        [[ "$path" == "$protected" || "$path" == "$protected/"* ||
              "$protected" == "$path/"* ]]
    fi
}

_cleanup_is_home_or_parent() {
    local path="$1" home="$2"
    [[ "$path" == "$home" || "$home" == "$path/"* ]]
}

_cleanup_project_marker_for() {
    local path="$1" directory marker marker_path basename
    local -a markers=(.git Makefile go.mod package.json)

    basename="${path##*/}"
    for marker in "${markers[@]}"; do
        if [[ "$basename" == "$marker" ]]; then
            CLEANUP_PROJECT_MARKER="$path"
            return 0
        fi
    done

    if [[ -d "$path" ]]; then
        directory="$path"
    else
        _cleanup_path_parent "$path"
        directory="$CLEANUP_PARENT_PATH"
    fi
    while :; do
        for marker in "${markers[@]}"; do
            if [[ "$directory" == "/" ]]; then
                marker_path="/$marker"
            else
                marker_path="$directory/$marker"
            fi
            if [[ -e "$marker_path" || -L "$marker_path" ]]; then
                CLEANUP_PROJECT_MARKER="$marker_path"
                return 0
            fi
        done
        [[ "$directory" == "/" ]] && break
        directory="${directory%/*}"
        [[ -n "$directory" ]] || directory="/"
    done
    return 1
}

guard_cleanup_path() {
    local candidate="${1-}" requested_root="${2-}"
    local canonical_candidate canonical_parent canonical_root protected
    local parent_in_target=false target_found=false
    local -a roots=() protected_roots=(
        /
        /bin
        /boot
        /dev
        /etc
        /lib
        /lib64
        /proc
        /root
        /run
        /sbin
        /sys
        /usr
        /var
    )

    if [[ -z "$candidate" ]]; then
        _cleanup_reject 2 "Cleanup path is empty" "(empty)" || true
        return 2
    fi
    if ! _cleanup_resolve_path "$candidate"; then
        return 2
    fi
    canonical_candidate="$CLEANUP_RESOLVED_PATH"

    for protected in "${protected_roots[@]}"; do
        if ! _cleanup_resolve_path "$protected"; then
            return 2
        fi
        if _cleanup_overlaps_protected "$canonical_candidate" "$CLEANUP_RESOLVED_PATH"; then
            _cleanup_reject 4 "Path is protected by the system safety policy" "$canonical_candidate" || true
            return 4
        fi
    done
    if [[ -n "${HOME:-}" ]]; then
        if ! _cleanup_resolve_path "$HOME"; then
            return 2
        fi
        if _cleanup_is_home_or_parent "$canonical_candidate" "$CLEANUP_RESOLVED_PATH"; then
            _cleanup_reject 4 "Path is protected because it overlaps HOME" "$canonical_candidate" || true
            return 4
        fi
    fi

    for protected in "${PROTECTED_PATHS[@]}"; do
        if ! _cleanup_resolve_path "$protected"; then
            return 2
        fi
        if _cleanup_overlaps_protected "$canonical_candidate" "$CLEANUP_RESOLVED_PATH"; then
            _cleanup_reject 5 "Path overlaps configured PROTECTED_PATHS" "$canonical_candidate" || true
            return 5
        fi
    done

    if [[ "${ALLOW_PROJECT_ROOT_CLEANUP:-false}" != true ]] &&
        _cleanup_project_marker_for "$canonical_candidate"; then
        _cleanup_reject 6 "Path is inside or identifies a protected project root (marker ${CLEANUP_PROJECT_MARKER##*/})" \
            "$canonical_candidate" || true
        return 6
    fi

    _cleanup_path_parent "$candidate"
    if ! _cleanup_resolve_path "$CLEANUP_PARENT_PATH"; then
        return 2
    fi
    canonical_parent="$CLEANUP_RESOLVED_PATH"

    if [[ -n "$requested_root" ]]; then
        roots=("$requested_root")
    else
        roots=("${TARGET_PATHS[@]}")
    fi
    if (( ${#roots[@]} == 0 )); then
        _cleanup_reject 2 "No target root is configured for cleanup" "$canonical_candidate" || true
        return 2
    fi

    local target_root
    for target_root in "${roots[@]}"; do
        if ! _cleanup_resolve_path "$target_root"; then
            return 2
        fi
        canonical_root="$CLEANUP_RESOLVED_PATH"
        if _cleanup_within_target "$canonical_parent" "$canonical_root"; then
            parent_in_target=true
            if _cleanup_within_target "$canonical_candidate" "$canonical_root"; then
                target_found=true
                break
            fi
        fi
    done

    if [[ "$target_found" != true ]]; then
        if [[ "$parent_in_target" == true ]]; then
            _cleanup_reject 3 "Resolved path escapes its target root (external symlink or traversal)" \
                "$canonical_candidate" || true
        else
            _cleanup_reject 3 "Path parent resolves outside every configured target root" \
                "$canonical_candidate" || true
        fi
        return 3
    fi

    CLEANUP_CANONICAL_PATH="$canonical_candidate"
}
