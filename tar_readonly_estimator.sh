#!/usr/bin/env bash
# Read-only tar/gzip runtime estimator. Creates no archives or temp files.
# Requires GNU find, realpath, awk. Does not follow symlinks.
# Override assumed throughput (MiB/s) with: LOW_RATE=20 HIGH_RATE=80 ./tar_estimate.sh
set -uo pipefail

LOW_RATE=${LOW_RATE:-20}
HIGH_RATE=${HIGH_RATE:-80}

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# Escape glob characters so find -path matches the literal path.
glob_escape() {
    local s=$1
    s=${s//\\/\\\\}; s=${s//\*/\\*}; s=${s//\?/\\?}; s=${s//\[/\\[}
    printf '%s' "$s"
}

printf 'Tar/gzip read-only time estimator (no archive will be created)\n\n'

read -r -p 'Enter full source path: ' source_path
[[ -n $source_path && -e $source_path ]] || die 'Source path does not exist.'
source_path=$(realpath -e -- "$source_path") || die 'Cannot resolve source path.'
[[ -r $source_path ]] || die 'Source is not readable.'

# ---- exclusions -----------------------------------------------------------
excludes=()
while :; do
    read -r -p 'Add an exclusion? (y/n): ' answer
    case ${answer,,} in
        y|yes)
            read -r -p 'Exclusion path (absolute or relative to source): ' item
            [[ -n $item ]] || { printf 'Empty exclusion ignored.\n'; continue; }
            [[ $item == /* ]] && candidate=$item || candidate=$source_path/$item
            candidate=$(realpath -sm -- "$candidate") || die 'Cannot resolve exclusion.'
            if [[ $candidate == "$source_path" ]]; then
                printf 'Cannot exclude the entire source.\n'; continue
            fi
            if [[ $candidate != "$source_path"/* ]]; then
                printf 'Exclusion must be inside source: %s\n' "$candidate"; continue
            fi
            excludes+=("$candidate")
            printf 'Excluded: %s\n' "$candidate"
            ;;
        n|no) break ;;
        *) printf 'Please answer y or n.\n' ;;
    esac
done

printf '\nSource:     %s\nExclusions: %d\n' "$source_path" "${#excludes[@]}"
printf 'Scanning metadata only (NFS scans can be slow)...\n'

# ---- build find command ---------------------------------------------------
find_args=(-P "$source_path")
if ((${#excludes[@]})); then
    find_args+=('(')
    for i in "${!excludes[@]}"; do
        ((i > 0)) && find_args+=(-o)
        find_args+=(-path "$(glob_escape "${excludes[i]}")")
    done
    find_args+=(')' -prune -o)
fi
# Output: "F <bytes> <nlinks> <dev:inode>" per file; stderr merged to count errors.
find_args+=(-type f -printf 'F %s %n %D:%i\n')

# ---- aggregate ------------------------------------------------------------
# Hardlinked files are counted once (tar stores later links as references).
# Lines not starting with "F " are find errors (e.g. permission denied).
stats=$(find "${find_args[@]}" 2>&1 | awk '
    /^F / {
        if ($3 > 1 && seen[$4]++) { links++; next }
        bytes += $2; count++; next
    }
    { errs++ }
    END { printf "%.0f %.0f %.0f %.0f", bytes, count, errs, links }
') || die 'Scan failed.'
read -r total_bytes file_count err_count link_count <<< "$stats"

# ---- report ---------------------------------------------------------------
awk -v bytes="$total_bytes" -v count="$file_count" -v errs="$err_count" \
    -v links="$link_count" -v lo="$LOW_RATE" -v hi="$HIGH_RATE" '
function fmt(sec) {
    if (sec < 90)   return sprintf("%.0f sec", sec)
    if (sec < 5400) return sprintf("%.0f min", sec / 60)
    return sprintf("%.1f hr", sec / 3600)
}
BEGIN {
    mib = bytes / 1048576
    printf "\nFiles counted:     %d\n", count
    printf "Logical size:      %.2f GiB\n", mib / 1024
    if (links) printf "Hardlinks skipped: %d\n", links
    printf "Estimated runtime: %s to %s  (assuming %d to %d MiB/s)\n",
        fmt(mib / hi), fmt(mib / lo), hi, lo
    if (errs) printf "\nWARNING: %d unreadable entries; estimate may be low.\n", errs
    printf "\nRates are illustrative, not measured. Real speed depends on NFS,\n"
    printf "CPU, compressibility, small-file overhead and output storage.\n"
    printf "No files were created, changed or removed.\n"
}'