#!/bin/bash
# run_feedsim_trace.sh
# Full FeedSim trace generation pipeline:
#   1. Starts LeafNodeRank server directly under PIN (bbtrace or champsim_tracer)
#   2. Waits for server to fully initialize and reach steady state
#   3. Starts DriverNodeRank client to generate load
#   4. Collects BBVs or generates ChampSim traces
#   5. Cleans up
#
# The server is started under PIN from the beginning. The client is delayed
# until the server has fully initialized (port open + settling time) to avoid
# triggering a segfault in PageRank::rank() from premature requests.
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

FEEDSIM_DIR="${REPO_ROOT}/benchmark_binaries/DCPerf/feedsim"
SERVER="${FEEDSIM_DIR}/LeafNodeRank"
CLIENT="${FEEDSIM_DIR}/DriverNodeRank"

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
    echo "Run: bash scripts/setup/setup_feedsim.sh"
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
# Wait for server to fully initialize before starting client.
# Polls until port is open then waits additional settling time.
# ============================================================
wait_for_server() {
    local pid=$1
    local max_wait=300     # PIN instrumentation slows startup significantly
    local elapsed=0
    echo "  Waiting for server port ${PORT} to open..."
    while [ ${elapsed} -lt ${max_wait} ]; do
        sleep 5
        elapsed=$(( elapsed + 5 ))
        if ! kill -0 "${pid}" 2>/dev/null; then
            echo "ERROR: Server exited during initialization."
            exit 1
        fi
        # Check if port is bound by looking in /proc/net/tcp (works on compute nodes
        # where nc may not be able to connect to localhost from within PIN)
        # Port in /proc/net/tcp is in hex: 11222 decimal = 0x2BD6
        PORT_HEX=$(printf "%04X" "${PORT}")
        if grep -q ":${PORT_HEX} " /proc/net/tcp 2>/dev/null; then
            echo "  Port bound after ${elapsed}s — waiting 60s for full initialization under PIN..."
            sleep 60
            return 0
        fi
    done
    echo "ERROR: Server port never bound within ${max_wait}s."
    exit 1
}

if [ "${MODE}" = "bbv" ]; then
    # ============================================================
    # BBV Collection — server started under PIN (bbtrace)
    # ============================================================
    echo "[1/4] Starting LeafNodeRank under PIN (bbtrace)..."
    ${PIN} -t "${BBV_TOOL}" \
        -o "${VECTORS_DIR}/BBVs/feedsim" \
        -interval "${INTERVAL}" \
        -- "${SERVER}" \
            --port="${PORT}" \
            --threads="${THREADS}" \
            --cpu_threads="${CPU_THREADS}" &
    SERVER_PID=$!

    echo "[2/4] Waiting for server initialization..."
    wait_for_server "${SERVER_PID}"

    echo "[3/4] Starting DriverNodeRank client to generate load..."
    # Retry client connection — server may need a moment after port binds
    CLIENT_PID=""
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

    echo "[4/4] Waiting ${WARMUP_SECONDS}s for steady state, then collecting BBVs for ${BBV_DURATION}s..."
    sleep "${WARMUP_SECONDS}"

    echo "BBV collection running for ${BBV_DURATION}s under load..."
    sleep "${BBV_DURATION}"

    echo "BBV collection duration reached — stopping server..."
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
    # ChampSim Trace Generation — server started under PIN (champsim_tracer)
    # ============================================================
    if ! [ -f "${VECTORS_DIR}/simpoints/feedsim.T.0.simpoints" ]; then
        echo "ERROR: SimPoints file not found: ${VECTORS_DIR}/simpoints/feedsim.T.0.simpoints"
        echo "Run SimPoint first, or run with --mode bbv first."
        exit 1
    fi

    echo "[1/4] Starting LeafNodeRank under PIN (champsim_tracer)..."
    # The tracer is started but doesn't write anything yet — it fast-forwards
    # through instrCount until it hits the first simpoint's skip value.
    # The server needs to be under load for instrCount to advance.

    # Start server under PIN with champsim_tracer, writing to a temp fifo
    echo "[2/4] Waiting for server initialization..."

    # Start server under PIN with champsim_tracer.so
    ${PIN} -t "${CHAMPSIM_TRACER}" \
        -simpoints "${VECTORS_DIR}/simpoints/feedsim.T.0.simpoints" \
        -weights   "${VECTORS_DIR}/weights/feedsim.T.0.weights" \
        -output    "${DCPERF_TRACES_DIR}/feedsim" \
        -benchmark "feedsim" \
        -trace_len "${TRACE_LEN}" \
        -interval  "${INTERVAL}" \
        -- "${SERVER}" \
            --port="${PORT}" \
            --threads="${THREADS}" \
            --cpu_threads="${CPU_THREADS}" &
    SERVER_PID=$!

    wait_for_server "${SERVER_PID}"

    echo "[3/4] Starting DriverNodeRank client to generate load..."
    CLIENT_PID=""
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

    echo "[4/4] Waiting ${WARMUP_SECONDS}s for steady state, then tracing all simpoints..."
    sleep "${WARMUP_SECONDS}"

    echo "Tracing in progress — waiting for PIN to detach..."
    # Poll until PIN detaches. We detect detach by checking whether the
    # pintool is still loaded in the server's memory map. During inter-simpoint
    # gaps the tracer is counting but not writing — file size checks would give
    # false positives, so we check /proc instead.
    while true; do
        sleep 5
        # Server exited on its own
        if ! kill -0 "${SERVER_PID}" 2>/dev/null; then
            echo "Server exited — tracing complete."
            SERVER_PID=""
            break
        fi
        # Check if champsim_tracer.so is still mapped in the server process.
        # Once PIN_Detach() completes the .so disappears from /proc/<pid>/maps.
        if ! grep -q "champsim_tracer" /proc/${SERVER_PID}/maps 2>/dev/null; then
            echo "PIN has detached from server. Stopping server."
            kill "${SERVER_PID}" 2>/dev/null || true
            wait "${SERVER_PID}" 2>/dev/null || true
            SERVER_PID=""
            break
        fi
    done

    echo ""
    echo "All simpoints traced."

    # Compress the raw trace files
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