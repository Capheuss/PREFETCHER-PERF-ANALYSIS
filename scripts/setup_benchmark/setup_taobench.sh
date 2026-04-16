#!/bin/bash
# setup_taobench.sh
# Installs TaoBench Standalone from DCPerf on Stampede3 and copies binaries to benchmark_binaries/
# Run from the repo root: bash scripts/setup_taobench.sh
#
# Prerequisites:
#   - TACC Stampede3 idev session (idev -m 120)
#   - DCPerf submodule initialized (git submodule update --init --recursive)
#   - Recommended: run setup_feedsim.sh first (TaoBench reuses its compiled libs if available)

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DCPERF_ROOT="${REPO_ROOT}/DCPerf"
DEST="${REPO_ROOT}/benchmark_binaries/DCPerf/taobench"
PKG="${DCPERF_ROOT}/packages/tao_bench"

echo "============================================"
echo "  TaoBench Setup for Stampede3"
echo "  Repo:   ${REPO_ROOT}"
echo "  DCPerf: ${DCPERF_ROOT}"
echo "  Output: ${DEST}"
echo "============================================"

if ! [ -f "${DCPERF_ROOT}/benchpress_cli.py" ]; then
    echo "ERROR: DCPerf submodule not found. Run: git submodule update --init --recursive"
    exit 1
fi

# Ensure benchmarks_data dirs exist and are gitignored
mkdir -p "${REPO_ROOT}/benchmarks_data/build"
if ! grep -q "benchmarks_data" "${REPO_ROOT}/.gitignore" 2>/dev/null; then
    echo -e "\n# Runtime benchmark data and build artifacts\nbenchmarks_data/" >> "${REPO_ROOT}/.gitignore"
    echo "Added benchmarks_data/ to .gitignore"
fi

FEEDSIM_LOCAL="${DCPERF_ROOT}/benchmarks/feedsim/third_party/local"
if [ -d "${FEEDSIM_LOCAL}" ] && [ -f "${FEEDSIM_LOCAL}/lib/libgflags.so" ]; then
    echo "Found FeedSim pre-built libs — TaoBench will reuse them."
else
    echo "WARNING: FeedSim libs not found. TaoBench will build its own copies."
    echo "Running setup_feedsim.sh first is recommended to save time."
fi

echo ""
echo "[1/5] Loading modules..."
module load gcc/13.2.0 cmake/4.1.1 ninja/1.13.1 boost/1.86.0
echo "Loaded: gcc/13.2.0, cmake/4.1.1, ninja/1.13.1, boost/1.86.0"

echo ""
echo "[2/5] Installing Python dependencies..."
pip3 install click pyyaml tabulate pandas --quiet

echo ""
echo "[3/5] Installing patched TaoBench install script..."
cp "${SCRIPT_DIR}/setup_benchmark/installation_patches/install_tao_bench_x86_64.sh" \
   "${DCPERF_ROOT}/packages/tao_bench/install_tao_bench_x86_64.sh"
chmod +x "${DCPERF_ROOT}/packages/tao_bench/install_tao_bench_x86_64.sh"

echo ""
echo "[4/5] Running TaoBench install (45-90 minutes)..."
cd "${DCPERF_ROOT}"
./benchpress_cli.py install tao_bench_standalone

echo ""
echo "[5/5] Copying binaries and libraries to ${DEST}..."

TAO_BENCH="${DCPERF_ROOT}/benchmarks/tao_bench"

if ! [ -f "${TAO_BENCH}/tao_bench_server" ]; then
    echo "ERROR: tao_bench_server not found — build may have failed"
    exit 1
fi

mkdir -p "${DEST}/lib"

cp "${TAO_BENCH}/tao_bench_server" "${DEST}/"
cp "${TAO_BENCH}/tao_bench_client" "${DEST}/"
cp "${TAO_BENCH}/build-deps/lib/*" "${DEST}/lib/"
cp "${TAO_BENCH}/db_items.json" "${DEST}/"
cp "${TAO_BENCH}/leader_sizes.json" "${DEST}/"
cp -r "${TAO_BENCH}/certs" "${DEST}/"
# Python orchestration scripts (run.py, run_standalone.py, run_autoscale.py etc.)
# are NOT copied — they depend on DCPerf's internal directory structure and
# cannot be used from benchmark_binaries/. Trace generation uses tao_bench_server
# directly via PIN. See scripts/run/run_taobench_trace.sh.

cat > "${DEST}/run_server.sh" << 'EOF'
#!/bin/bash
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export LD_LIBRARY_PATH="${SCRIPT_DIR}/lib:${LD_LIBRARY_PATH:-}"
exec "${SCRIPT_DIR}/tao_bench_server" "$@"
EOF
chmod +x "${DEST}/run_server.sh"

echo ""
echo "============================================"
echo "  TaoBench setup complete!"
echo "  Binaries: ${DEST}/"
echo "  To commit: git add benchmark_binaries/DCPerf/taobench/"
echo "============================================"