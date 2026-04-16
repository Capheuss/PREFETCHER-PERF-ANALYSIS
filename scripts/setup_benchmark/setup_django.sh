#!/bin/bash
# setup_django.sh
# Installs Django workload from DCPerf on Stampede3 and copies artifacts to benchmark_binaries/
# Run from the repo root: bash scripts/setup_django.sh
#
# Prerequisites:
#   - TACC Stampede3 idev session (idev -m 120, chain two if needed)
#   - DCPerf submodule initialized (git submodule update --init --recursive)
#
# Runtime data (Cassandra, Java 8, memcached) stored in benchmarks_data/django/ (gitignored)
# Build artifacts stored in benchmarks_data/shared/build/ and cleaned after install
#
# Note: if idev session expires mid-install, re-run this script — all steps
# check if already completed and skip accordingly.

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(readlink -f "${SCRIPT_DIR}/../..")"
DCPERF_ROOT="${REPO_ROOT}/DCPerf"
DEST="${REPO_ROOT}/benchmark_binaries/DCPerf/django"

echo "============================================"
echo "  Django Workload Setup for Stampede3"
echo "  Repo:   ${REPO_ROOT}"
echo "  DCPerf: ${DCPERF_ROOT}"
echo "  Output: ${DEST}"
echo "  Data:   ${REPO_ROOT}/benchmarks_data/django/"
echo "============================================"

if ! [ -f "${DCPERF_ROOT}/benchpress_cli.py" ]; then
    echo "ERROR: DCPerf submodule not found. Run: git submodule update --init --recursive"
    exit 1
fi

# Ensure benchmarks_data dirs exist and are gitignored
mkdir -p "${REPO_ROOT}/benchmarks_data/build"
mkdir -p "${REPO_ROOT}/benchmarks_data/django"
if ! grep -q "benchmarks_data" "${REPO_ROOT}/.gitignore" 2>/dev/null; then
    echo -e "\n# Runtime benchmark data and build artifacts\nbenchmarks_data/" >> "${REPO_ROOT}/.gitignore"
    echo "Added benchmarks_data/ to .gitignore"
fi

echo ""
echo "[1/5] Loading modules..."
module load gcc/13.2.0 cmake/4.1.1 python/3.9.18
echo "Loaded: gcc/13.2.0, cmake/4.1.1, python/3.9.18"

echo ""
echo "[2/5] Installing Python dependencies..."
pip3 install click pyyaml tabulate pandas --quiet

echo ""
echo "[3/5] Installing patched Django install scripts..."
cp "${SCRIPT_DIR}/installation_patches/install_django_workload.sh" \
   "${DCPERF_ROOT}/packages/django_workload/install_django_workload.sh"
cp "${SCRIPT_DIR}/installation_patches/install_django_workload_x86_64_centos9.sh" \
   "${DCPERF_ROOT}/packages/django_workload/install_django_workload_x86_64_centos9.sh"
chmod +x "${DCPERF_ROOT}/packages/django_workload/install_django_workload.sh"
chmod +x "${DCPERF_ROOT}/packages/django_workload/install_django_workload_x86_64_centos9.sh"

echo ""
echo "[4/5] Running Django install (60-90 minutes)..."
echo "      If idev expires, re-run this script to resume — all steps are idempotent."
cd "${DCPERF_ROOT}"
./benchpress_cli.py install django_workload_default

echo ""
echo "[5/5] Copying compiled artifacts to ${DEST}..."

DJANGO_ROOT="${DCPERF_ROOT}/benchmarks/django_workload"
DJANGO_SERVER="${DJANGO_ROOT}/django-workload/django-workload"
DJANGO_DATA="${REPO_ROOT}/benchmarks_data/django"
LOCAL="${DJANGO_DATA}/local"

UWSGI_BIN="$(find ${DJANGO_SERVER}/venv -name uwsgi -type f 2>/dev/null | head -1)"
SIEGE_BIN="${DCPERF_ROOT}/benchmarks/siege/bin/siege"

if ! [ -f "${DJANGO_SERVER}/libicachebuster.so" ]; then
    echo "ERROR: libicachebuster.so not found — build may have failed"
    exit 1
fi
if ! [ -f "${UWSGI_BIN}" ]; then
    echo "ERROR: uwsgi not found in venv — build may have failed"
    exit 1
fi
if ! [ -f "${SIEGE_BIN}" ]; then
    echo "ERROR: siege not found — build may have failed"
    exit 1
fi

mkdir -p "${DEST}/lib"

# Compiled artifacts only (no venv - rebuilt by setup script)
cp "${UWSGI_BIN}" "${DEST}/"
cp "${DJANGO_SERVER}/libicachebuster.so" "${DEST}/lib/" 2>/dev/null || true
cp "${SIEGE_BIN}" "${DEST}/"
cp "${LOCAL}/bin/memcached" "${DEST}/"
cp "${LOCAL}/lib/libmemcached.so"* "${DEST}/lib/" 2>/dev/null || true
cp "${LOCAL}/lib/libmemcachedutil.so"* "${DEST}/lib/" 2>/dev/null || true
cp "${DJANGO_SERVER}/uwsgi.ini" "${DEST}/" 2>/dev/null || true
cp "${DJANGO_SERVER}/cluster_settings.py.template" "${DEST}/" 2>/dev/null || true

cat > "${DEST}/run_uwsgi.sh" << 'EOF'
#!/bin/bash
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export LD_LIBRARY_PATH="${SCRIPT_DIR}/lib:${LD_LIBRARY_PATH:-}"
exec "${SCRIPT_DIR}/uwsgi" "$@"
EOF
chmod +x "${DEST}/run_uwsgi.sh"

cat > "${DEST}/SETUP_NOTES.txt" << 'EOF'
Django Workload - Stampede3 Setup Notes
========================================

Compiled artifacts here: uwsgi, libicachebuster.so, siege, memcached

Django also requires at runtime:
  - Python 3.9 venv with dependencies (rebuilt by setup script)
  - Running Cassandra (stored in benchmarks_data/django/apache-cassandra/)
  - Running memcached daemon (binary included here)
  - Java 8 JDK (stored in benchmarks_data/django/jdk8/)

To rebuild everything from scratch:
  bash scripts/setup_django.sh

For PIN profiling, the target is the uwsgi process:
  LD_LIBRARY_PATH=./lib ./uwsgi --ini uwsgi.ini
EOF

echo ""
echo "============================================"
echo "  Django setup complete!"
echo ""
echo "  Compiled artifacts: ${DEST}/"
echo "  Runtime data:       ${REPO_ROOT}/benchmarks_data/django/"
echo "    apache-cassandra/ — Cassandra installation"
echo "    cassandra_data/   — Cassandra live data"
echo "    jdk8/             — Java 8 JDK"
echo "    local/            — memcached + libmemcached"
echo ""
echo "  To commit: git add benchmark_binaries/DCPerf/django/"
echo "============================================"
