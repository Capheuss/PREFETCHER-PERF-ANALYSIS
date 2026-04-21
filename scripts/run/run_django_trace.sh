#!/bin/bash
# run_django_trace.sh
# Full Django workload trace generation pipeline using the DCPerf install
# directory directly. Django's Python dependencies (venv, pylibmc, etc.) are
# tightly coupled to their build location and cannot be reliably relocated,
# so all paths point into ${REPO_ROOT}/DCPerf/benchmarks/django_workload/.
#
# Usage:
#   bash scripts/run/run_django_trace.sh --mode bbv
#   bash scripts/run/run_django_trace.sh --mode trace
#
# Prerequisites:
#   source scripts/config.sh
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
CASSANDRA_WARMUP=30
UWSGI_WARMUP=30
BBV_DURATION=600

# All paths inside the DCPerf install directory
DCPERF_DJANGO="${REPO_ROOT}/DCPerf/benchmarks/django_workload"
DJANGO_SRC="${DCPERF_DJANGO}/django-workload/django-workload"
DJANGO_DATA="${REPO_ROOT}/benchmarks_data/django"

# Binaries — use DCPerf local builds
UWSGI="$(find ${DJANGO_SRC}/venv -name uwsgi -type f 2>/dev/null | head -1)"
MEMCACHED="${DJANGO_DATA}/local/bin/memcached"
SIEGE="${REPO_ROOT}/DCPerf/benchmarks/siege/bin/siege"
CASSANDRA="${DJANGO_DATA}/apache-cassandra/bin/cassandra"
JAVA8="${DJANGO_DATA}/jdk8/bin/java"

# LD_LIBRARY_PATH for DCPerf local libs and gcc runtime (libssp for _pylibmc)
DJANGO_LIBS="${DJANGO_DATA}/local/lib"
GCC_LIBS="/opt/apps/gcc/13.2.0/lib64"
GCC_LIBSSP="${GCC_LIBS}/libssp.so"

# Parse arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        --mode)             MODE="$2";             shift 2 ;;
        --interval)         INTERVAL="$2";         shift 2 ;;
        --trace-len)        TRACE_LEN="$2";        shift 2 ;;
        --cassandra-warmup) CASSANDRA_WARMUP="$2"; shift 2 ;;
        --uwsgi-warmup)     UWSGI_WARMUP="$2";     shift 2 ;;
        --bbv-duration)     BBV_DURATION="$2";     shift 2 ;;
        --warmup)           UWSGI_WARMUP="$2";     shift 2 ;;
        *) echo "Unknown option: $1"; exit 1 ;;
    esac
done

# Validate
for bin in "${MEMCACHED}" "${SIEGE}" "${CASSANDRA}" "${JAVA8}"; do
    if ! [ -f "${bin}" ]; then
        echo "ERROR: Required binary not found: ${bin}"
        echo "Run: bash scripts/setup/setup_django.sh"
        exit 1
    fi
done

if [ -z "${UWSGI}" ] || ! [ -f "${UWSGI}" ]; then
    echo "ERROR: uwsgi not found in ${DJANGO_SRC}/venv"
    echo "Run: bash scripts/setup/setup_django.sh"
    exit 1
fi

if ! [ -d "${DJANGO_SRC}" ]; then
    echo "ERROR: Django source not found at ${DJANGO_SRC}"
    echo "Run: bash scripts/setup/setup_django.sh"
    exit 1
fi

export JAVA_HOME="${DJANGO_DATA}/jdk8"
export PATH="${JAVA_HOME}/bin:${PATH}"
export LD_LIBRARY_PATH="${DJANGO_SRC}:${DJANGO_LIBS}:${GCC_LIBS}:${LD_LIBRARY_PATH:-}"
export LD_PRELOAD="${GCC_LIBSSP}"

CASSANDRA_PID=""
MEMCACHED_PID=""
UWSGI_PID=""
SIEGE_PID=""

