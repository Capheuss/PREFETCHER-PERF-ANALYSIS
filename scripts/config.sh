#!/bin/bash
# scripts/config.sh
# Central configuration for tool paths used by setup and trace generation scripts.
# Edit these paths if your environment differs.
#
# Source this file from other scripts:
#   source "$(dirname "${BASH_SOURCE[0]}")/config.sh"

# ============================================================
# User configuration
# ============================================================
# Set to your email address for SLURM job notifications
export EMAIL="${EMAIL:-your.email@example.com}"

# ============================================================
# PIN
# ============================================================
# Set to your PIN installation directory
export PIN_ROOT="${PIN_ROOT:-/path/to/pin-3.30}"
export PIN="${PIN_ROOT}/pin"

# ============================================================
# PIN Tools
# ============================================================
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export REPO_ROOT="$(readlink -f "${SCRIPT_DIR}/..")"

export BBV_TOOL="${REPO_ROOT}/bbv_tracer/obj-intel64/bbtrace.so"
export CHAMPSIM_TRACER="${REPO_ROOT}/ChampSim/tracer/pin/obj-intel64/champsim_tracer.so"

# ============================================================
# SimPoint
# ============================================================
# Set to your SimPoint binary path
export SIMPOINT_SRC="${SIMPOINT_SRC:-/path/to/SimPoint.3.2}"
export SIMPOINT="${SIMPOINT_SRC}/bin/simpoint"

# ============================================================
# Django runtime data directory
# Cassandra, Java 8, and memcached are installed here by setup_django.sh.
# This directory is gitignored. Override before sourcing if using a custom path.
# ============================================================
export DJANGO_DATA="${DJANGO_DATA:-${REPO_ROOT}/benchmarks_data/django}"

# ============================================================
# Trace output directory
# ============================================================
export TRACES_DIR="${REPO_ROOT}/traces"
export DCPERF_TRACES_DIR="${TRACES_DIR}/dcperf"
export TINYMLPERF_TRACES_DIR="${TRACES_DIR}/tinymlperf"
export CPU2017_TRACES_DIR="${TRACES_DIR}/cpu2017"
export CPU2006_TRACES_DIR="${TRACES_DIR}/cpu2006"

# ============================================================
# TinyMLPerf — TensorFlow Lite build paths
# TFLite is built from source by setup_benchmark/setup_tinymlperf.sh.
# Defaults to inside the repo. Override before sourcing if you want
# the build artifacts elsewhere (e.g. on a scratch filesystem).
# ============================================================
export TFLITE_SRC_DIR="${TFLITE_SRC_DIR:-${REPO_ROOT}/tflite/tensorflow_src}"
export TFLITE_BUILD_DIR="${TFLITE_BUILD_DIR:-${REPO_ROOT}/tflite/build}"

# ============================================================
# BBV vector output directory (gitignored - can be large)
# ============================================================
export VECTORS_DIR="${REPO_ROOT}/vectors"

# ============================================================
# Validation
# ============================================================
check_tools() {
    local missing=0
    for var in PIN_ROOT PIN BBV_TOOL CHAMPSIM_TRACER SIMPOINT; do
        val="${!var}"
        if ! [ -e "$val" ]; then
            echo "WARNING: ${var} not found at: ${val}"
            missing=$((missing + 1))
        fi
    done
    if [ "$missing" -eq 0 ]; then
        echo "All tools found."
    else
        echo "${missing} tool(s) missing. Run bash scripts/setup_tools.sh to build them."
    fi
}