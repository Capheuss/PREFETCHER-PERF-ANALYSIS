#!/bin/bash
# run_taobench_trace.sh
# Full TaoBench trace generation pipeline:
#   1. Starts tao_bench_server directly under PIN (bbtrace or champsim_tracer)
#   2. Waits for server to fully initialize (port open + settling time)
#   3. Starts tao_bench_client to generate load with retry logic
#   4. Collects BBVs or generates ChampSim traces in a single pass
#   5. Cleans up
#
# Usage:
#   # Step 1 - Collect BBVs:
#   bash scripts/run/run_taobench_trace.sh --mode bbv
#
#   # Step 3 - Generate ChampSim traces (after SimPoint):
#   bash scripts/run/run_taobench_trace.sh --mode trace
#
# Prerequisites:
#   source scripts/config.sh (with PIN_ROOT and SIMPOINT_SRC set)

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../config.sh"

# ============================================================
# Configuration
# ============================================================
MODE="bbv"
INTERVAL=200000000
TRACE_LEN=250000000
WARMUP_SECONDS=120          # seconds to wait after client connects before collecting
BBV_DURATION=600            # seconds to collect BBVs under load
PORT=11211
THREADS=16
MEMSIZE=16384               # MB

TAOBENCH_DIR="${REPO_ROOT}/benchmark_binaries/DCPerf/taobench"
SERVER="${TAOBENCH_DIR}/tao_bench_server"
CLIENT="${TAOBENCH_DIR}/tao_bench_client"
CERTS_DIR="${TAOBENCH_DIR}/certs"
LEADER_SIZES="${TAOBENCH_DIR}/leader_sizes.json"

# Parse arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        --mode)         MODE="$2";            shift 2 ;;
        --interval)     INTERVAL="$2";        shift 2 ;;
        --trace-len)    TRACE_LEN="$2";       shift 2 ;;
        --warmup)       WARMUP_SECONDS="$2";  shift 2 ;;
        --bbv-duration) BBV_DURATION="$2";    shift 2 ;;
        --port)         PORT="$2";            shift 2 ;;
        --threads)      THREADS="$2";         shift 2 ;;
        --memsize)      MEMSIZE="$2";         shift 2 ;;
        *) echo "Unknown option: $1"; exit 1 ;;
    esac
done

# Validate
if ! [ -f "${SERVER}" ]; then
    echo "ERROR: tao_bench_server not found at ${SERVER}"
    echo "Run: bash scripts/setup/setup_taobench.sh"
    exit 1
fi

export LD_LIBRARY_PATH="${TAOBENCH_DIR}/lib:${LD_LIBRARY_PATH:-}"

# Server and client command strings
SERVER_CMD="${SERVER} \
    -c 180000 \
    -u nobody \
    -m ${MEMSIZE} \
    -t ${THREADS} \
    -B binary \
    -p ${PORT} \
    -Z \
    -o lru_crawler,\
tao_it_gen_file=${LEADER_SIZES},\
tao_max_item_size=65536,\
tao_gen_payload=0,\
ssl_chain_cert=${CERTS_DIR}/example.crt,\
ssl_key=${CERTS_DIR}/example.key"

CLIENT_CMD="${CLIENT} \
    -s localhost \
    -p ${PORT} \
    -P memcache_binary \
    --key-pattern=R:R \
    --distinct-client-seed \
    --randomize \
    -R \
    --hide-histogram \
    --expiry-range=1800-1802 \
    --data-size-range=1-1024 \
    --ratio=0:1 \
    --key-minimum=1 \
    --key-maximum=1000000 \
    -t 8 \
    --clients=380 \
    --cert=${CERTS_DIR}/example.crt \
    --key=${CERTS_DIR}/example.key \
    --tls \
    --tls-skip-verify \
    --test-time=3600"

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
mkdir -p "${DCPERF_TRACES_DIR}/taobench"

echo "============================================"
echo "  TaoBench Trace Collection (mode: ${MODE})"
echo "  Server:  ${SERVER}"
echo "  Client:  ${CLIENT}"
echo "  Warmup:  ${WARMUP_SECONDS}s"
echo "============================================"

# ============================================================
# Wait for server port to open — TaoBench loads data on startup
# which takes significant time especially under PIN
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
            echo "  Port bound after ${elapsed}s — waiting 60s for data load to complete..."
            sleep 60
            return 0
        fi
    done
    echo "ERROR: Server port never bound within ${max_wait}s."
    exit 1
}

if [ "${MODE}" = "bbv" ]; then
    # ============================================================
    # BBV Collection
    # ============================================================
    echo "[1/4] Starting tao_bench_server under PIN (bbtrace)..."
    ${PIN} -t "${BBV_TOOL}" \
        -o "${VECTORS_DIR}/BBVs/taobench" \
        -interval "${INTERVAL}" \
        -- ${SERVER_CMD} &
    SERVER_PID=$!

    echo "[2/4] Waiting for server initialization..."
    wait_for_server "${SERVER_PID}"

    echo "[3/4] Starting tao_bench_client to generate load..."
    CLIENT_PID=""
    for attempt in 1 2 3; do
        ${CLIENT_CMD} &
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
    echo "Output: ${VECTORS_DIR}/BBVs/taobench.T.0.bb"
    echo ""
    echo "Next step — run SimPoint:"
    echo "  \${SIMPOINT} \\"
    echo "      -loadFVFile ${VECTORS_DIR}/BBVs/taobench.T.0.bb \\"
    echo "      -saveSimpoints ${VECTORS_DIR}/simpoints/taobench.T.0.simpoints \\"
    echo "      -saveSimpointWeights ${VECTORS_DIR}/weights/taobench.T.0.weights \\"
    echo "      -maxK 5"

elif [ "${MODE}" = "trace" ]; then
    # ============================================================
    # ChampSim Trace Generation — single pass, all simpoints
    # ============================================================
    if ! [ -f "${VECTORS_DIR}/simpoints/taobench.T.0.simpoints" ]; then
        echo "ERROR: SimPoints file not found: ${VECTORS_DIR}/simpoints/taobench.T.0.simpoints"
        echo "Run SimPoint first, or run with --mode bbv first."
        exit 1
    fi

    echo "[1/4] Starting tao_bench_server under PIN (champsim_tracer)..."
    ${PIN} -t "${CHAMPSIM_TRACER}" \
        -simpoints "${VECTORS_DIR}/simpoints/taobench.T.0.simpoints" \
        -weights   "${VECTORS_DIR}/weights/taobench.T.0.weights" \
        -output    "${DCPERF_TRACES_DIR}/taobench" \
        -benchmark "taobench" \
        -trace_len "${TRACE_LEN}" \
        -interval  "${INTERVAL}" \
        -- ${SERVER_CMD} &
    SERVER_PID=$!

    echo "[2/4] Waiting for server initialization..."
    wait_for_server "${SERVER_PID}"

    echo "[3/4] Starting tao_bench_client to generate load..."
    CLIENT_PID=""
    for attempt in 1 2 3; do
        ${CLIENT_CMD} &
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
    echo "All simpoints traced. Compressing trace files..."
    for raw_file in "${DCPERF_TRACES_DIR}/taobench"/*.champsimtrace.xz; do
        [ -f "${raw_file}" ] || continue
        filename=$(basename "${raw_file}")
        raw_unext="${DCPERF_TRACES_DIR}/taobench/${filename%.xz}"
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