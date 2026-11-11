
#!/usr/bin/env bash

set -Eeuo pipefail

STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/uek-watcher"
STATE_FILE="$STATE_DIR/last-kernel"
HISTORY_FILE="$STATE_DIR/history.log"
REPORT_DIR="$STATE_DIR/reports"
INTERVAL=3600
MODE="once"

mkdir -p "$STATE_DIR" "$REPORT_DIR"

usage() {
    printf '%s\n' \
        "UEK Kernel Watcher" \
        "" \
        "Usage: $0 [options]" \
        "" \
        "Options:" \
        "  --once          Run one inspection (default)" \
        "  --watch         Monitor continuously" \
        "  --interval N    Polling interval in seconds" \
        "  --history       Display kernel history" \
        "  --help          Display help"
}

log() {
    local message="$1"
    printf '[%s] %s\n' "$(date '+%F %T')" "$message"
}

record() {
    log "$1" | tee -a "$HISTORY_FILE"
}

get_running_kernel() {
    uname -r
}

get_installed_kernels() {
    rpm -q kernel-uek-core \
        --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' 2>/dev/null |
        sort -V
}

get_latest_installed() {
    get_installed_kernels | tail -n 1
}

check_updates() {
    local output status

    if ! command -v dnf >/dev/null 2>&1; then
        log "DNF is unavailable"
        return
    fi

    log "Checking Oracle repositories"

    status=0
    output=$(dnf -q check-update kernel-uek-core 2>&1) ||
        status=$?

    case "$status" in
        0)
            log "No UEK kernel updates available"
            ;;
        100)
            log "UEK update detected"
            printf '%s\n' "$output"
            record "Available UEK update detected"
            ;;
        *)
            log "Repository check failed (exit $status)"
            printf '%s\n' "$output"
            ;;
    esac
}

get_kernel_package() {
    local kernel="$1"
    rpm -q --whatprovides "kernel-uek-uname-r = $kernel" \
        --qf '%{NAME}\n' 2>/dev/null |
        head -n 1
}

inspect_changelog() {
    local kernel="$1"
    local package report stamp

    package=$(get_kernel_package "$kernel")

    if [[ -z "$package" ]]; then
        log "Unable to resolve kernel package"
        return
    fi

    stamp=$(date '+%Y%m%d-%H%M%S')
    report="$REPORT_DIR/uek-${kernel}-${stamp}.txt"

    {
        printf 'UEK KERNEL REPORT\n'
        printf 'Generated: %s\n' "$(date -Is)"
        printf 'Kernel: %s\n' "$kernel"
        printf 'Package: %s\n\n' "$package"

        printf '=== FULL CHANGELOG ===\n'
        rpm -q --changelog "kernel-uek-core-$kernel" 2>&1

    } > "$report"

    log "Report saved: $report"

    printf '\n=== SECURITY ENTRIES ===\n'
    grep -Ei \
        'CVE-|security|overflow|use.after.free|race|out.of.bounds' \
        "$report" | head -n 60 || true

    printf '\n=== SUBSYSTEM ENTRIES ===\n'
    grep -Ei \
        'KVM|RDS|TCP|MPTCP|BTRFS|XFS|memory|scheduler|netfilter|SELinux|io_uring' \
        "$report" | head -n 60 || true
}

inspect_kernel() {
    local running latest previous

    running=$(get_running_kernel)
    latest=$(get_latest_installed)
    previous=""

    if [[ -f "$STATE_FILE" ]]; then
        previous=$(cat "$STATE_FILE")
    fi

    log "Running kernel: $running"
    log "Latest installed: ${latest:-unknown}"

    if [[ "$running" != *el10uek* ]]; then
        log "Warning: running kernel is not recognized as Oracle Linux 10 UEK"
    fi

    if [[ -n "$latest" && "$running" != "$latest" ]]; then
        log "Running kernel differs from latest installed kernel"
    fi

    if [[ "$running" != "$previous" ]]; then
        record "Kernel transition: ${previous:-initial} -> $running"
        printf '%s\n' "$running" > "$STATE_FILE"
        inspect_changelog "$running"
    else
        log "No kernel transition detected"
    fi

    check_updates
}

main() {
    while (($#)); do
        case "$1" in
            --once)
                MODE="once"
                ;;
            --watch)
                MODE="watch"
                ;;
            --interval)
                if (($# < 2)) || [[ ! "$2" =~ ^[1-9][0-9]*$ ]]; then
                    printf 'Invalid interval\n' >&2
                    exit 2
                fi
                INTERVAL="$2"
                shift
                ;;
            --history)
                if [[ -f "$HISTORY_FILE" ]]; then
                    cat "$HISTORY_FILE"
                else
                    printf 'No history recorded\n'
                fi
                exit 0
                ;;
            --help)
                usage
                exit 0
                ;;
            *)
                usage >&2
                exit 2
                ;;
        esac
        shift
    done

    if [[ "$MODE" == "watch" ]]; then
        log "Starting UEK watcher (interval ${INTERVAL}s)"
        while true; do
            inspect_kernel
            sleep "$INTERVAL"
        done
    else
        inspect_kernel
    fi
}

main "$@"