cleanup() {
    echo "Cleaning up services..."
    [ -n "${SIEGE_PID}" ]     && kill -9 "${SIEGE_PID}"  2>/dev/null || true
    [ -n "${UWSGI_PID}" ]     && kill "${UWSGI_PID}"     2>/dev/null || true
    [ -n "${MEMCACHED_PID}" ] && kill "${MEMCACHED_PID}" 2>/dev/null || true
    # Kill Cassandra: send SIGTERM first, then SIGKILL after 30s if still running
    if [ -n "${CASSANDRA_PID}" ]; then
        kill "${CASSANDRA_PID}" 2>/dev/null || true
        # Also kill any child java processes (Cassandra JVM forks children)
        pkill -P "${CASSANDRA_PID}" 2>/dev/null || true
        # Wait up to 30s for graceful shutdown
        for i in $(seq 1 30); do
            sleep 1
            kill -0 "${CASSANDRA_PID}" 2>/dev/null || break
        done
        # Force kill if still running
        kill -9 "${CASSANDRA_PID}" 2>/dev/null || true
        pkill -9 -P "${CASSANDRA_PID}" 2>/dev/null || true
        # Kill any orphaned cassandra java processes
        pkill -9 -f "cassandra" 2>/dev/null || true
    fi
    # Wait only for tracked non-Cassandra PIDs
    [ -n "${SIEGE_PID}" ]     && wait "${SIEGE_PID}"     2>/dev/null || true
    [ -n "${UWSGI_PID}" ]     && wait "${UWSGI_PID}"     2>/dev/null || true
    [ -n "${MEMCACHED_PID}" ] && wait "${MEMCACHED_PID}" 2>/dev/null || true
    echo "All services stopped."
}
trap cleanup EXIT

mkdir -p "${VECTORS_DIR}/BBVs"
mkdir -p "${VECTORS_DIR}/simpoints"
mkdir -p "${VECTORS_DIR}/weights"
mkdir -p "${DCPERF_TRACES_DIR}/django"
mkdir -p "${REPO_ROOT}/DCPerf/benchmarks/siege/var/log"

echo "============================================"
echo "  Django Trace Collection (mode: ${MODE})"
echo "  uWSGI:     ${UWSGI}"
echo "  Cassandra: ${CASSANDRA}"
echo "  memcached: ${MEMCACHED}"
echo "  siege:     ${SIEGE}"
echo "============================================"

# ============================================================
# Start Cassandra
# ============================================================
echo "[1/6] Starting Cassandra..."
CASSANDRA_DATA="${DJANGO_DATA}/cassandra_data"
mkdir -p "${CASSANDRA_DATA}"/{commitlog,data,saved_caches,hints}

HOST_IP=$(hostname -i | awk '{print $1}')
CASSANDRA_YAML="${DJANGO_DATA}/apache-cassandra/conf/cassandra.yaml"
sed "s/__HOST_IP__/${HOST_IP}/g" < "${CASSANDRA_YAML}.template" > "${CASSANDRA_YAML}.tmp"
sed "s/__CONCUR_WRITES__/128/g" < "${CASSANDRA_YAML}.tmp" > "${CASSANDRA_YAML}"
rm -f "${CASSANDRA_YAML}.tmp"

mkdir -p "${DJANGO_DATA}/apache-cassandra/logs"
rm -f "${DJANGO_DATA}/apache-cassandra/logs/system.log"

"${CASSANDRA}" -R -f &
CASSANDRA_PID=$!

echo "Waiting up to ${CASSANDRA_WARMUP}s for Cassandra to start (PID: ${CASSANDRA_PID})..."
CASSANDRA_LOG="${DJANGO_DATA}/apache-cassandra/logs/system.log"
ELAPSED=0
CASSANDRA_READY=0
while [ ${ELAPSED} -lt ${CASSANDRA_WARMUP} ]; do
    sleep 5
    ELAPSED=$(( ELAPSED + 5 ))
    if ! kill -0 "${CASSANDRA_PID}" 2>/dev/null; then
        echo "ERROR: Cassandra exited during startup."
        exit 1
    fi
    if [ -f "${CASSANDRA_LOG}" ] && grep -q "Startup complete" "${CASSANDRA_LOG}" 2>/dev/null; then
        echo "Cassandra is ready after ${ELAPSED}s."
        CASSANDRA_READY=1
        break
    fi
