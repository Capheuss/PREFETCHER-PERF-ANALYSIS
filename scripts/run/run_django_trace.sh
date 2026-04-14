#!/bin/bash
# run_django_trace.sh
# Full Django workload trace generation pipeline:
#   1. Starts Cassandra (requires Java 8 from benchmarks_data/django/jdk8)
#   2. Starts memcached
#   3. Starts uWSGI server under PIN (bbtrace or champsim_tracer)
#   4. Waits for uWSGI port to open
#   5. Starts siege load generator
#   6. Collects BBVs or generates ChampSim traces in a single pass
#   7. Cleans up all services
#
# Usage:
#   # Step 1 - Collect BBVs:
#   bash scripts/run/run_django_trace.sh --mode bbv
#
#   # Step 3 - Generate ChampSim traces (after SimPoint):
#   bash scripts/run/run_django_trace.sh --mode trace
#
# Prerequisites:
#   source scripts/config.sh (with PIN_ROOT and SIMPOINT_SRC set)
#   Django must be installed: bash scripts/setup/setup_django.sh

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../config.sh"

# ============================================================
# Configuration
# ============================================================
MODE="bbv"
INTERVAL=200000000
TRACE_LEN=250000000
CASSANDRA_WARMUP=120        # seconds to wait for Cassandra to start
UWSGI_WARMUP=120            # seconds to wait for uWSGI to reach steady state
BBV_DURATION=600            # seconds to collect BBVs under load

DJANGO_BIN="${REPO_ROOT}/benchmark_binaries/DCPerf/django"
DJANGO_DATA="${REPO_ROOT}/benchmarks_data/django"
DJANGO_SRC="${REPO_ROOT}/DCPerf/benchmarks/django_workload/django-workload/django-workload"

UWSGI="${DJANGO_BIN}/uwsgi"
MEMCACHED="${DJANGO_BIN}/memcached"
SIEGE="${DJANGO_BIN}/siege"
CASSANDRA="${DJANGO_DATA}/apache-cassandra/bin/cassandra"
JAVA8="${DJANGO_DATA}/jdk8/bin/java"

# Parse arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        --mode)             MODE="$2";             shift 2 ;;
        --interval)         INTERVAL="$2";         shift 2 ;;
        --trace-len)        TRACE_LEN="$2";        shift 2 ;;
        --cassandra-warmup) CASSANDRA_WARMUP="$2"; shift 2 ;;
        --uwsgi-warmup)     UWSGI_WARMUP="$2";     shift 2 ;;
        --bbv-duration)     BBV_DURATION="$2";     shift 2 ;;
        *) echo "Unknown option: $1"; exit 1 ;;
    esac
done

# Validate
for bin in "${UWSGI}" "${MEMCACHED}" "${SIEGE}" "${CASSANDRA}" "${JAVA8}"; do
    if ! [ -f "${bin}" ]; then
        echo "ERROR: Required binary not found: ${bin}"
        echo "Run: bash scripts/setup/setup_django.sh"
        exit 1
    fi
done

if ! [ -d "${DJANGO_SRC}" ]; then
    echo "ERROR: Django source not found at ${DJANGO_SRC}"
    echo "Run: bash scripts/setup/setup_django.sh"
    exit 1
fi

export JAVA_HOME="${DJANGO_DATA}/jdk8"
export PATH="${JAVA_HOME}/bin:${PATH}"
export LD_LIBRARY_PATH="${DJANGO_BIN}/lib:${LD_LIBRARY_PATH:-}"

CASSANDRA_PID=""
MEMCACHED_PID=""
UWSGI_PID=""
SIEGE_PID=""

cleanup() {
    echo "Cleaning up services..."
    [ -n "${SIEGE_PID}" ]     && kill "${SIEGE_PID}"     2>/dev/null || true
    [ -n "${UWSGI_PID}" ]     && kill "${UWSGI_PID}"     2>/dev/null || true
    [ -n "${MEMCACHED_PID}" ] && kill "${MEMCACHED_PID}" 2>/dev/null || true
    [ -n "${CASSANDRA_PID}" ] && kill "${CASSANDRA_PID}" 2>/dev/null || true
    wait 2>/dev/null || true
    echo "All services stopped."
}
trap cleanup EXIT

