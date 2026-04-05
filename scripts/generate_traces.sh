#!/bin/bash
# generate_traces.sh
# Generates ChampSim traces for a DCPerf benchmark using SimPoint output.
#
# Workflow:
#   1. Reads .simpoints and .weights files from SimPoint output
#   2. Computes skip (-s) and trace (-t) values for each simulation point
#   3. Runs champsim_tracer.so once per simulation point
#
# Usage:
#   bash scripts/generate_traces.sh -b <benchmark> -c <command> [options]
#
# Required:
#   -b BENCHMARK    benchmark name (feedsim, taobench, django)
#   -c COMMAND      full command to run the benchmark binary (quoted)
#
# Optional:
#   -i INTERVAL     instruction interval size used during BBV collection (default: 100000000)
#   -t TRACE_LEN    instructions to trace per simulation point (default: 50000000)
#   -s SIMPOINTS    path to .simpoints file (default: vectors/<benchmark>.T.0.simpoints)
#   -w WEIGHTS      path to .weights file (default: vectors/<benchmark>.T.0.weights)
#   -o OUTPUT_DIR   output directory for traces (default: traces/dcperf/<benchmark>)
#   -n NUM_THREADS  number of parallel trace jobs (default: 1)
#
# Example:
#   source scripts/config.sh
#   bash scripts/generate_traces.sh \
#       -b feedsim \
#       -c "${FEEDSIM_SERVER} --port=11222 --threads=48 --cpu_threads=32"
#
# Prerequisites:
#   - source scripts/config.sh (sets PIN, CHAMPSIM_TRACER, VECTORS_DIR, TRACES_DIR)
#   - SimPoint must have been run to produce .simpoints and .weights files

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(readlink -f "${SCRIPT_DIR}/..")"

# ============================================================
# Defaults
# ============================================================
BENCHMARK=""
COMMAND=""
INTERVAL=100000000
TRACE_LEN=50000000
SIMPOINTS_FILE=""
WEIGHTS_FILE=""
OUTPUT_DIR=""
NUM_THREADS=1

# ============================================================
# Parse arguments
# ============================================================
usage() {
    echo "Usage: bash scripts/generate_traces.sh -b <benchmark> -c <command> [options]"
    echo ""
    echo "Required:"
    echo "  -b BENCHMARK    benchmark name (feedsim, taobench, django)"
    echo "  -c COMMAND      full command to run the benchmark binary (quoted)"
    echo ""
    echo "Optional:"
    echo "  -i INTERVAL     interval size used during BBV collection (default: 100000000)"
    echo "  -t TRACE_LEN    instructions to trace per simpoint (default: 50000000)"
    echo "  -s SIMPOINTS    path to .simpoints file"
    echo "  -w WEIGHTS      path to .weights file"
    echo "  -o OUTPUT_DIR   output directory for traces"
    echo "  -n NUM_THREADS  parallel trace jobs (default: 1)"
    exit 1
}

while getopts "b:c:i:t:s:w:o:n:h" opt; do
    case $opt in
        b) BENCHMARK="${OPTARG}" ;;
        c) COMMAND="${OPTARG}" ;;
        i) INTERVAL="${OPTARG}" ;;
        t) TRACE_LEN="${OPTARG}" ;;
        s) SIMPOINTS_FILE="${OPTARG}" ;;
        w) WEIGHTS_FILE="${OPTARG}" ;;
        o) OUTPUT_DIR="${OPTARG}" ;;
        n) NUM_THREADS="${OPTARG}" ;;
        h) usage ;;
        *) usage ;;
    esac
done

if [ -z "${BENCHMARK}" ] || [ -z "${COMMAND}" ]; then
    echo "ERROR: -b and -c are required."
    usage
fi

# ============================================================
# Validate environment
# ============================================================
if [ -z "${PIN:-}" ] || [ -z "${CHAMPSIM_TRACER:-}" ]; then
    echo "ERROR: PIN and CHAMPSIM_TRACER not set."
    echo "Run: source scripts/config.sh"
    exit 1
fi