done
if [ "${CASSANDRA_READY}" -eq 0 ]; then
    echo "ERROR: Cassandra failed to start within ${CASSANDRA_WARMUP}s"
    exit 1
fi
# Extra settling time — Cassandra reports "Startup complete" before its native
# transport is fully accepting connections. Give it 15s to be truly ready.
echo "Waiting 15s for Cassandra native transport to settle..."
sleep 15

# ============================================================
# Start memcached
# ============================================================
echo "[2/6] Starting memcached..."
"${MEMCACHED}" -d -p 11811 -m 5120 -u "$(whoami)"
sleep 2
MEMCACHED_PID=$(pgrep -f "${MEMCACHED}" | head -1)

# ============================================================
# Setup Django database
# ============================================================
echo "[3/6] Setting up Django database..."
cd "${DJANGO_SRC}"

# Generate cluster_settings.py with current node's Cassandra IP
sed "s/__CASSANDRA_DB_ADDR__/${HOST_IP}/g" < "cluster_settings.py.template" > "cluster_settings.py"
echo "  Generated cluster_settings.py for ${HOST_IP}"


source venv/bin/activate
export LD_LIBRARY_PATH="${DJANGO_SRC}:${DJANGO_LIBS}:${GCC_LIBS}:${LD_LIBRARY_PATH:-}"
# flush clears existing data; ignore errors if keyspace does not exist yet (first run)
DJANGO_SETTINGS_MODULE=cluster_settings \
    LD_LIBRARY_PATH="${DJANGO_SRC}:${DJANGO_LIBS}:${GCC_LIBS}:${LD_LIBRARY_PATH:-}" \
    LD_PRELOAD="${GCC_LIBSSP}" \
    venv/bin/django-admin flush --noinput 2>/dev/null || true
DJANGO_SETTINGS_MODULE=cluster_settings \
    LD_LIBRARY_PATH="${DJANGO_SRC}:${DJANGO_LIBS}:${GCC_LIBS}:${LD_LIBRARY_PATH:-}" \
    LD_PRELOAD="${GCC_LIBSSP}" \
    venv/bin/django-admin setup
deactivate
cd "${REPO_ROOT}"

