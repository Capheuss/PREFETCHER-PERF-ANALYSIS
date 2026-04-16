#!/bin/bash
# run_feedsim_trace.sh
# Full FeedSim trace generation pipeline:
#   1. Starts LeafNodeRank server normally, waits for full initialization
#   2. Starts DriverNodeRank client to generate load
#   3. Attaches PIN to the server worker via -pid (same approach as django)
#   4. Collects BBVs or generates ChampSim traces
#   5. Cleans up
#
# PIN is attached after the server fully initializes to avoid capturing
# startup behavior and to ensure consistent conditions between BBV and trace runs.
#
# Usage:
#   # Step 1 - Collect BBVs:
#   bash scripts/run/run_feedsim_trace.sh --mode bbv
#
#   # Step 3 - Generate ChampSim traces (after SimPoint):
#   bash scripts/run/run_feedsim_trace.sh --mode trace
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
INTERVAL=200000000          # BBV interval size
TRACE_LEN=250000000         # ChampSim trace length per simpoint
WARMUP_SECONDS=120          # seconds to wait after client connects before collecting
BBV_DURATION=600            # seconds to collect BBVs under load
PORT=11222
THREADS=48
CPU_THREADS=32
CLIENT_THREADS=8
CLIENT_CONNECTIONS=4

FEEDSIM_DIR="${REPO_ROOT}/DCPerf/benchmarks/feedsim"
SERVER="${FEEDSIM_DIR}/src/build/workloads/ranking/LeafNodeRank"
CLIENT="${FEEDSIM_DIR}/src/build/workloads/ranking/DriverNodeRank"
FEEDSIM_LIBS="${FEEDSIM_DIR}/third_party/local/lib:${FEEDSIM_DIR}/third_party/local/lib64:${FEEDSIM_DIR}/third_party/build-deps/lib"

# Parse arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        --mode)         MODE="$2";            shift 2 ;;
        --interval)     INTERVAL="$2";        shift 2 ;;
        --trace-len)    TRACE_LEN="$2";       shift 2 ;;
        --warmup)       WARMUP_SECONDS="$2";  shift 2 ;;
        --bbv-duration) BBV_DURATION="$2";    shift 2 ;;
        --port)         PORT="$2";            shift 2 ;;
        *) echo "Unknown option: $1"; exit 1 ;;
    esac
done

# Validate
if ! [ -f "${SERVER}" ]; then
    echo "ERROR: LeafNodeRank not found at ${SERVER}"
    echo "Run: bash scripts/setup_benchmark/setup_feedsim.sh"
    exit 1
fi

export LD_LIBRARY_PATH="${FEEDSIM_LIBS}:${LD_LIBRARY_PATH:-}"

SERVER_PID=""
CLIENT_PID=""
PIN_PID=""

cleanup() {
    echo "Cleaning up..."
    [ -n "${CLIENT_PID}" ] && kill "${CLIENT_PID}" 2>/dev/null || true
    [ -n "${PIN_PID}" ]    && kill "${PIN_PID}"    2>/dev/null || true
    [ -n "${SERVER_PID}" ] && kill "${SERVER_PID}" 2>/dev/null || true
    wait "${CLIENT_PID}" 2>/dev/null || true
    wait "${SERVER_PID}" 2>/dev/null || true
    echo "Done."
}
trap cleanup EXIT

mkdir -p "${VECTORS_DIR}/BBVs"
mkdir -p "${VECTORS_DIR}/simpoints"
mkdir -p "${VECTORS_DIR}/weights"
mkdir -p "${DCPERF_TRACES_DIR}/feedsim"

echo "============================================"
echo "  FeedSim Trace Collection (mode: ${MODE})"
echo "  Server:  ${SERVER}"
echo "  Client:  ${CLIENT}"
echo "  Warmup:  ${WARMUP_SECONDS}s"
echo "============================================"

# ============================================================
# Start server normally and wait for port to open
# ============================================================
# FeedSim pipes its initialization output (Generate Time / Build Time lines)
# to a temp log so we can detect when it goes quiet (fully initialized).
FEEDSIM_INIT_LOG=$(mktemp /tmp/feedsim_init_XXXXXX.log)

