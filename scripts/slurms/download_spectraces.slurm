#!/bin/bash
#----------------------------------------------------
# SLURM job script for downloading SPEC ChampSim traces
#   for TACC Stampede3 SKX nodes
#
# Do not submit this script directly. Use download_spectraces.sh:
#   bash scripts/download_spectraces.sh
#   bash scripts/download_spectraces.sh traces/ -q normal
#
# Parameters passed via --export=ALL from download_spectraces.sh:
#   OUTPUT_DIR  — directory to download traces into
#   EMAIL       — sourced from scripts/config.sh via --export=ALL
#----------------------------------------------------

#SBATCH -J SPEC_DWNLD                           # Job name
#SBATCH -o job_files/SPEC_DWNLD_%j.o            # stdout output file
#SBATCH -e job_files/SPEC_DWNLD_%j.e            # stderr error file
#SBATCH -N 1                                    # Total # of nodes
#SBATCH -n 1                                    # Total # of mpi tasks
#SBATCH -t 0:59:59                              # Run time (hh:mm:ss)
#SBATCH --mail-type=all                         # Email at begin, end, and fail
#SBATCH --mail-user=${EMAIL}                    # Set via config.sh + --export=ALL
#SBATCH -A CCR26004                             # Allocation name

# ---------------------------------------------------
# Environment setup
# ---------------------------------------------------
source "$(dirname "${BASH_SOURCE[0]}")/../config.sh"
cd "${REPO_ROOT}"
mkdir -p job_files

OUTPUT_BASE="${OUTPUT_DIR:-${REPO_ROOT}/traces}"
CPU2006_DIR="${OUTPUT_BASE}/cpu2006"
CPU2017_DIR="${OUTPUT_BASE}/cpu2017"

BASE_URL="https://dpc3.compas.cs.stonybrook.edu/champsim-traces/speccpu"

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

# ---------------------------------------------------
# Download
# ---------------------------------------------------
echo "============================================="
echo "  SPEC ChampSim Trace Downloader"
echo "  Output: ${OUTPUT_BASE}"
echo "  Job ID: ${SLURM_JOB_ID}"
echo "  Started: $(date)"
echo "============================================="

mkdir -p "${CPU2006_DIR}" "${CPU2017_DIR}"

STATUS_DIR=$(mktemp -d)
trap 'rm -rf "${STATUS_DIR}"' EXIT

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

pids=()
for entry in "${TRACES[@]}"; do
    subdir="${entry%%|*}"
    filename="${entry##*|}"
    dest_dir="${CPU2006_DIR}"
    [[ "${subdir}" == "cpu2017" ]] && dest_dir="${CPU2017_DIR}"
    download_one "${subdir}" "${filename}" "${dest_dir}" &
    pids+=($!)
done

echo "Launched ${#pids[@]} parallel downloads — waiting..."

failed_jobs=0
for pid in "${pids[@]}"; do
    if ! wait "${pid}"; then
        (( failed_jobs++ )) || true
    fi
done

count=0; skipped=0; failed=0
for entry in "${TRACES[@]}"; do
    filename="${entry##*|}"
    status_file="${STATUS_DIR}/${filename}.status"
    if [[ -f "${status_file}" ]]; then
        case $(cat "${status_file}") in
            ok)   (( count++   )) || true ;;
            skip) (( skipped++ )) || true ;;
            err)  (( failed++  )) || true ;;
        esac
    else
        (( failed++ )) || true
    fi
done

echo ""
echo "============================================="
echo "  Done! downloaded=${count} skipped=${skipped} failed=${failed}"
echo "  Finished: $(date)"
echo ""
echo "  cpu2006/ ($(find "${CPU2006_DIR}" -name '*.xz' | wc -l) files)"
find "${CPU2006_DIR}" -name '*.xz' -printf "  %f\n" | sort
echo ""
echo "  cpu2017/ ($(find "${CPU2017_DIR}" -name '*.xz' | wc -l) files)"
find "${CPU2017_DIR}" -name '*.xz' -printf "  %f\n" | sort
echo "============================================="