if [ "${MODE}" = "bbv" ]; then
    # ============================================================
    # BBV Collection
    # ============================================================
    # Start uWSGI normally (no PIN) with 1 worker — same conditions as trace mode
    UWSGI_LOG="${DJANGO_SRC}/django-uwsgi.log"
    rm -f "${UWSGI_LOG}"

    echo "[4/6] Starting uWSGI normally (no PIN) with 1 worker..."
    "${UWSGI}" \
        --ini "${DJANGO_SRC}/uwsgi.ini" \
        --workers 1 \
        --harakiri 0 \
        --worker-reload-mercy 86400 \
        --reload-mercy 86400 \
        --reload-on-rss 0 \
        --evil-reload-on-rss 0 &
    UWSGI_PID=$!

    echo "[5/6] Waiting for uWSGI to start and Django to initialize..."
    ELAPSED=0
    UWSGI_READY=0
    WORKER_PID=""
    while [ ${ELAPSED} -lt 600 ]; do
        sleep 5; ELAPSED=$(( ELAPSED + 5 ))
        if ! kill -0 "${UWSGI_PID}" 2>/dev/null; then
            echo "ERROR: uWSGI exited during startup."
            exit 1
        fi
        if [ -f "${UWSGI_LOG}" ] && grep -q "spawned uWSGI worker" "${UWSGI_LOG}" 2>/dev/null; then
            WORKER_PID=$(grep "spawned uWSGI worker 1" "${UWSGI_LOG}" | grep -oP "pid: \K[0-9]+" | head -1)
            echo "  uWSGI ready after ${ELAPSED}s (worker PID: ${WORKER_PID})."
            UWSGI_READY=1
            break
        fi
    done
    if [ "${UWSGI_READY}" -eq 0 ] || [ -z "${WORKER_PID}" ]; then
        echo "ERROR: Could not detect uWSGI worker PID after 600s."
        exit 1
    fi

    echo "[6/6] Starting siege load generator..."
    "${SIEGE}" -c 100 -d 1 http://localhost:8000/ &
    SIEGE_PID=$!

    echo "Waiting ${UWSGI_WARMUP}s for steady state, then attaching PIN bbtrace..."
    sleep "${UWSGI_WARMUP}"

    # Attach PIN bbtrace to the already-running worker — same approach as trace mode
    echo "Attaching PIN bbtrace to worker PID ${WORKER_PID}..."
    ${PIN} -pid "${WORKER_PID}" \
        -t "${BBV_TOOL}" \
        -o "${VECTORS_DIR}/BBVs/dcperf_django" \
        -interval "${INTERVAL}" &
    BBV_PIN_PID=$!

    echo "BBV collection running for ${BBV_DURATION}s under load..."
    sleep "${BBV_DURATION}"

    echo "BBV collection duration reached — detaching PIN and stopping services..."
    # Kill the worker to stop PIN — master will try to respawn but we kill it immediately
    kill "${SIEGE_PID}" 2>/dev/null || true
    wait "${SIEGE_PID}" 2>/dev/null || true
    SIEGE_PID=""

    kill "${UWSGI_PID}" 2>/dev/null || true
    wait "${UWSGI_PID}" 2>/dev/null || true
    UWSGI_PID=""

    wait "${BBV_PIN_PID}" 2>/dev/null || true

    echo ""
    echo "BBV collection complete."
    echo "Output: ${VECTORS_DIR}/BBVs/dcperf_django.T.0.bb"
    echo ""
    echo "Next step — run SimPoint:"
    echo "  \${SIMPOINT} \\"
    echo "      -loadFVFile ${VECTORS_DIR}/BBVs/dcperf_django.T.0.bb \\"
    echo "      -saveSimpoints ${VECTORS_DIR}/simpoints/dcperf_django.T.0.simpoints \\"
    echo "      -saveSimpointWeights ${VECTORS_DIR}/weights/dcperf_django.T.0.weights \\"
    echo "      -maxK 5"