echo "[1/4] Starting LeafNodeRank server..."
"${SERVER}" \
    --port="${PORT}" \
    --threads="${THREADS}" \
    --cpu_threads="${CPU_THREADS}" > "${FEEDSIM_INIT_LOG}" 2>&1 &
SERVER_PID=$!

echo "[2/4] Waiting for server to fully initialize..."
PORT_HEX=$(printf "%04X" "${PORT}")
ELAPSED=0
SERVER_READY=0
# First wait for port to bind
while [ ${ELAPSED} -lt 300 ]; do
    sleep 5; ELAPSED=$(( ELAPSED + 5 ))
    if ! kill -0 "${SERVER_PID}" 2>/dev/null; then
        echo "ERROR: Server exited during initialization."
        cat "${FEEDSIM_INIT_LOG}" || true
        rm -f "${FEEDSIM_INIT_LOG}"
        exit 1
    fi
    if grep -q ":${PORT_HEX} " /proc/net/tcp 2>/dev/null; then
        echo "  Server port bound after ${ELAPSED}s."
        break
    fi
done
# Now wait for initialization output (Generate Time/Build Time) to go quiet
# This indicates the server has finished pre-building all graph data structures
echo "  Waiting for server initialization output to settle..."
LAST_SIZE=0
QUIET_COUNT=0
while [ ${QUIET_COUNT} -lt 6 ]; do   # 6 x 5s = 30s of quiet = fully ready
    sleep 5
    ELAPSED=$(( ELAPSED + 5 ))
    if ! kill -0 "${SERVER_PID}" 2>/dev/null; then
        echo "ERROR: Server exited during initialization."
        cat "${FEEDSIM_INIT_LOG}" || true
        rm -f "${FEEDSIM_INIT_LOG}"
        exit 1
    fi
    CURRENT_SIZE=$(wc -c < "${FEEDSIM_INIT_LOG}" 2>/dev/null || echo 0)
    if [ "${CURRENT_SIZE}" -eq "${LAST_SIZE}" ]; then
        QUIET_COUNT=$(( QUIET_COUNT + 1 ))
    else
        QUIET_COUNT=0
        LAST_SIZE="${CURRENT_SIZE}"
    fi
    if [ ${ELAPSED} -gt 600 ]; then
        echo "  WARNING: Server still printing after 600s — proceeding anyway."
        break
    fi
done
echo "  Server fully initialized after ${ELAPSED}s."
SERVER_READY=1
rm -f "${FEEDSIM_INIT_LOG}"
if [ "${SERVER_READY}" -eq 0 ]; then
    echo "ERROR: Server port never bound within 300s."
    exit 1
fi

echo "[3/4] Starting DriverNodeRank client to generate load..."
for attempt in 1 2 3; do
    "${CLIENT}" \
        --server "127.0.0.1:${PORT}" \
        --threads="${CLIENT_THREADS}" \
        --connections="${CLIENT_CONNECTIONS}" &
    CLIENT_PID=$!
    sleep 10
    if kill -0 "${CLIENT_PID}" 2>/dev/null; then
        echo "  Client connected on attempt ${attempt}."
        break
    fi
    echo "  Client attempt ${attempt} failed, retrying in 15s..."
    sleep 15
done
if ! kill -0 "${CLIENT_PID}" 2>/dev/null; then
    echo "ERROR: Client failed to connect after 3 attempts."
    exit 1
fi

echo "Waiting ${WARMUP_SECONDS}s for steady state before attaching PIN..."
sleep "${WARMUP_SECONDS}"

