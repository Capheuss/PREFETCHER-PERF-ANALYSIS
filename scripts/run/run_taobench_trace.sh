#!/bin/bash
# run_taobench_trace.sh
# Full TaoBench trace generation pipeline:
#   1. Starts tao_bench_server under PIN (bbtrace or champsim_tracer)
#   2. Starts tao_bench_client to generate load
#   3. Collects BBVs or generates ChampSim traces
#   4. Cleans up
#
# Usage:
#   # Step 1 - Collect BBVs:
#   bash scripts/run_taobench_trace.sh --mode bbv
#
#   # Step 3 - Generate ChampSim traces (after SimPoint):
#   bash scripts/run_taobench_trace.sh --mode trace
#
# Prerequisites:
#   source scripts/config.sh (with PIN_ROOT and SIMPOINT_SRC set)

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(readlink -f "${SCRIPT_DIR}/../..")"
source "${SCRIPT_DIR}/../config.sh"

# ============================================================
# Configuration
# ============================================================
MODE="bbv"
INTERVAL=200000000
TRACE_LEN=250000000
WARMUP_SECONDS=60           # TaoBench needs longer warmup to load data
PORT=11211
THREADS=16
MEMSIZE=16384               # MB

TAOBENCH_DIR="${REPO_ROOT}/benchmark_binaries/DCPerf/taobench"
SERVER="${TAOBENCH_DIR}/tao_bench_server"
CLIENT="${TAOBENCH_DIR}/tao_bench_client"
CERTS_DIR="${TAOBENCH_DIR}/certs"
DB_ITEMS="${TAOBENCH_DIR}/db_items.json"
LEADER_SIZES="${TAOBENCH_DIR}/leader_sizes.json"

# Parse arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        --mode) MODE="$2"; shift 2 ;;
        --interval) INTERVAL="$2"; shift 2 ;;
        --trace-len) TRACE_LEN="$2"; shift 2 ;;
        --warmup) WARMUP_SECONDS="$2"; shift 2 ;;
        --port) PORT="$2"; shift 2 ;;
        --threads) THREADS="$2"; shift 2 ;;
        --memsize) MEMSIZE="$2"; shift 2 ;;
        *) echo "Unknown option: $1"; exit 1 ;;
    esac
done

# Validate
if ! [ -f "${SERVER}" ]; then
    echo "ERROR: tao_bench_server not found at ${SERVER}"
    echo "Run: bash scripts/setup_taobench.sh"
    exit 1
fi

export LD_LIBRARY_PATH="${TAOBENCH_DIR}/lib:${LD_LIBRARY_PATH:-}"

# Build server command with TLS and extended options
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
    --test-time=300"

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

set TAOBENCH_VECTORS_DIR="${VECTORS_DIR}/BBVs/taobench"
mkdir -p "${TAOBENCH_VECTORS_DIR}"

set TAOBENCH_SIMPOINT_DIR="${VECTORS_DIR}/simpoints/taobench"
mkdir -p "${TAOBENCH_SIMPOINT_DIR}"

set TAOBENCH_WEIGHTS_DIR="${VECTORS_DIR}/weights/taobench"
mkdir -p "${TAOBENCH_WEIGHTS_DIR}"

mkdir -p "${DCPERF_TRACES_DIR}/taobench"

echo "============================================"
echo "  TaoBench Trace Collection (mode: ${MODE})"
echo "  Server: ${SERVER}"
echo "  Client: ${CLIENT}"
echo "  Warmup: ${WARMUP_SECONDS}s"
echo "============================================"

if [ "${MODE}" = "bbv" ]; then
    echo "[1/3] Starting tao_bench_server under PIN (bbtrace)..."
    ${PIN} -t ${BBV_TOOL} \
        -o "${TAOBENCH_VECTORS_DIR}/taobench" \
        -interval "${INTERVAL}" \
        -- ${SERVER_CMD} &
    SERVER_PID=$!

    echo "[2/3] Waiting ${WARMUP_SECONDS}s for server to start and load data..."
    sleep "${WARMUP_SECONDS}"

    echo "[3/3] Starting tao_bench_client to generate load..."
    ${CLIENT_CMD} &
    CLIENT_PID=$!

    echo "BBV collection running. Waiting for server to finish..."
    echo "(Stop with Ctrl+C when sufficient BBV data has been collected)"
    wait "${SERVER_PID}" || true
    SERVER_PID=""

    echo ""
    echo "BBV collection complete."
    echo "Output: ${TAOBENCH_VECTORS_DIR}/taobench.T.0.bb"
    echo ""
    echo "Next step — run SimPoint:"
    echo "  \${SIMPOINT} \\"
    echo "      -loadFVFile ${TAOBENCH_VECTORS_DIR}/taobench.T.0.bb \\"
    echo "      -saveSimpoints ${TAOBENCH_SIMPOINT_DIR}/taobench.T.0.simpoints \\"
    echo "      -saveSimpointWeights ${TAOBENCH_WEIGHTS_DIR}/taobench.T.0.weights \\"
    echo "      -maxK 30"

elif [ "${MODE}" = "trace" ]; then
    if ! [ -f "${TAOBENCH_SIMPOINT_DIR}/taobench.T.0.simpoints" ]; then
        echo "ERROR: SimPoints file not found: ${VECTORS_DIR}/taobench.T.0.simpoints"
        echo "Run SimPoint first, or run with --mode bbv first."
        exit 1
    fi

    echo "Starting client load generator..."
    ${CLIENT_CMD} &
    CLIENT_PID=$!
    sleep "${WARMUP_SECONDS}"

    bash "${SCRIPT_DIR}/../generate_traces.sh" \
        -b taobench \
        -c "${SERVER_CMD}" \
        -i "${INTERVAL}" \
        -t "${TRACE_LEN}"

else
    echo "ERROR: Unknown mode '${MODE}'. Use --mode bbv or --mode trace"
    exit 1
fi
