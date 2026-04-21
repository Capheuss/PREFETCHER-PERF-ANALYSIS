#!/bin/bash
# run_feedsim_trace.sh
# Full FeedSim trace generation pipeline:
#   1. Starts LeafNodeRank server directly under PIN (bbtrace or champsim_tracer)
#   2. Waits for server to fully initialize and reach steady state
#   3. Starts DriverNodeRank client to generate load
#   4. Collects BBVs or generates ChampSim traces
#   5. Cleans up
#
# NOTE: Unlike Django, the FeedSim server MUST be started under PIN from the
# beginning. PageRank::rank() has a thread-safety bug that is only exposed
# when requests arrive at full (non-PIN) speed. PIN's serialization of thread
# execution prevents the race condition. Attaching PIN after initialization
# does not help because requests arrive too fast before PIN can attach.
#
# Usage:
#   bash scripts/run/run_feedsim_trace.sh --mode bbv
#   bash scripts/run/run_feedsim_trace.sh --mode trace
#
# Prerequisites:
#   source scripts/config.sh

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../config.sh"

# ============================================================
# Configuration
# ============================================================
MODE="bbv"
INTERVAL=200000000
TRACE_LEN=250000000
WARMUP_SECONDS=120
BBV_DURATION=600
PORT=11222
THREADS=48           # thrift serving threads (--threads)
CPU_THREADS=32       # ranking cpu threads (--cpu_threads)
SRV_IO_THREADS=20    # srv_io_threads
CLIENT_THREADS=8     # driver threads
CLIENT_CONNECTIONS=4

FEEDSIM_DIR="${REPO_ROOT}/DCPerf/benchmarks/feedsim"
SERVER="${FEEDSIM_DIR}/src/build/workloads/ranking/LeafNodeRank"
CLIENT="${FEEDSIM_DIR}/src/build/workloads/ranking/DriverNodeRank"
FEEDSIM_LIBS="${FEEDSIM_DIR}/third_party/local/lib:${FEEDSIM_DIR}/third_party/local/lib64:${FEEDSIM_DIR}/third_party/build-deps/lib"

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

if ! [ -f "${SERVER}" ]; then
    echo "ERROR: LeafNodeRank not found at ${SERVER}"
    echo "Run: bash scripts/setup_benchmark/setup_feedsim.sh"
    exit 1
fi

export LD_LIBRARY_PATH="${FEEDSIM_LIBS}:${LD_LIBRARY_PATH:-}"
export MALLOC_CONF="narenas:20,dirty_decay_ms:5000"

SERVER_PID=""
CLIENT_PID=""