elif [ "${MODE}" = "trace" ]; then
    # ============================================================
    # ChampSim Trace Generation — single pass, all simpoints
    # ============================================================
    if ! [ -f "${VECTORS_DIR}/simpoints/django.T.0.simpoints" ]; then
        echo "ERROR: SimPoints file not found: ${VECTORS_DIR}/simpoints/dcperf_django.T.0.simpoints"
        echo "Run SimPoint first, or run with --mode bbv first."
        exit 1
    fi

    # Clear stale uWSGI log so we detect this run's startup
    UWSGI_LOG="${DJANGO_SRC}/django-uwsgi.log"
    rm -f "${UWSGI_LOG}"

    echo "[4/6] Starting uWSGI normally (no PIN) with 1 worker..."
    "${UWSGI}" \
        --ini "${DJANGO_SRC}/uwsgi.ini" \
        --workers 1 \
        --harakiri 0 \
        --worker-reload-mercy 86400 \
        --reload-mercy 86400 \
        --reload-on-rss 0 \
        --evil-reload-on-rss 0 &
    UWSGI_PID=$!

    echo "[5/6] Waiting for uWSGI to start and Django to initialize..."
    # Wait for worker to spawn — Django loads in master, forks worker, all Cassandra
    # connections established before PIN attaches. This avoids the 5s timeout under PIN.
    ELAPSED=0
    UWSGI_READY=0
    WORKER_PID=""
    while [ ${ELAPSED} -lt 600 ]; do
        sleep 5; ELAPSED=$(( ELAPSED + 5 ))
        if ! kill -0 "${UWSGI_PID}" 2>/dev/null; then
            echo "ERROR: uWSGI exited during startup."
            exit 1
        fi
        if [ -f "${UWSGI_LOG}" ] && grep -q "spawned uWSGI worker" "${UWSGI_LOG}" 2>/dev/null; then
            # Extract worker PID from log: "spawned uWSGI worker 1 (pid: XXXXX, cores: 1)"
            WORKER_PID=$(grep "spawned uWSGI worker 1" "${UWSGI_LOG}" | grep -oP "pid: \K[0-9]+" | head -1)
            echo "  uWSGI ready after ${ELAPSED}s (worker PID: ${WORKER_PID})."
            UWSGI_READY=1
            break
        fi
    done
    if [ "${UWSGI_READY}" -eq 0 ] || [ -z "${WORKER_PID}" ]; then
        echo "ERROR: Could not detect uWSGI worker PID after 600s."
        exit 1
    fi

    echo "[6/6] Starting siege load generator..."
    "${SIEGE}" -c 100 -d 1 http://localhost:8000/ &
    SIEGE_PID=$!

    echo "Waiting ${UWSGI_WARMUP}s for steady state, then attaching PIN tracer..."
    sleep "${UWSGI_WARMUP}"

    # Attach PIN to the already-running worker process via -pid.
    # The worker is fully initialized — Cassandra connected, Django loaded.
    # PIN starts counting instructions from this point forward.
    echo "Attaching PIN champsim_tracer to worker PID ${WORKER_PID}..."
    ${PIN} -pid "${WORKER_PID}" \
        -t "${CHAMPSIM_TRACER}" \
        -simpoints "${VECTORS_DIR}/simpoints/dcperf_django.T.0.simpoints" \
        -weights   "${VECTORS_DIR}/weights/dcperf_django.T.0.weights" \
        -output    "${DCPERF_TRACES_DIR}/dcperf_django" \
        -benchmark "django" \
        -trace_len "${TRACE_LEN}" \
        -interval  "${INTERVAL}" &
    PIN_PID=$!

    echo "Tracing in progress — waiting for worker to finish (PIN will exit it when done)..."
    # PIN -pid attach returns immediately — wait for the WORKER process to exit,
    # which happens when PIN calls PIN_ExitApplication after all simpoints are captured.
    # We must wait on WORKER_PID (not UWSGI_PID/master) since the master stays alive.
    tail --pid="${WORKER_PID}" -f /dev/null 2>/dev/null || true
    echo "  Worker/PIN exited."

    kill "${SIEGE_PID}" 2>/dev/null || true
    wait "${SIEGE_PID}" 2>/dev/null || true
    SIEGE_PID=""
    
    # Immediately kill the uWSGI master before it can respawn the worker
    kill "${UWSGI_PID}" 2>/dev/null || true
    wait "${UWSGI_PID}" 2>/dev/null || true
    UWSGI_PID=""

    # Validate that all expected trace files were generated
    EXPECTED=$(wc -l < "${VECTORS_DIR}/simpoints/dcperf_django.T.0.simpoints")
    ACTUAL=$(find "${DCPERF_TRACES_DIR}/django" -name "*.champsimtrace.xz" | wc -l)
    echo ""
    if [ "${ACTUAL}" -lt "${EXPECTED}" ]; then
        echo "WARNING: Only ${ACTUAL}/${EXPECTED} simpoints were traced — PIN may have exited early."
        echo "  Check that harakiri is disabled and uWSGI stayed alive for the full run."
    else
        echo "All ${ACTUAL} simpoints traced successfully."
    fi
    echo "Compressing trace files..."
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