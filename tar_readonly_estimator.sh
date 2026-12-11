#!/usr/bin/env bash
# READ-ONLY estimator: does not create archives, temp files, or modify source data.
# Requires GNU find, realpath, awk. Does not follow symlinks.
set -o pipefail

printf 'Tar/gzip READ-ONLY time estimator (no archive will be created)\n\n'
read -r -p 'Enter full source path: ' source_path
if [[ -z $source_path || ! -e $source_path ]]; then
    printf 'ERROR: Source path does not exist.\n' >&2; exit 1
fi
source_path=$(realpath -e -- "$source_path") || exit 1
if [[ ! -r $source_path ]]; then
    printf 'ERROR: Source is not readable.\n' >&2; exit 1
fi
excludes=()
while :; do
    read -r -p 'Add an exclusion? (y/yes or n/no): ' answer
    case ${answer,,} in
        y|yes)
            read -r -p 'Enter exclusion path (absolute or relative to source): ' item
            if [[ -z $item ]]; then printf 'Empty exclusion ignored.\n'; continue; fi
            if [[ $item = /* ]]; then candidate=$item; else candidate=$source_path/$item; fi
            candidate=$(realpath -m -- "$candidate") || exit 1
            if [[ $candidate == "$source_path" ]]; then
                printf 'Cannot exclude the entire source.\n'; continue
            fi
            if [[ $candidate != "$source_path/"* ]]; then
                printf 'Exclusion must be inside source: %s\n' "$candidate"; continue
            fi
            excludes+=("$candidate")
            printf 'Excluded: %s\n' "$candidate"
            ;;
        n|no) break ;;
        *) printf 'Please answer y/yes or n/no.\n' ;;
    esac
done

printf '\nSource: %s\n' "$source_path"
printf 'Exclusions: %d\n' "${#excludes[@]}"
printf 'Scanning file metadata (read-only; NFS scans may take time)...\n'

# GNU find prunes excluded paths before walking them. No file content is read.
find_args=("$source_path")
if ((${#excludes[@]})); then
    find_args+=( '(' )
    for index in "${!excludes[@]}"; do
        (( index > 0 )) && find_args+=( -o )
        find_args+=( -path "${excludes[index]}" )
    done
    find_args+=( ')' -prune -o )
fi
find_args+=( -type f -printf '%s\n' )
# awk aggregates without storing individual filenames; includes hardlinked files
# once per directory entry (as tar normally does without -h, actual bytes may be lower).
if ! stats=$(find -P "${find_args[@]}" | awk '{bytes += $1; count++} END {printf "%.0f %.0f", bytes, count}'); then
    printf 'ERROR: Scan failed or permissions prevented a complete scan; no reliable estimate.\n' >&2
    exit 1
fi
read -r total_bytes file_count <<< "$stats"
awk -v bytes="$total_bytes" -v count="$file_count" 'BEGIN {
    mib=bytes/1048576; gib=mib/1024;
    # Illustrative end-to-end compression rates, NOT measured on this host.
    low=mib/80; high=mib/20;
    printf "\nFiles counted: %.0f\nLogical file size: %.2f GiB\n", count, gib;
    printf "Estimated tar -czf runtime: %.0f to %.0f minutes (assuming 80 to 20 MiB/s)\n", low/60, high/60;
    printf "These are illustrative rates, not a benchmark. NFS speed, CPU, compressibility, small-file overhead, and output storage can char
    printf "No files were created, changed, or removed. No archive was generated.\n";
}'