mkdir -p "${VECTORS_DIR}/BBVs"
mkdir -p "${VECTORS_DIR}/simpoints"
mkdir -p "${VECTORS_DIR}/weights"
mkdir -p "${DCPERF_TRACES_DIR}/django"

echo "============================================"
echo "  Django Trace Collection (mode: ${MODE})"
echo "  uWSGI:     ${UWSGI}"
echo "  Cassandra: ${CASSANDRA}"
echo "  memcached: ${MEMCACHED}"
echo "  siege:     ${SIEGE}"
echo "============================================"

# ============================================================
# Start Cassandra and memcached (required for both modes)
# ============================================================
echo "[1/6] Starting Cassandra..."
CASSANDRA_DATA="${DJANGO_DATA}/cassandra_data"
mkdir -p "${CASSANDRA_DATA}"/{commitlog,data,saved_caches,hints}

HOST_IP=$(hostname -i | awk '{print $1}')
CASSANDRA_YAML="${DJANGO_DATA}/apache-cassandra/conf/cassandra.yaml"
sed "s/__HOST_IP__/${HOST_IP}/g" < "${CASSANDRA_YAML}.template" > "${CASSANDRA_YAML}.tmp"
sed "s/__CONCUR_WRITES__/128/g" < "${CASSANDRA_YAML}.tmp" > "${CASSANDRA_YAML}"
rm -f "${CASSANDRA_YAML}.tmp"

"${CASSANDRA}" -R -f &
CASSANDRA_PID=$!

echo "Waiting up to ${CASSANDRA_WARMUP}s for Cassandra to start..."
RETRIES=${CASSANDRA_WARMUP}
while ! nc -z localhost 9042 2>/dev/null; do
    sleep 1
    RETRIES=$(( RETRIES - 1 ))
    if [ ${RETRIES} -le 0 ]; then
        echo "ERROR: Cassandra failed to start within ${CASSANDRA_WARMUP}s"
        exit 1
    fi
done
echo "Cassandra is ready."

echo "[2/6] Starting memcached..."
"${MEMCACHED}" -d -p 11211 -m 5120 -u "$(whoami)"
sleep 2
MEMCACHED_PID=$(pgrep -f "${MEMCACHED}" | head -1)

echo "[3/6] Setting up Django database..."
cd "${DJANGO_SRC}"
source venv/bin/activate
export LD_LIBRARY_PATH="${DJANGO_BIN}/lib:${LD_LIBRARY_PATH:-}"
DJANGO_SETTINGS_MODULE=cluster_settings venv/bin/django-admin flush --noinput
DJANGO_SETTINGS_MODULE=cluster_settings venv/bin/django-admin setup
deactivate
cd "${REPO_ROOT}"

if [ "${MODE}" = "bbv" ]; then
    # ============================================================
    # BBV Collection
    # ============================================================
    echo "[4/6] Starting uWSGI under PIN (bbtrace)..."
    ${PIN} -t "${BBV_TOOL}" \
        -o "${VECTORS_DIR}/BBVs/django" \
        -interval "${INTERVAL}" \
        -- "${UWSGI}" \
            --ini "${DJANGO_BIN}/uwsgi.ini" \
            --workers "$(nproc)" &
    UWSGI_PID=$!

    echo "[5/6] Waiting for uWSGI to start..."
    PORT_HEX=$(printf "%04X" 8000)
    ELAPSED=0
    while [ ${ELAPSED} -lt 120 ]; do
        sleep 5; ELAPSED=$(( ELAPSED + 5 ))
        if ! kill -0 "${UWSGI_PID}" 2>/dev/null; then
            echo "ERROR: uWSGI exited during startup."
            exit 1
        fi
        if grep -q ":${PORT_HEX} " /proc/net/tcp 2>/dev/null; then
            echo "  uWSGI ready after ${ELAPSED}s."
            break
        fi
    done

    echo "[6/6] Starting siege load generator..."
    "${SIEGE}" -c 100 -d 1 http://localhost:8000/ &
    SIEGE_PID=$!

    echo "Waiting ${UWSGI_WARMUP}s for steady state, then collecting BBVs for ${BBV_DURATION}s..."
    sleep "${UWSGI_WARMUP}"

    echo "BBV collection running for ${BBV_DURATION}s under load..."
    sleep "${BBV_DURATION}"

    echo "BBV collection duration reached — stopping uWSGI..."
    kill "${UWSGI_PID}" 2>/dev/null || true
    wait "${UWSGI_PID}" 2>/dev/null || true
    UWSGI_PID=""

    echo ""
    echo "BBV collection complete."
    echo "Output: ${VECTORS_DIR}/BBVs/django.T.0.bb"
    echo ""
    echo "Next step — run SimPoint:"
    echo "  \${SIMPOINT} \\"
    echo "      -loadFVFile ${VECTORS_DIR}/BBVs/django.T.0.bb \\"
    echo "      -saveSimpoints ${VECTORS_DIR}/simpoints/django.T.0.simpoints \\"
    echo "      -saveSimpointWeights ${VECTORS_DIR}/weights/django.T.0.weights \\"
    echo "      -maxK 5"

