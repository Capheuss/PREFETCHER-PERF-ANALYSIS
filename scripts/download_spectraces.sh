#!/usr/bin/env bash
# =============================================================================
# download_traces.sh
# Downloads all ChampSim trace files for the specified SPEC CPU2006 and
# CPU2017 benchmarks from the DPC3 Stony Brook trace server.
#
# Downloads all traces in parallel using background jobs.
#
# Usage: ./download_traces.sh [output_base_dir]
#   output_base_dir defaults to the current directory if not provided.
# =============================================================================

set -euo pipefail

BASE_URL="https://dpc3.compas.cs.stonybrook.edu/champsim-traces/speccpu"
OUTPUT_BASE="${1:-.}"

CPU2006_DIR="${OUTPUT_BASE}/cpu2006"
CPU2017_DIR="${OUTPUT_BASE}/cpu2017"

# Benchmark names (used in git commit message)
CPU2006_BENCHMARKS=(
    "429.mcf" "471.omnetpp" "473.astar"
    "483.xalancbmk" "462.libquantum" "482.sphinx3"
)
CPU2017_BENCHMARKS=(
    "605.mcf_s" "620.omnetpp_s" "623.xalancbmk_s"
    "631.deepsjeng_s" "603.bwaves_s" "619.lbm_s" "621.wrf_s"
)

TRACES=(
    # --- CPU2006 ---
    "cpu2006|429.mcf-184B.champsimtrace.xz"
    "cpu2006|429.mcf-192B.champsimtrace.xz"
    "cpu2006|429.mcf-217B.champsimtrace.xz"
    "cpu2006|429.mcf-22B.champsimtrace.xz"
    "cpu2006|429.mcf-51B.champsimtrace.xz"
    "cpu2006|471.omnetpp-188B.champsimtrace.xz"
    "cpu2006|473.astar-153B.champsimtrace.xz"
    "cpu2006|473.astar-359B.champsimtrace.xz"
    "cpu2006|483.xalancbmk-127B.champsimtrace.xz"
    "cpu2006|483.xalancbmk-716B.champsimtrace.xz"
    "cpu2006|483.xalancbmk-736B.champsimtrace.xz"
    "cpu2006|462.libquantum-714B.champsimtrace.xz"
    "cpu2006|482.sphinx3-1297B.champsimtrace.xz"
    "cpu2006|482.sphinx3-1395B.champsimtrace.xz"
    "cpu2006|482.sphinx3-417B.champsimtrace.xz"
    # --- CPU2017 ---
    "cpu2017|605.mcf_s-1152B.champsimtrace.xz"
    "cpu2017|605.mcf_s-1536B.champsimtrace.xz"
    "cpu2017|605.mcf_s-1554B.champsimtrace.xz"
    "cpu2017|605.mcf_s-1644B.champsimtrace.xz"
    "cpu2017|605.mcf_s-472B.champsimtrace.xz"
    "cpu2017|605.mcf_s-484B.champsimtrace.xz"
    "cpu2017|605.mcf_s-665B.champsimtrace.xz"
    "cpu2017|605.mcf_s-782B.champsimtrace.xz"
    "cpu2017|605.mcf_s-994B.champsimtrace.xz"
    "cpu2017|620.omnetpp_s-141B.champsimtrace.xz"
    "cpu2017|620.omnetpp_s-874B.champsimtrace.xz"
    "cpu2017|623.xalancbmk_s-10B.champsimtrace.xz"
    "cpu2017|623.xalancbmk_s-592B.champsimtrace.xz"
    "cpu2017|631.deepsjeng_s-928B.champsimtrace.xz"
    "cpu2017|603.bwaves_s-1740B.champsimtrace.xz"
    "cpu2017|603.bwaves_s-2609B.champsimtrace.xz"
    "cpu2017|603.bwaves_s-2931B.champsimtrace.xz"
    "cpu2017|603.bwaves_s-891B.champsimtrace.xz"
    "cpu2017|619.lbm_s-2676B.champsimtrace.xz"
    "cpu2017|619.lbm_s-2677B.champsimtrace.xz"
    "cpu2017|619.lbm_s-3766B.champsimtrace.xz"
    "cpu2017|619.lbm_s-4268B.champsimtrace.xz"
    "cpu2017|621.wrf_s-6673B.champsimtrace.xz"
    "cpu2017|621.wrf_s-8065B.champsimtrace.xz"
)

