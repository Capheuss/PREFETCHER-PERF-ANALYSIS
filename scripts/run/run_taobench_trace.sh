#!/bin/bash
# run_taobench_trace.sh
# Full TaoBench trace generation pipeline:
#   1. Starts tao_bench_server normally, waits for full initialization
#   2. Starts tao_bench_client to generate load
#   3. Attaches PIN to the server via -pid after warmup
#   4. Collects BBVs or generates ChampSim traces
#   5. Cleans up
#
# Usage:
#   bash scripts/run/run_taobench_trace.sh --mode bbv
#   bash scripts/run/run_taobench_trace.sh --mode trace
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
PORT=11211
THREADS=16
MEMSIZE=16384               # MB

TAOBENCH_DIR="${REPO_ROOT}/DCPerf/benchmarks/tao_bench"
SERVER="${TAOBENCH_DIR}/tao_bench_server"
CLIENT="${TAOBENCH_DIR}/tao_bench_client"
CERTS_DIR="${TAOBENCH_DIR}/certs"
LEADER_SIZES="${TAOBENCH_DIR}/leader_sizes.json"
# TaoBench stores deps in cmake FetchContent hash directories under build-folly/
# Some are in installed/, others (e.g. glog) remain in build/ — find all .so dirs
TAOBENCH_FOLLY_LIBS=$(find "${TAOBENCH_DIR}/build-folly" -name "*.so*" -type f 2>/dev/null     | xargs -I{} dirname {} | sort -u | tr '\n' ':' | sed 's/:$//')
TAOBENCH_LIBS="${TAOBENCH_DIR}/build-deps/lib:${TAOBENCH_FOLLY_LIBS}"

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

if ! [ -f "${SERVER}" ]; then
    echo "ERROR: tao_bench_server not found at ${SERVER}"
    echo "Run: bash scripts/setup_benchmark/setup_taobench.sh"
    exit 1
fi

export LD_LIBRARY_PATH="${TAOBENCH_LIBS}:${LD_LIBRARY_PATH:-}"

SERVER_ARGS=(
    -c 180000
    -u nobody
    -m "${MEMSIZE}"
    -t "${THREADS}"
    -B binary
    -p "${PORT}"
    -Z
    -o "lru_crawler,tao_it_gen_file=${LEADER_SIZES},tao_max_item_size=65536,tao_gen_payload=0,ssl_chain_cert=${CERTS_DIR}/example.crt,ssl_key=${CERTS_DIR}/example.key"
)

CLIENT_ARGS=(
    -s localhost
    -p "${PORT}"
    -P memcache_binary
    --key-pattern=R:R
    --distinct-client-seed
    --randomize
    -R
    --hide-histogram
    --expiry-range=1800-1802
    --data-size-range=1-1024
    --ratio=0:1
    --key-minimum=1
    --key-maximum=1000000
    -t 8
    --clients=380
    --cert="${CERTS_DIR}/example.crt"
    --key="${CERTS_DIR}/example.key"
    --tls
    --tls-skip-verify
    --test-time=3600
)

SERVER_PID=""
CLIENT_PID=""
PIN_PID=""

cleanup() {
    echo "Cleaning up..."
    [ -n "${PIN_PID}" ]    && kill "${PIN_PID}"    2>/dev/null || true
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
mkdir -p "${DCPERF_TRACES_DIR}/taobench"

echo "============================================"
echo "  TaoBench Trace Collection (mode: ${MODE})"
echo "  Server:  ${SERVER}"
echo "  Client:  ${CLIENT}"
echo "  Warmup:  ${WARMUP_SECONDS}s"
echo "============================================"

# ============================================================
# Start server and wait for port to open
# ============================================================
echo "[1/4] Starting tao_bench_server..."
"${SERVER}" "${SERVER_ARGS[@]}" &
SERVER_PID=$!

echo "[2/4] Waiting for server port ${PORT} to open..."
PORT_HEX=$(printf "%04X" "${PORT}")
ELAPSED=0
SERVER_READY=0
while [ ${ELAPSED} -lt 300 ]; do
    sleep 5; ELAPSED=$(( ELAPSED + 5 ))
    if ! kill -0 "${SERVER_PID}" 2>/dev/null; then
        echo "ERROR: Server exited during initialization."
        exit 1
    fi
    if grep -q ":${PORT_HEX} " /proc/net/tcp 2>/dev/null; then
        echo "  Port bound after ${ELAPSED}s — waiting 60s for data load to complete..."
        sleep 60
        SERVER_READY=1
        break
    fi
done
if [ "${SERVER_READY}" -eq 0 ]; then
    echo "ERROR: Server port never bound within 300s."
    exit 1
fi

echo "[3/4] Starting tao_bench_client to generate load..."
for attempt in 1 2 3; do
    "${CLIENT}" "${CLIENT_ARGS[@]}" &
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
        -o "${VECTORS_DIR}/BBVs/dcperf_taobench" \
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
    echo "Output: ${VECTORS_DIR}/BBVs/dcperf_taobench.T.0.bb"
    echo ""
    echo "Next step — run SimPoint:"
    echo "  \${SIMPOINT} \\"
    echo "      -loadFVFile ${VECTORS_DIR}/BBVs/dcperf_taobench.T.0.bb \\"
    echo "      -saveSimpoints ${VECTORS_DIR}/simpoints/dcperf_taobench.T.0.simpoints \\"
    echo "      -saveSimpointWeights ${VECTORS_DIR}/weights/dcperf_taobench.T.0.weights \\"
    echo "      -maxK 5"

elif [ "${MODE}" = "trace" ]; then
    # ============================================================
    # ChampSim Trace Generation — attach PIN champsim_tracer
    # ============================================================
    if ! [ -f "${VECTORS_DIR}/simpoints/taobench.T.0.simpoints" ]; then
        echo "ERROR: SimPoints file not found: ${VECTORS_DIR}/simpoints/dcperf_taobench.T.0.simpoints"
        exit 1
    fi

    echo "[4/4] Attaching PIN champsim_tracer to server PID ${SERVER_PID}..."
    ${PIN} -pid "${SERVER_PID}" \
        -t "${CHAMPSIM_TRACER}" \
        -simpoints "${VECTORS_DIR}/simpoints/dcperf_taobench.T.0.simpoints" \
        -weights   "${VECTORS_DIR}/weights/dcperf_taobench.T.0.weights" \
        -output    "${DCPERF_TRACES_DIR}/taobench" \
        -benchmark "taobench" \
        -trace_len "${TRACE_LEN}" \
        -interval  "${INTERVAL}" &
    PIN_PID=$!

    echo "Tracing in progress — waiting for server to finish (PIN exits it when done)..."
    tail --pid="${SERVER_PID}" -f /dev/null 2>/dev/null || true
    SERVER_PID=""
    echo "  Server/PIN exited."

    # Validate simpoint count
    EXPECTED=$(wc -l < "${VECTORS_DIR}/simpoints/dcperf_taobench.T.0.simpoints")
    ACTUAL=$(find "${DCPERF_TRACES_DIR}/taobench" -name "*.champsimtrace.xz" | wc -l)
    echo ""
    if [ "${ACTUAL}" -lt "${EXPECTED}" ]; then
        echo "WARNING: Only ${ACTUAL}/${EXPECTED} simpoints were traced — PIN may have exited early."
    else
        echo "All ${ACTUAL} simpoints traced successfully."
    fi

    echo "Compressing trace files..."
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