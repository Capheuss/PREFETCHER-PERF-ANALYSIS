#!/bin/bash
# run_feedsim_trace.sh
# Full FeedSim trace generation pipeline:
#   1. Starts LeafNodeRank server under PIN (bbtrace or champsim_tracer)
#   2. Starts DriverNodeRank client to generate load
#   3. Waits for warmup, then collects BBVs or traces
#   4. Cleans up
#
# Usage:
#   # Step 1 - Collect BBVs:
#   bash scripts/run_feedsim_trace.sh --mode bbv
#
#   # Step 3 - Generate ChampSim traces (after SimPoint):
#   bash scripts/run_feedsim_trace.sh --mode trace
#
# Prerequisites:
#   source scripts/config.sh (with PIN_ROOT and SIMPOINT_SRC set)

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../config.sh"

# ============================================================
# Configuration
# ============================================================
MODE="bbv"                  # bbv or trace
INTERVAL=100000000          # BBV interval size
TRACE_LEN=50000000          # ChampSim trace length per simpoint
WARMUP_SECONDS=30           # seconds to warm up before tracing
BBV_DURATION=600            # seconds to collect BBVs before stopping (batch mode)
PORT=11222
THREADS=48
CPU_THREADS=32
CLIENT_THREADS=8
CLIENT_CONNECTIONS=4

FEEDSIM_DIR="${REPO_ROOT}/benchmark_binaries/DCPerf/feedsim"
SERVER="${FEEDSIM_DIR}/LeafNodeRank"
CLIENT="${FEEDSIM_DIR}/DriverNodeRank"

# Parse arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        --mode) MODE="$2"; shift 2 ;;
        --interval) INTERVAL="$2"; shift 2 ;;
        --trace-len) TRACE_LEN="$2"; shift 2 ;;
        --warmup) WARMUP_SECONDS="$2"; shift 2 ;;
        --port) PORT="$2"; shift 2 ;;
        --bbv-duration) BBV_DURATION="$2"; shift 2 ;;
        *) echo "Unknown option: $1"; exit 1 ;;
    esac
done

# Validate
if ! [ -f "${SERVER}" ]; then
    echo "ERROR: LeafNodeRank not found at ${SERVER}"
    echo "Run: bash scripts/setup_feedsim.sh"
    exit 1
fi

export LD_LIBRARY_PATH="${FEEDSIM_DIR}/lib:${LD_LIBRARY_PATH:-}"

SERVER_PID=""
CLIENT_PID=""

cleanup() {
    echo "Cleaning up..."
    [ -n "${CLIENT_PID}" ] && kill "${CLIENT_PID}" 2>/dev/null || true
    [ -n "${SERVER_PID}" ] && kill "${SERVER_PID}" 2>/dev/null || true
    wait 2>/dev/null || true
    echo "Done."
}
trap cleanup EXIT

mkdir -p "${VECTORS_DIR}/BBVs/feedsim"
mkdir -p "${DCPERF_TRACES_DIR}/feedsim"

echo "============================================"
echo "  FeedSim Trace Collection (mode: ${MODE})"
echo "  Server: ${SERVER}"
echo "  Client: ${CLIENT}"
echo "  Warmup: ${WARMUP_SECONDS}s"
echo "============================================"

if [ "${MODE}" = "bbv" ]; then
    # ============================================================
    # BBV Collection
    # ============================================================
    echo "[1/3] Starting LeafNodeRank under PIN (bbtrace)..."
    ${PIN} -t ${BBV_TOOL} \
        -o "${VECTORS_DIR}/BBVs/feedsim/feedsim" \
        -interval "${INTERVAL}" \
        -- "${SERVER}" \
            --port="${PORT}" \
            --threads="${THREADS}" \
            --cpu_threads="${CPU_THREADS}" &
    SERVER_PID=$!

    echo "[2/3] Waiting ${WARMUP_SECONDS}s for server to start..."
    sleep "${WARMUP_SECONDS}"

    echo "[3/3] Starting DriverNodeRank client to generate load..."
    "${CLIENT}" \
        --server "127.0.0.1:${PORT}" \
        --threads="${CLIENT_THREADS}" \
        --connections="${CLIENT_CONNECTIONS}" &
    CLIENT_PID=$!

    echo "BBV collection running for ${BBV_DURATION}s under load..."
    sleep "${BBV_DURATION}"
    echo "BBV collection duration reached — stopping server..."
    kill "${SERVER_PID}" 2>/dev/null || true
    wait "${SERVER_PID}" 2>/dev/null || true
    SERVER_PID=""

    echo ""
    echo "BBV collection complete."
    echo "Output: ${VECTORS_DIR}/BBVs/feedsim/feedsim.T.0.bb"
    echo ""
    echo "Next step — run SimPoint:"
    echo "  \${SIMPOINT} \\"
    echo "      -loadFVFile ${VECTORS_DIR}/BBVs/feedsim/feedsim.T.0.bb \\"
    echo "      -saveSimpoints ${VECTORS_DIR}/simpoints/feedsim/feedsim.T.0.simpoints \\"
    echo "      -saveSimpointWeights ${VECTORS_DIR}/weights/feedsim/feedsim.T.0.weights \\"
    echo "      -maxK 30"

elif [ "${MODE}" = "trace" ]; then
    # ============================================================
    # ChampSim Trace Generation
    # ============================================================
    if ! [ -f "${VECTORS_DIR}/simpoints/feedsim/feedsim.T.0.simpoints" ]; then
        echo "ERROR: SimPoints file not found: ${VECTORS_DIR}/simpoints/feedsim/feedsim.T.0.simpoints"
        echo "Run SimPoint first, or run with --mode bbv first."
        exit 1
    fi

    echo "Generating ChampSim traces for each simulation point..."
    echo "Starting client load generator first..."

    # Start client in background for load generation during tracing
    "${CLIENT}" \
        --server "127.0.0.1:${PORT}" \
        --threads="${CLIENT_THREADS}" \
        --connections="${CLIENT_CONNECTIONS}" &
    CLIENT_PID=$!

    bash "${SCRIPT_DIR}/run_champsim_traces.sh" \
        -b feedsim \
        -c "${SERVER} --port=${PORT} --threads=${THREADS} --cpu_threads=${CPU_THREADS}" \
        -i "${INTERVAL}" \
        -t "${TRACE_LEN}"

else
    echo "ERROR: Unknown mode '${MODE}'. Use --mode bbv or --mode trace"
    exit 1
fi