elif [ "${MODE}" = "trace" ]; then
    # ============================================================
    # ChampSim Trace Generation — single pass, all simpoints
    # ============================================================
    if ! [ -f "${VECTORS_DIR}/simpoints/django.T.0.simpoints" ]; then
        echo "ERROR: SimPoints file not found: ${VECTORS_DIR}/simpoints/django.T.0.simpoints"
        echo "Run SimPoint first, or run with --mode bbv first."
        exit 1
    fi

    echo "[4/6] Starting uWSGI under PIN (champsim_tracer)..."
    ${PIN} -t "${CHAMPSIM_TRACER}" \
        -simpoints "${VECTORS_DIR}/simpoints/django.T.0.simpoints" \
        -weights   "${VECTORS_DIR}/weights/django.T.0.weights" \
        -output    "${DCPERF_TRACES_DIR}/django" \
        -benchmark "django" \
        -trace_len "${TRACE_LEN}" \
        -interval  "${INTERVAL}" \
        -- "${UWSGI}" \
            --ini "${DJANGO_BIN}/uwsgi.ini" \
            --workers "$(nproc)" &
    UWSGI_PID=$!

    echo "[5/6] Waiting for uWSGI to start..."
    PORT_HEX=$(printf "%04X" 8000)
    ELAPSED=0
    while [ ${ELAPSED} -lt 120 ]; do
        sleep 5; ELAPSED=$(( ELAPSED + 5 ))
        if ! kill -0 "${UWSGI_PID}" 2>/dev/null; then
            echo "ERROR: uWSGI exited during startup."
            exit 1
        fi
        if grep -q ":${PORT_HEX} " /proc/net/tcp 2>/dev/null; then
            echo "  uWSGI ready after ${ELAPSED}s."
            break
        fi
    done

    echo "[6/6] Starting siege load generator..."
    "${SIEGE}" -c 100 -d 1 http://localhost:8000/ &
    SIEGE_PID=$!

    echo "Waiting ${UWSGI_WARMUP}s for steady state, then tracing all simpoints..."
    sleep "${UWSGI_WARMUP}"

    echo "Tracing in progress — waiting for PIN to detach..."
    # Poll until PIN detaches. We detect detach by checking whether the
    # pintool is still loaded in the server's memory map. During inter-simpoint
    # gaps the tracer is counting but not writing — file size checks would give
    # false positives, so we check /proc instead.
    while true; do
        sleep 5
        # Server exited on its own
        if ! kill -0 "${UWSGI_PID}" 2>/dev/null; then
            echo "Server exited — tracing complete."
            SERVER_PID=""
            break
        fi
        # Check if champsim_tracer.so is still mapped in the server process.
        # Once PIN_Detach() completes the .so disappears from /proc/<pid>/maps.
        if ! grep -q "champsim_tracer" /proc/${UWSGI_PID}/maps 2>/dev/null; then
            echo "PIN has detached from server. Stopping server."
            kill "${UWSGI_PID}" 2>/dev/null || true
            wait "${UWSGI_PID}" 2>/dev/null || true
            SERVER_PID=""
            break
        fi
    done

    echo ""
    echo "All simpoints traced. Compressing trace files..."
    for raw_file in "${DCPERF_TRACES_DIR}/django"/*.champsimtrace.xz; do
        [ -f "${raw_file}" ] || continue
        filename=$(basename "${raw_file}")
        raw_unext="${DCPERF_TRACES_DIR}/django/${filename%.xz}"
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