if [ "${MODE}" = "bbv" ]; then
    # ============================================================
    # BBV Collection — attach PIN bbtrace to running server
    # ============================================================
    echo "[4/4] Attaching PIN bbtrace to server PID ${SERVER_PID}..."
    ${PIN} -pid "${SERVER_PID}" \
        -t "${BBV_TOOL}" \
        -o "${VECTORS_DIR}/BBVs/feedsim" \
        -interval "${INTERVAL}" &
    PIN_PID=$!

    echo "BBV collection running for ${BBV_DURATION}s under load..."
    sleep "${BBV_DURATION}"

    echo "BBV collection duration reached — stopping..."
    kill "${PIN_PID}" 2>/dev/null || true
    wait "${PIN_PID}" 2>/dev/null || true
    PIN_PID=""
    kill "${CLIENT_PID}" 2>/dev/null || true
    wait "${CLIENT_PID}" 2>/dev/null || true
    CLIENT_PID=""
    kill "${SERVER_PID}" 2>/dev/null || true
    wait "${SERVER_PID}" 2>/dev/null || true
    SERVER_PID=""

    echo ""
    echo "BBV collection complete."
    echo "Output: ${VECTORS_DIR}/BBVs/feedsim.T.0.bb"
    echo ""
    echo "Next step — run SimPoint:"
    echo "  \${SIMPOINT} \\"
    echo "      -loadFVFile ${VECTORS_DIR}/BBVs/feedsim.T.0.bb \\"
    echo "      -saveSimpoints ${VECTORS_DIR}/simpoints/feedsim.T.0.simpoints \\"
    echo "      -saveSimpointWeights ${VECTORS_DIR}/weights/feedsim.T.0.weights \\"
    echo "      -maxK 5"

elif [ "${MODE}" = "trace" ]; then
    # ============================================================
    # ChampSim Trace Generation — attach PIN champsim_tracer to running server
    # ============================================================
    if ! [ -f "${VECTORS_DIR}/simpoints/feedsim.T.0.simpoints" ]; then
        echo "ERROR: SimPoints file not found: ${VECTORS_DIR}/simpoints/feedsim.T.0.simpoints"
        echo "Run SimPoint first, or run with --mode bbv first."
        exit 1
    fi

    echo "[4/4] Attaching PIN champsim_tracer to server PID ${SERVER_PID}..."
    ${PIN} -pid "${SERVER_PID}" \
        -t "${CHAMPSIM_TRACER}" \
        -simpoints "${VECTORS_DIR}/simpoints/feedsim.T.0.simpoints" \
        -weights   "${VECTORS_DIR}/weights/feedsim.T.0.weights" \
        -output    "${DCPERF_TRACES_DIR}/feedsim" \
        -benchmark "feedsim" \
        -trace_len "${TRACE_LEN}" \
        -interval  "${INTERVAL}" &
    PIN_PID=$!

    echo "Tracing in progress — waiting for server to finish (PIN exits it when done)..."
    # Wait for the server process to exit — PIN_ExitApplication kills it when all simpoints done
    tail --pid="${SERVER_PID}" -f /dev/null 2>/dev/null || true
    SERVER_PID=""
    echo "  Server/PIN exited."

    # Validate simpoint count
    EXPECTED=$(wc -l < "${VECTORS_DIR}/simpoints/feedsim.T.0.simpoints")
    ACTUAL=$(find "${DCPERF_TRACES_DIR}/feedsim" -name "*.champsimtrace.xz" | wc -l)
    echo ""
    if [ "${ACTUAL}" -lt "${EXPECTED}" ]; then
        echo "WARNING: Only ${ACTUAL}/${EXPECTED} simpoints were traced — PIN may have exited early."
    else
        echo "All ${ACTUAL} simpoints traced successfully."
    fi

    echo "Compressing trace files..."
    for raw_file in "${DCPERF_TRACES_DIR}/feedsim"/*.champsimtrace.xz; do
        [ -f "${raw_file}" ] || continue
        filename=$(basename "${raw_file}")
        raw_unext="${DCPERF_TRACES_DIR}/feedsim/${filename%.xz}"
        mv "${raw_file}" "${raw_unext}"
        echo "  Compressing ${filename}..."
        xz -T0 "${raw_unext}"
        SIZE=$(du -sh "${raw_unext}.xz" | cut -f1)
        echo "  Done: ${filename} (${SIZE})"
    done

else
    echo "ERROR: Unknown mode '${MODE}'. Use --mode bbv or --mode trace"
    exit 1
fi