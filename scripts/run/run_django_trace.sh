#!/bin/bash
# run_django_trace.sh
# Full Django workload trace generation pipeline:
#   1. Starts Cassandra (requires Java 8 from benchmarks_data/django/jdk8)
#   2. Starts memcached
#   3. Starts uWSGI server under PIN (bbtrace or champsim_tracer)
#   4. Starts siege load generator
#   5. Collects BBVs or generates ChampSim traces
#   6. Cleans up all services
#
# Usage:
#   # Step 1 - Collect BBVs:
#   bash scripts/run_django_trace.sh --mode bbv
#
#   # Step 3 - Generate ChampSim traces (after SimPoint):
#   bash scripts/run_django_trace.sh --mode trace
#
# Prerequisites:
#   source scripts/config.sh (with PIN_ROOT and SIMPOINT_SRC set)
#   Django must be installed: bash scripts/setup_django.sh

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
CASSANDRA_WARMUP=60         # seconds to wait for Cassandra to start
UWSGI_WARMUP=30             # seconds to wait for uWSGI to start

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
        --mode) MODE="$2"; shift 2 ;;
        --interval) INTERVAL="$2"; shift 2 ;;
        --trace-len) TRACE_LEN="$2"; shift 2 ;;
        --cassandra-warmup) CASSANDRA_WARMUP="$2"; shift 2 ;;
        --uwsgi-warmup) UWSGI_WARMUP="$2"; shift 2 ;;
        *) echo "Unknown option: $1"; exit 1 ;;
    esac
done

# Validate
for bin in "${UWSGI}" "${MEMCACHED}" "${SIEGE}" "${CASSANDRA}" "${JAVA8}"; do
    if ! [ -f "${bin}" ]; then
        echo "ERROR: Required binary not found: ${bin}"
        echo "Run: bash scripts/setup_django.sh"
        exit 1
    fi
done

if ! [ -d "${DJANGO_SRC}" ]; then
    echo "ERROR: Django source not found at ${DJANGO_SRC}"
    echo "Run: bash scripts/setup_django.sh"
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
    [ -n "${SIEGE_PID}" ]     && kill "${SIEGE_PID}" 2>/dev/null || true
    [ -n "${UWSGI_PID}" ]     && kill "${UWSGI_PID}" 2>/dev/null || true
    [ -n "${MEMCACHED_PID}" ] && kill "${MEMCACHED_PID}" 2>/dev/null || true
    [ -n "${CASSANDRA_PID}" ] && kill "${CASSANDRA_PID}" 2>/dev/null || true
    wait 2>/dev/null || true
    echo "All services stopped."
}
trap cleanup EXIT

set DJANGO_VECTORS_DIR="${VECTORS_DIR}/BBVs/django"
mkdir -p "${TAOBENCH_VECTORS_DIR}"

set DJANGO_SIMPOINT_DIR="${VECTORS_DIR}/simpoints/django"
mkdir -p "${TAOBENCH_SIMPOINT_DIR}"

set DJANGO_WEIGHTS_DIR="${VECTORS_DIR}/weights/django"
mkdir -p "${TAOBENCH_WEIGHTS_DIR}"

mkdir -p "${DCPERF_TRACES_DIR}/django"

echo "============================================"
echo "  Django Trace Collection (mode: ${MODE})"
echo "  uWSGI:     ${UWSGI}"
echo "  Cassandra: ${CASSANDRA}"
echo "  memcached: ${MEMCACHED}"
echo "  siege:     ${SIEGE}"
echo "============================================"

# ============================================================
# Start services (same for both modes)
# ============================================================
echo "[1/5] Starting Cassandra..."
CASSANDRA_DATA="${DJANGO_DATA}/cassandra_data"
mkdir -p "${CASSANDRA_DATA}"/{commitlog,data,saved_caches,hints}

# Configure cassandra.yaml with current host IP
HOST_IP=$(hostname -i | awk '{print $1}')
CASSANDRA_YAML="${DJANGO_DATA}/apache-cassandra/conf/cassandra.yaml"
sed "s/__HOST_IP__/${HOST_IP}/g" < "${CASSANDRA_YAML}.template" > "${CASSANDRA_YAML}.tmp"
sed "s/__CONCUR_WRITES__/128/g" < "${CASSANDRA_YAML}.tmp" > "${CASSANDRA_YAML}"
rm -f "${CASSANDRA_YAML}.tmp"

