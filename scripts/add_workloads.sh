#!/bin/bash
# add_workloads.sh
# Generates or updates the AutoChamp workload list (cvp_subset.txt) by
# scanning trace files in the specified benchmark directories under traces/.
#
# Usage:
#   bash scripts/add_workloads.sh <benchmark_dir> [<benchmark_dir> ...]
#
# Each argument is a subdirectory of traces/ to scan for .xz trace files.
# The script REPLACES the existing cvp_subset.txt with the new list.
#
# Examples:
#   bash scripts/add_workloads.sh cpu2017 dcperf
#   bash scripts/add_workloads.sh cpu2006 cpu2017 dcperf
#
# Prerequisites:
#   source scripts/config.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ============================================================
# Validate
# ============================================================
if [ $# -eq 0 ]; then
    echo "Usage: bash scripts/add_workloads.sh <benchmark_dir> [<benchmark_dir> ...]"
    echo ""
    echo "Available directories under traces/:"
    ls "${REPO_ROOT}/traces/" 2>/dev/null | sed 's/^/  /' || echo "  (none found)"
    exit 1
fi

if [ -z "${REPO_ROOT:-}" ]; then
    echo "ERROR: config.sh has not been sourced."
    echo "Run: source scripts/config.sh"
    exit 1
fi

TRACES_ROOT="${REPO_ROOT}/traces"
OUTPUT_FILE="${REPO_ROOT}/ChampSim/autochamp_config/cvp_subset.txt"

# ============================================================
# Scan each requested benchmark directory
# ============================================================
ENTRIES=()

for bench_dir in "$@"; do
    FULL_PATH="${TRACES_ROOT}/${bench_dir}"

    if ! [ -d "${FULL_PATH}" ]; then
        echo "WARNING: Directory not found, skipping: ${FULL_PATH}"
        continue
    fi

    # Find all .xz trace files, sort them
    while IFS= read -r tracefile; do
        # Entry format: <benchmark_dir>/<filename>
        ENTRIES+=("${bench_dir}/$(basename "${tracefile}")")
    done < <(find "${FULL_PATH}" -maxdepth 1 -name "*.xz" -o -name "*.champsim.xz" \
             2>/dev/null | sort)

    echo "Found $(find "${FULL_PATH}" -maxdepth 1 \( -name "*.xz" -o -name "*.champsim.xz" \) 2>/dev/null | wc -l) traces in ${bench_dir}/"
done

if [ ${#ENTRIES[@]} -eq 0 ]; then
    echo "ERROR: No trace files found in any of the specified directories."
    exit 1
fi

# ============================================================
# Write cvp_subset.txt
# ============================================================
mkdir -p "$(dirname "${OUTPUT_FILE}")"

printf '%s\n' "${ENTRIES[@]}" > "${OUTPUT_FILE}"

echo ""
echo "============================================"
echo "  Workload list updated: ${OUTPUT_FILE}"
echo "  Total traces: ${#ENTRIES[@]}"
echo ""
for bench_dir in "$@"; do
    count=$(grep -c "^${bench_dir}/" "${OUTPUT_FILE}" 2>/dev/null || echo 0)
    echo "  ${bench_dir}/: ${count} traces"
done
echo "============================================"