# =============================================================================
# Main
# =============================================================================
echo "============================================="
echo " ChampSim Trace Downloader (parallel)"
echo " Output: ${OUTPUT_BASE}"
echo "============================================="

mkdir -p "${CPU2006_DIR}" "${CPU2017_DIR}"

# Temp dir for per-job status files (ok / err)
STATUS_DIR=$(mktemp -d)
trap 'rm -rf "${STATUS_DIR}"' EXIT

# ---------------------------------------------------------------------------
# Worker function — runs in a background subshell for each trace
# ---------------------------------------------------------------------------
download_one() {
    local subdir="$1"
    local filename="$2"
    local dest_dir="$3"
    local dest="${dest_dir}/${filename}"
    local url="${BASE_URL}/${filename}"
    local status_file="${STATUS_DIR}/${filename}.status"

    if [[ -f "${dest}" ]]; then
        echo "[skip] ${subdir}/${filename}"
        echo "skip" > "${status_file}"
        return
    fi

    echo "[dl]   ${subdir}/${filename}"
    if wget -q -O "${dest}" "${url}"; then
        echo "ok" > "${status_file}"
        echo "[done] ${subdir}/${filename}"
    else
        rm -f "${dest}"
        echo "err" > "${status_file}"
        echo "[FAIL] ${subdir}/${filename}" >&2
    fi
}

# ---------------------------------------------------------------------------
# Launch all downloads in parallel
# ---------------------------------------------------------------------------
pids=()
for entry in "${TRACES[@]}"; do
    subdir="${entry%%|*}"
    filename="${entry##*|}"

    if [[ "${subdir}" == "cpu2006" ]]; then
        dest_dir="${CPU2006_DIR}"
    else
        dest_dir="${CPU2017_DIR}"
    fi

    download_one "${subdir}" "${filename}" "${dest_dir}" &
    pids+=($!)
done

echo ""
echo "Launched ${#pids[@]} parallel downloads — waiting for completion..."
echo ""

# Wait for all background jobs and collect exit codes
failed_jobs=0
for pid in "${pids[@]}"; do
    if ! wait "${pid}"; then
        (( failed_jobs++ )) || true
    fi
done

# ---------------------------------------------------------------------------
# Tally results from status files
# ---------------------------------------------------------------------------
count=0; skipped=0; failed=0
for entry in "${TRACES[@]}"; do
    filename="${entry##*|}"
    status_file="${STATUS_DIR}/${filename}.status"
    if [[ -f "${status_file}" ]]; then
        status=$(cat "${status_file}")
        case "${status}" in
            ok)   (( count++   )) || true ;;
            skip) (( skipped++ )) || true ;;
            err)  (( failed++  )) || true ;;
        esac
    else
        # Job never wrote a status — something went wrong
        (( failed++ )) || true
    fi
done

echo ""
echo "============================================="
echo " Done!  downloaded=${count}  skipped=${skipped}  failed=${failed}"
echo "============================================="
echo ""
echo "cpu2006/ ($(find "${CPU2006_DIR}" -name '*.xz' | wc -l) files)"
find "${CPU2006_DIR}" -name '*.xz' -printf "  %f\n" | sort
echo ""
echo "cpu2017/ ($(find "${CPU2017_DIR}" -name '*.xz' | wc -l) files)"
find "${CPU2017_DIR}" -name '*.xz' -printf "  %f\n" | sort