"${CASSANDRA}" -R -f &
CASSANDRA_PID=$!

echo "Waiting ${CASSANDRA_WARMUP}s for Cassandra to start..."
RETRIES=${CASSANDRA_WARMUP}
while ! nc -z localhost 9042 2>/dev/null; do
    sleep 1
    RETRIES=$((RETRIES - 1))
    if [ ${RETRIES} -le 0 ]; then
        echo "ERROR: Cassandra failed to start within ${CASSANDRA_WARMUP}s"
        exit 1
    fi
done
echo "Cassandra is ready."

echo "[2/5] Starting memcached..."
"${MEMCACHED}" -d -p 11211 -m 5120 -u "$(whoami)"
sleep 2
MEMCACHED_PID=$(pgrep -f "${MEMCACHED}" | head -1)

echo "[3/5] Setting up Django database..."
cd "${DJANGO_SRC}"
source venv/bin/activate
export LD_LIBRARY_PATH="${DJANGO_BIN}/lib:${LD_LIBRARY_PATH:-}"
DJANGO_SETTINGS_MODULE=cluster_settings venv/bin/django-admin flush --noinput
DJANGO_SETTINGS_MODULE=cluster_settings venv/bin/django-admin setup
deactivate
cd "${REPO_ROOT}"

echo "[4/5] Starting uWSGI under PIN..."
if [ "${MODE}" = "bbv" ]; then
    ${PIN} -t ${BBV_TOOL} \
        -o "${DJANGO_VECTORS_DIR}/django" \
        -interval "${INTERVAL}" \
        -- "${UWSGI}" \
            --ini "${DJANGO_BIN}/uwsgi.ini" \
            --workers "$(nproc)" &
    UWSGI_PID=$!
elif [ "${MODE}" = "trace" ]; then
    if ! [ -f "${DJANGO_VECTORS_DIR}/django.T.0.simpoints" ]; then
        echo "ERROR: SimPoints file not found: ${VECTORS_DIR}/django.T.0.simpoints"
        echo "Run with --mode bbv first, then run SimPoint."
        exit 1
    fi
    # For trace mode, start uWSGI normally first (generate_traces.sh restarts it under PIN)
    "${UWSGI}" \
        --ini "${DJANGO_BIN}/uwsgi.ini" \
        --workers "$(nproc)" &
    UWSGI_PID=$!
fi

echo "Waiting ${UWSGI_WARMUP}s for uWSGI to start..."
RETRIES=${UWSGI_WARMUP}
while ! nc -z localhost 8000 2>/dev/null; do
    sleep 1
    RETRIES=$((RETRIES - 1))
    if [ ${RETRIES} -le 0 ]; then
        echo "ERROR: uWSGI failed to start within ${UWSGI_WARMUP}s"
        exit 1
    fi
done
echo "uWSGI is ready."

echo "[5/5] Starting siege load generator..."
"${SIEGE}" -c 100 -d 1 http://localhost:8000/ &
SIEGE_PID=$!

if [ "${MODE}" = "bbv" ]; then
    echo ""
    echo "BBV collection running under load."
    echo "Waiting for sufficient BBV data (stop with Ctrl+C)..."
    wait "${UWSGI_PID}" || true
    UWSGI_PID=""

    echo ""
    echo "BBV collection complete."
    echo "Output: ${DJANGO_VECTORS_DIR}/django.T.0.bb"
    echo ""
    echo "Next step — run SimPoint:"
    echo "  \${SIMPOINT} \\"
    echo "      -loadFVFile ${DJANGO_VECTORS_DIR}/django.T.0.bb \\"
    echo "      -saveSimpoints ${DJANGO_SIMPOINT_DIR}/django.T.0.simpoints \\"
    echo "      -saveSimpointWeights ${DJANGO_WEIGHTS_DIR}/django.T.0.weights \\"
    echo "      -maxK 30"

elif [ "${MODE}" = "trace" ]; then
    # Stop the non-PIN uWSGI, generate_traces.sh will relaunch under PIN
    kill "${UWSGI_PID}" 2>/dev/null || true
    wait "${UWSGI_PID}" 2>/dev/null || true
    UWSGI_PID=""

    bash "${SCRIPT_DIR}/../generate_traces.sh" \
        -b django \
        -c "${UWSGI} --ini ${DJANGO_BIN}/uwsgi.ini --workers $(nproc)" \
        -i "${INTERVAL}" \
        -t "${TRACE_LEN}"
fi
