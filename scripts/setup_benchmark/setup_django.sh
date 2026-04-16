#!/bin/bash
# setup_django.sh
# Installs Django workload from DCPerf on Stampede3.
# All artifacts remain in DCPerf/benchmarks/django_workload/ and benchmarks_data/django/.
#
# Run from the repo root: bash scripts/setup_benchmark/setup_django.sh
#
# Prerequisites:
#   - TACC Stampede3 idev session (idev -m 120, chain two if needed)
#   - DCPerf submodule initialized (git submodule update --init --recursive)
#
# Note: if idev session expires mid-install, re-run this script — all steps
# check if already completed and skip accordingly.

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../config.sh"
DCPERF_ROOT="${REPO_ROOT}/DCPerf"

echo "============================================"
echo "  Django Workload Setup for Stampede3"
echo "  Repo:   ${REPO_ROOT}"
echo "  DCPerf: ${DCPERF_ROOT}"
echo "  Data:   ${REPO_ROOT}/benchmarks_data/django/"
echo "============================================"

if ! [ -f "${DCPERF_ROOT}/benchpress_cli.py" ]; then
    echo "ERROR: DCPerf submodule not found. Run: git submodule update --init --recursive"
    exit 1
fi

# Ensure benchmarks_data dirs exist and are gitignored
mkdir -p "${REPO_ROOT}/benchmarks_data/django"
if ! grep -q "benchmarks_data" "${REPO_ROOT}/.gitignore" 2>/dev/null; then
    echo -e "\n# Runtime benchmark data and build artifacts\nbenchmarks_data/" >> "${REPO_ROOT}/.gitignore"
    echo "Added benchmarks_data/ to .gitignore"
fi

echo ""
echo "[1/3] Loading modules..."
module load gcc/13.2.0 cmake/4.1.1 python/3.9.18
echo "Loaded: gcc/13.2.0, cmake/4.1.1, python/3.9.18"

echo ""
echo "[2/3] Installing Python dependencies..."
pip3 install click pyyaml tabulate pandas --quiet

echo ""
echo "[3/3] Installing patched Django install scripts and running build (60-90 minutes)..."
echo "      If idev expires, re-run this script to resume — all steps are idempotent."
cp "${SCRIPT_DIR}/setup_benchmark/installation_patches/install_django_workload.sh" \
   "${DCPERF_ROOT}/packages/django_workload/install_django_workload.sh"
cp "${SCRIPT_DIR}/setup_benchmark/installation_patches/install_django_workload_x86_64_centos9.sh" \
   "${DCPERF_ROOT}/packages/django_workload/install_django_workload_x86_64_centos9.sh"
chmod +x "${DCPERF_ROOT}/packages/django_workload/install_django_workload.sh"
chmod +x "${DCPERF_ROOT}/packages/django_workload/install_django_workload_x86_64_centos9.sh"

cd "${DCPERF_ROOT}"
./benchpress_cli.py install django_workload_default

DJANGO_SERVER="${DCPERF_ROOT}/benchmarks/django_workload/django-workload/django-workload"
if ! [ -f "${DJANGO_SERVER}/libicachebuster.so" ]; then
    echo "ERROR: libicachebuster.so not found — build may have failed"
    exit 1
fi

echo ""
echo "============================================"
echo "  Django setup complete!"
echo ""
echo "  Source:      ${DJANGO_SERVER}/"
echo "  Runtime data: ${REPO_ROOT}/benchmarks_data/django/"
echo "    apache-cassandra/ — Cassandra installation"
echo "    cassandra_data/   — Cassandra live data"
echo "    jdk8/             — Java 8 JDK"
echo "    local/            — memcached + libmemcached"
echo "============================================"