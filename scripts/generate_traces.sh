#!/bin/bash
# generate_traces.sh
# User-facing entry point for ChampSim trace generation.
# Validates inputs and submits generate_traces.slurm to the SLURM scheduler.
#
# Usage:
#   bash scripts/generate_traces.sh -b <benchmark> [options]
#
# Required:
#   -b BENCHMARK    benchmark name (feedsim, taobench, or django)
#
# Optional:
#   -q QUEUE        SLURM queue/partition (default: skx, use skx-dev for testing)
#   -i INTERVAL     BBV interval size in instructions (default: 200000000)
#   -t TRACE_LEN    instructions to trace per simpoint (default: 250000000)
#   -w WARMUP       seconds to wait for server warmup (default: 60)
#   -k MAXK         max number of SimPoint clusters (default: 30)
#   -d BBV_DURATION seconds to collect BBVs in batch mode (default: 300)
#
# Example:
#   bash scripts/generate_traces.sh -b feedsim
#   bash scripts/generate_traces.sh -b taobench -q skx-dev -i 100000000
#
# Prerequisites:
#   - Update scripts/config.sh with your PIN_ROOT, SIMPOINT_SRC, and EMAIL
#   - source scripts/config.sh

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/config.sh"
# ============================================================
# Defaults
# ============================================================
BENCHMARK=""
QUEUE="spr"
INTERVAL=200000000
TRACE_LEN=250000000
WARMUP=60
MAXK=3
BBV_DURATION=9000

# ============================================================
# Parse arguments
# ============================================================
usage() {
    echo "Usage: bash scripts/generate_traces.sh -b <benchmark> [options]"
    echo ""
    echo "Required:"
    echo "  -b BENCHMARK    benchmark name (feedsim, taobench, django)"
    echo ""
    echo "Optional:"
    echo "  -q QUEUE        SLURM queue (default: skx, use skx-dev for testing)"
    echo "  -i INTERVAL     BBV interval size (default: 200000000)"
    echo "  -t TRACE_LEN    instructions to trace per simpoint (default: 250000000)"
    echo "  -w WARMUP       server warmup seconds (default: 60)"
    echo "  -k MAXK         max SimPoint clusters (default: 30)"
    echo "  -d BBV_DURATION seconds to run BBV collection (default: 3600)"
    exit 1
}

while getopts "b:q:i:t:w:k:d:h" opt; do
    case $opt in
        b) BENCHMARK="${OPTARG}" ;;
        q) QUEUE="${OPTARG}" ;;
        i) INTERVAL="${OPTARG}" ;;
        t) TRACE_LEN="${OPTARG}" ;;
        w) WARMUP="${OPTARG}" ;;
        k) MAXK="${OPTARG}" ;;
        d) BBV_DURATION="${OPTARG}" ;;
        h) usage ;;
        *) usage ;;
    esac
done

# ============================================================
# Validate benchmark
# ============================================================
if [ -z "${BENCHMARK}" ]; then
    echo "ERROR: -b BENCHMARK is required."
    usage
fi

case "${BENCHMARK}" in
    feedsim|taobench|django) ;;
    *) echo "ERROR: BENCHMARK must be feedsim, taobench, or django. Got: ${BENCHMARK}"; exit 1 ;;
esac

# ============================================================
# Validate config.sh has been sourced
# ============================================================
if [ -z "${PIN:-}" ] || [ -z "${EMAIL:-}" ]; then
    echo "ERROR: config.sh has not been sourced."
    echo "Update scripts/config.sh with your paths and email, then run:"
    echo "  source scripts/config.sh"
    exit 1
fi

if [ "${EMAIL}" = "your.email@example.com" ]; then
    echo "ERROR: EMAIL is still set to the placeholder in scripts/config.sh."
    echo "Update the EMAIL variable in scripts/config.sh before submitting."
    exit 1
fi

# ============================================================
# Validate slurm script exists
# ============================================================
SLURM_SCRIPT="${SCRIPT_DIR}/slurms/generate_traces.slurm"
if ! [ -f "${SLURM_SCRIPT}" ]; then
    echo "ERROR: SLURM script not found at ${SLURM_SCRIPT}"
    exit 1
fi

# ============================================================
# Submit job
# ============================================================
echo "============================================"
echo "  Submitting ChampSim Trace Generation Job"
echo "  Benchmark: ${BENCHMARK}"
echo "  Queue:     ${QUEUE}"
echo "  Interval:  ${INTERVAL}"
echo "  TraceLEN:  ${TRACE_LEN}"
echo "  Warmup:    ${WARMUP}s"
echo "  MaxK:      ${MAXK}"
echo "  Email:     ${EMAIL}"
echo "============================================"

JOB_ID=$(sbatch \
    --partition="${QUEUE}" \
    --export=ALL,BENCHMARK="${BENCHMARK}",INTERVAL="${INTERVAL}",TRACE_LEN="${TRACE_LEN}",WARMUP="${WARMUP}",MAXK="${MAXK}",BBV_DURATION="${BBV_DURATION}" \
    --job-name="GEN_${BENCHMARK}" \
    --error="job_files/trace_${BENCHMARK}_%j.e" \
    --output="job_files/trace_${BENCHMARK}_%j.o" \
    --mail-user="${EMAIL}" \
    "${SLURM_SCRIPT}" | grep "Submitted batch job" | awk '{print $NF}')

echo ""
echo "Job submitted successfully!"
echo "  Job ID:  ${JOB_ID}"
echo "  Logs:    job_files/trace_${BENCHMARK}_${JOB_ID}.o"
echo "           job_files/trace_${BENCHMARK}_${JOB_ID}.e"
echo ""
echo "Monitor with:"
echo "  squeue -j ${JOB_ID}"
echo "  tail -f job_files/trace_${BENCHMARK}_${JOB_ID}.o"