#!/bin/bash
# scripts/config.sh
# Central configuration for tool paths used by setup and trace generation scripts.
# Edit these paths if your environment differs.
#
# Source this file from other scripts:
#   source "$(dirname "${BASH_SOURCE[0]}")/config.sh"

# ============================================================
# PIN
# ============================================================
export PIN_ROOT="${PIN_ROOT:-/path/to/pin-3.30}"
export PIN="${PIN_ROOT}/pin"

# ============================================================
# PIN Tools
# ============================================================
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(readlink -f "${SCRIPT_DIR}/..")"

export BBV_TOOL="${REPO_ROOT}/bbv_tracer/obj-intel64/bbtrace.so"
export CHAMPSIM_TRACER="${REPO_ROOT}/ChampSim/tracer/pin/obj-intel64/champsim_tracer.so"

# ============================================================
# SimPoint
# ============================================================
export SIMPOINT="${SIMPOINT:-/path/to/SimPoint.3.2/bin/simpoint}"

# ============================================================
# DCPerf benchmark binaries
# ============================================================
export FEEDSIM_SERVER="${REPO_ROOT}/benchmark_binaries/DCPerf/feedsim/LeafNodeRank"
export FEEDSIM_CLIENT="${REPO_ROOT}/benchmark_binaries/DCPerf/feedsim/DriverNodeRank"
export TAOBENCH_SERVER="${REPO_ROOT}/benchmark_binaries/DCPerf/taobench/tao_bench_server"
export TAOBENCH_CLIENT="${REPO_ROOT}/benchmark_binaries/DCPerf/taobench/tao_bench_client"
export DJANGO_UWSGI="${REPO_ROOT}/benchmark_binaries/DCPerf/django/uwsgi"

# ============================================================
# Trace output directory
# ============================================================
export TRACES_DIR="${REPO_ROOT}/traces/dcperf"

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