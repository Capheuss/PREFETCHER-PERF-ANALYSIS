#!/usr/bin/env bash
# =============================================================================
# download_spectraces.sh
# Submits a SLURM job to download all ChampSim SPEC CPU trace files.
#
# Usage:
#   bash scripts/download_spectraces.sh [output_dir] [-q QUEUE]
#
# Optional:
#   output_dir   directory to download traces into (default: traces/)
#   -q QUEUE     SLURM queue/partition (default: normal)
#
# Example:
#   bash scripts/download_spectraces.sh
#   bash scripts/download_spectraces.sh traces/ -q normal
#
# Prerequisites:
#   - Update scripts/config.sh with your EMAIL
#   - source scripts/config.sh
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ============================================================
# Defaults
# ============================================================
OUTPUT_DIR="${REPO_ROOT:-${SCRIPT_DIR}/..}/traces"
QUEUE="normal"

# ============================================================
# Parse arguments
# ============================================================
while [[ $# -gt 0 ]]; do
    case $1 in
        -q) QUEUE="$2"; shift 2 ;;
        -*) echo "Unknown option: $1"; exit 1 ;;
        *)  OUTPUT_DIR="$1"; shift ;;
    esac
done

# ============================================================
# Validate config.sh has been sourced
# ============================================================
if [ -z "${EMAIL:-}" ]; then
    echo "ERROR: config.sh has not been sourced."
    echo "Update scripts/config.sh with your email, then run:"
    echo "  source scripts/config.sh"
    exit 1
fi

if [ "${EMAIL}" = "your.email@example.com" ]; then
    echo "ERROR: EMAIL is still set to the placeholder in scripts/config.sh."
    echo "Update the EMAIL variable in scripts/config.sh before submitting."
    exit 1
fi

SLURM_SCRIPT="${SCRIPT_DIR}/slurms/download_spectraces.slurm"
if ! [ -f "${SLURM_SCRIPT}" ]; then
    echo "ERROR: SLURM script not found at ${SLURM_SCRIPT}"
    exit 1
fi

mkdir -p "${REPO_ROOT}/job_files"

# ============================================================
# Submit job
# ============================================================
echo "============================================="
echo "  Submitting SPEC Trace Download Job"
echo "  Output dir: ${OUTPUT_DIR}"
echo "  Queue:      ${QUEUE}"
echo "  Email:      ${EMAIL}"
echo "============================================="

JOB_ID=$(sbatch \
    --partition="${QUEUE}" \
    --export=ALL,OUTPUT_DIR="${OUTPUT_DIR}" \
    "${SLURM_SCRIPT}" | awk '{print $NF}')

echo ""
echo "Job submitted successfully!"
echo "  Job ID: ${JOB_ID}"
echo "  Logs:   job_files/SPEC_DWNLD_${JOB_ID}.o"
echo "          job_files/SPEC_DWNLD_${JOB_ID}.e"
echo ""
echo "Monitor with:"
echo "  squeue -j ${JOB_ID}"
echo "  tail -f job_files/SPEC_DWNLD_${JOB_ID}.o"