cleanup() {
    echo "Cleaning up..."
    [ -n "${CLIENT_PID}" ] && kill "${CLIENT_PID}" 2>/dev/null || true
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
# Wait for server port to open, then wait 60s for full init.
# The 60s is calibrated for PIN-slowed startup — without PIN
# the server initializes much faster but has a thread-safety
# bug in PageRank::rank() that PIN's serialization prevents.
# ============================================================
wait_for_server() {
    local pid=$1
    local max_wait=300
    local elapsed=0
    echo "  Waiting for server port ${PORT} to open..."
    while [ ${elapsed} -lt ${max_wait} ]; do
        sleep 5
        elapsed=$(( elapsed + 5 ))
        if ! kill -0 "${pid}" 2>/dev/null; then
            echo "ERROR: Server exited during initialization."
            exit 1
        fi
        PORT_HEX=$(printf "%04X" "${PORT}")
        if grep -q ":${PORT_HEX} " /proc/net/tcp 2>/dev/null; then
            echo "  Port bound after ${elapsed}s — waiting 90s for full initialization under PIN..."
            sleep 90
            return 0
        fi
    done
    echo "ERROR: Server port never bound within ${max_wait}s."
    exit 1
}

if [ "${MODE}" = "bbv" ]; then
    cd "${FEEDSIM_DIR}/src"
    echo "[1/4] Starting LeafNodeRank server..."
    "${SERVER}" \
        --port="${PORT}" \
        --monitor_port="$((PORT-1000))" \
        --graph_scale=21 \
        --graph_subset=2000000 \
        --threads="${THREADS}" \
        --cpu_threads="${CPU_THREADS}" \
        --timekeeper_threads=2 \
        --io_threads=4 \
        --srv_threads=8 \
        --srv_io_threads="${SRV_IO_THREADS}" \
        --num_objects=2000 \
        --graph_max_iters=1 \
        --noaffinity \
        --min_icache_iterations=1600000 &
    SERVER_PID=$!

    echo "[2/4] Waiting for server initialization..."
    wait_for_server "${SERVER_PID}"

    echo "[3/4] Starting DriverNodeRank client to generate load..."
    CLIENT_PID=""
    for attempt in 1 2 3; do
        "${CLIENT}" \
            --server "0.0.0.0:${PORT}" \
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

    echo "[4/4] Waiting ${WARMUP_SECONDS}s for steady state, then attaching PIN bbtrace..."
    sleep "${WARMUP_SECONDS}"

    echo "Attaching PIN bbtrace to server PID ${SERVER_PID}..."
    ${PIN} -pid "${SERVER_PID}" \
        -t "${BBV_TOOL}" \
        -o "${VECTORS_DIR}/BBVs/dcperf_feedsim" \
        -interval "${INTERVAL}" &
    BBV_PIN_PID=$!

    echo "BBV collection running for ${BBV_DURATION}s under load..."
    sleep "${BBV_DURATION}"

    echo "BBV collection duration reached — stopping..."
    kill "${BBV_PIN_PID}" 2>/dev/null || true
    wait "${BBV_PIN_PID}" 2>/dev/null || true
    kill "${CLIENT_PID}" 2>/dev/null || true
    wait "${CLIENT_PID}" 2>/dev/null || true
    CLIENT_PID=""
    kill "${SERVER_PID}" 2>/dev/null || true
    wait "${SERVER_PID}" 2>/dev/null || true
    SERVER_PID=""

    echo ""
    echo "BBV collection complete."
    echo "Output: ${VECTORS_DIR}/BBVs/dcperf_feedsim.T.0.bb"
    echo ""
    echo "Next step — run SimPoint:"
    echo "  \${SIMPOINT} \\"
    echo "      -loadFVFile ${VECTORS_DIR}/BBVs/dcperf_feedsim.T.0.bb \\"
    echo "      -saveSimpoints ${VECTORS_DIR}/simpoints/dcperf_feedsim.T.0.simpoints \\"
    echo "      -saveSimpointWeights ${VECTORS_DIR}/weights/dcperf_feedsim.T.0.weights \\"
    echo "      -maxK 5"

elif [ "${MODE}" = "trace" ]; then
    if ! [ -f "${VECTORS_DIR}/simpoints/dcperf_feedsim.T.0.simpoints" ]; then
        echo "ERROR: SimPoints file not found: ${VECTORS_DIR}/simpoints/dcperf_feedsim.T.0.simpoints"
        exit 1
    fi

    cd "${FEEDSIM_DIR}/src"
    echo "[1/4] Starting LeafNodeRank server..."
    "${SERVER}" \
        --port="${PORT}" \
        --monitor_port="$((PORT-1000))" \
        --graph_scale=21 \
        --graph_subset=2000000 \
        --threads="${THREADS}" \
        --cpu_threads="${CPU_THREADS}" \
        --timekeeper_threads=2 \
        --io_threads=4 \
        --srv_threads=8 \
        --srv_io_threads="${SRV_IO_THREADS}" \
        --num_objects=2000 \
        --graph_max_iters=1 \
        --noaffinity \
        --min_icache_iterations=1600000 &
    SERVER_PID=$!

    echo "[2/4] Waiting for server initialization..."
    wait_for_server "${SERVER_PID}"

    echo "[3/4] Starting DriverNodeRank client to generate load..."
    CLIENT_PID=""
    for attempt in 1 2 3; do
        "${CLIENT}" \
            --server "0.0.0.0:${PORT}" \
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

    echo "[4/4] Waiting ${WARMUP_SECONDS}s for steady state, then attaching PIN tracer..."
    sleep "${WARMUP_SECONDS}"

    echo "Attaching PIN champsim_tracer to server PID ${SERVER_PID}..."
    ${PIN} -pid "${SERVER_PID}" \
        -t "${CHAMPSIM_TRACER}" \
        -simpoints "${VECTORS_DIR}/simpoints/dcperf_feedsim.T.0.simpoints" \
        -weights   "${VECTORS_DIR}/weights/dcperf_feedsim.T.0.weights" \
        -output    "${DCPERF_TRACES_DIR}/dcperf_feedsim" \
        -benchmark "feedsim" \
        -trace_len "${TRACE_LEN}" \
        -interval  "${INTERVAL}" &
    PIN_PID=$!

    echo "Tracing in progress — waiting for server to finish (PIN exits it when done)..."
    tail --pid="${SERVER_PID}" -f /dev/null 2>/dev/null || true
    SERVER_PID=""

    # Validate simpoint count
    EXPECTED=$(wc -l < "${VECTORS_DIR}/simpoints/dcperf_feedsim.T.0.simpoints")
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