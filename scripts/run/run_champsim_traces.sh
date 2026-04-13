#!/bin/bash
# run_champsim_traces.sh
# Internal script called by run_*_trace.sh scripts in --mode trace.
# Reads SimPoint output, computes skip values, and runs champsim_tracer.so
# once per simulation point.
#
# Do NOT call this directly — use run_feedsim_trace.sh, run_taobench_trace.sh,
# or run_django_trace.sh with --mode trace.
#
# Usage (internal):
#   bash scripts/run/run_champsim_traces.sh \
#       -b feedsim \
#       -c "<server command>" \
#       -i <interval> \
#       -t <trace_len>
#
# Prerequisites:
#   source scripts/config.sh

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../config.sh"

# ============================================================
# Defaults
# ============================================================
BENCHMARK=""
COMMAND=""
INTERVAL=200000000
TRACE_LEN=250000000
SIMPOINTS_FILE=""
WEIGHTS_FILE=""
OUTPUT_DIR=""

# ============================================================
# Parse arguments
# ============================================================
usage() {
    echo "Usage: bash scripts/run/run_champsim_traces.sh -b <benchmark> -c <command> [options]"
    echo "  -b BENCHMARK    benchmark name"
    echo "  -c COMMAND      full server command"
    echo "  -i INTERVAL     interval size (default: 200000000)"
    echo "  -t TRACE_LEN    instructions to trace per simpoint (default: 250000000)"
    exit 1
}

while getopts "b:c:i:t:h" opt; do
    case $opt in
        b) BENCHMARK="${OPTARG}" ;;
        c) COMMAND="${OPTARG}" ;;
        i) INTERVAL="${OPTARG}" ;;
        t) TRACE_LEN="${OPTARG}" ;;
        h) usage ;;
        *) usage ;;
    esac
done

if [ -z "${BENCHMARK}" ] || [ -z "${COMMAND}" ]; then
    echo "ERROR: -b and -c are required."
    usage
fi

# ============================================================
# Resolve paths
# ============================================================
SIMPOINTS_FILE="${VECTORS_DIR}/simpoints/${BENCHMARK}/${BENCHMARK}.T.0.simpoints"
WEIGHTS_FILE="${VECTORS_DIR}/weights/${BENCHMARK}/${BENCHMARK}.T.0.weights"
OUTPUT_DIR="${DCPERF_TRACES_DIR}/${BENCHMARK}"

if ! [ -f "${SIMPOINTS_FILE}" ]; then
    echo "ERROR: SimPoints file not found: ${SIMPOINTS_FILE}"
    exit 1
fi

if ! [ -f "${WEIGHTS_FILE}" ]; then
    echo "ERROR: Weights file not found: ${WEIGHTS_FILE}"
    exit 1
fi

mkdir -p "${OUTPUT_DIR}"

echo "============================================"
echo "  ChampSim Trace Generation"
echo "  Benchmark:  ${BENCHMARK}"
echo "  Interval:   ${INTERVAL}"
echo "  Trace len:  ${TRACE_LEN}"
echo "  SimPoints:  ${SIMPOINTS_FILE}"
echo "  Output:     ${OUTPUT_DIR}"
echo "============================================"
echo ""

# ============================================================
# Parse simpoints and run tracer once per simpoint
# ============================================================
SP_NUM=0

while IFS=' ' read -r sp_index cluster_id; do
    [[ -z "${sp_index}" || "${sp_index}" == \#* ]] && continue

    SKIP=$(( sp_index * INTERVAL ))
    TRACE_OUT="${OUTPUT_DIR}/${BENCHMARK}_sp${SP_NUM}_cluster${cluster_id}.champsim.xz"
    WEIGHT=$(awk -v idx="${SP_NUM}" 'NR==idx+1{print $1}' "${WEIGHTS_FILE}")

    echo "[SP ${SP_NUM}] cluster=${cluster_id} skip=${SKIP} trace_len=${TRACE_LEN} weight=${WEIGHT}"
    echo "  Output: ${TRACE_OUT}"

    ${PIN} -t "${CHAMPSIM_TRACER}" \
        -o "${TRACE_OUT}" \
        -s "${SKIP}" \
        -t "${TRACE_LEN}" \
        -- ${COMMAND}

    SP_NUM=$(( SP_NUM + 1 ))

done < "${SIMPOINTS_FILE}"

echo ""
echo "============================================"
echo "  Trace generation complete!"
echo "  Generated ${SP_NUM} traces in ${OUTPUT_DIR}/"
echo ""
echo "  Summary:"
SP_NUM=0
while IFS=' ' read -r sp_index cluster_id; do
    [[ -z "${sp_index}" || "${sp_index}" == \#* ]] && continue
    WEIGHT=$(awk -v idx="${SP_NUM}" 'NR==idx+1{print $1}' "${WEIGHTS_FILE}")
    echo "    SP${SP_NUM}: skip=$(( sp_index * INTERVAL )) weight=${WEIGHT} -> ${BENCHMARK}_sp${SP_NUM}_cluster${cluster_id}.champsim.xz"
    SP_NUM=$(( SP_NUM + 1 ))
done < "${SIMPOINTS_FILE}"
echo "============================================"