if ! [ -f "${PIN}" ]; then
    echo "ERROR: PIN not found at ${PIN}"
    exit 1
fi

if ! [ -f "${CHAMPSIM_TRACER}" ]; then
    echo "ERROR: ChampSim tracer not found at ${CHAMPSIM_TRACER}"
    exit 1
fi

# ============================================================
# Set default paths
# ============================================================
VECTORS_DIR="${VECTORS_DIR:-${REPO_ROOT}/vectors}"
TRACES_DIR_BASE="${TRACES_DIR:-${REPO_ROOT}/traces/dcperf}"

[ -z "${SIMPOINTS_FILE}" ] && SIMPOINTS_FILE="${VECTORS_DIR}/${BENCHMARK}.T.0.simpoints"
[ -z "${WEIGHTS_FILE}" ]   && WEIGHTS_FILE="${VECTORS_DIR}/${BENCHMARK}.T.0.weights"
[ -z "${OUTPUT_DIR}" ]     && OUTPUT_DIR="${TRACES_DIR_BASE}/${BENCHMARK}"

# ============================================================
# Validate SimPoint files
# ============================================================
if ! [ -f "${SIMPOINTS_FILE}" ]; then
    echo "ERROR: SimPoints file not found: ${SIMPOINTS_FILE}"
    echo "Run SimPoint first:"
    echo "  \${SIMPOINT} -loadFVFile ${VECTORS_DIR}/${BENCHMARK}.T.0.bb \\"
    echo "      -saveSimpoints ${SIMPOINTS_FILE} \\"
    echo "      -saveSimpointWeights ${WEIGHTS_FILE} -maxK 30"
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
echo "  Weights:    ${WEIGHTS_FILE}"
echo "  Output:     ${OUTPUT_DIR}"
echo "============================================"
echo ""

# ============================================================
# Parse simpoints file and generate traces
# ============================================================
# .simpoints format: <simpoint_index> <cluster_id>
# skip = simpoint_index * interval_size
# Each line: "simpoint_number cluster_id"

PIDS=()
SP_NUM=0

while IFS=' ' read -r sp_index cluster_id; do
    # Skip empty lines or comments
    [[ -z "${sp_index}" || "${sp_index}" == \#* ]] && continue

    SKIP=$(( sp_index * INTERVAL ))
    TRACE_OUT="${OUTPUT_DIR}/${BENCHMARK}_sp${SP_NUM}_cluster${cluster_id}.champsim.xz"

    # Get weight for this simulation point
    WEIGHT=$(awk -v idx="${SP_NUM}" 'NR==idx+1{print $1}' "${WEIGHTS_FILE}")

    echo "[SP ${SP_NUM}] cluster=${cluster_id} skip=${SKIP} trace_len=${TRACE_LEN} weight=${WEIGHT}"
    echo "  Output: ${TRACE_OUT}"

    # Run champsim_tracer for this simulation point
    ${PIN} -t "${CHAMPSIM_TRACER}" \
        -o "${TRACE_OUT}" \
        -s "${SKIP}" \
        -t "${TRACE_LEN}" \
        -- ${COMMAND} &

    PIDS+=($!)
    SP_NUM=$(( SP_NUM + 1 ))

    # Throttle parallel jobs
    if [ "${#PIDS[@]}" -ge "${NUM_THREADS}" ]; then
        for pid in "${PIDS[@]}"; do
            wait "${pid}"
        done
        PIDS=()
    fi

done < "${SIMPOINTS_FILE}"

# Wait for any remaining jobs
for pid in "${PIDS[@]}"; do
    wait "${pid}"
done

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
    TRACE_OUT="${OUTPUT_DIR}/${BENCHMARK}_sp${SP_NUM}_cluster${cluster_id}.champsim.xz"
    echo "    SP${SP_NUM}: skip=$(( sp_index * INTERVAL )) weight=${WEIGHT} -> $(basename ${TRACE_OUT})"
    SP_NUM=$(( SP_NUM + 1 ))
done < "${SIMPOINTS_FILE}"
echo "============================================"
