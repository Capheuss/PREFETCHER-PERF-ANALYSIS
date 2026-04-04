#!/bin/bash
# setup_taobench.sh
# Installs TaoBench Standalone from DCPerf on Stampede3 and copies binaries to benchmark_binaries/
# Run from the repo root: bash scripts/setup_taobench.sh
#
# Prerequisites:
#   - TACC Stampede3 idev session (idev -m 180)
#   - DCPerf submodule initialized (git submodule update --init --recursive)
#   - Recommended: run setup_feedsim.sh first (TaoBench reuses its compiled libs if available)

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(readlink -f "${SCRIPT_DIR}/..")"
DCPERF_ROOT="${REPO_ROOT}/DCPerf"
DEST="${REPO_ROOT}/benchmark_binaries/DCPerf/taobench"
PKG="${DCPERF_ROOT}/packages/tao_bench"

echo "============================================"
echo "  TaoBench Setup for Stampede3"
echo "  Repo:   ${REPO_ROOT}"
echo "  DCPerf: ${DCPERF_ROOT}"
echo "  Output: ${DEST}"
echo "============================================"

# Verify DCPerf submodule is initialized
if ! [ -f "${DCPERF_ROOT}/benchpress_cli.py" ]; then
    echo "ERROR: DCPerf submodule not found at ${DCPERF_ROOT}"
    echo "Run: git submodule update --init --recursive"
    exit 1
fi

# Check for FeedSim deps
FEEDSIM_LOCAL="${DCPERF_ROOT}/benchmarks/feedsim/third_party/local"
if [ -d "${FEEDSIM_LOCAL}" ] && [ -f "${FEEDSIM_LOCAL}/lib/libgflags.so" ]; then
    echo "Found FeedSim pre-built libs — TaoBench will reuse them."
else
    echo "WARNING: FeedSim libs not found at ${FEEDSIM_LOCAL}"
    echo "TaoBench will build its own copies of required libraries."
    echo "Running setup_feedsim.sh first is recommended to save time."
fi

# Load required modules
echo ""
echo "[1/5] Loading modules..."
module load gcc/13.2.0 cmake/4.1.1 ninja/1.13.1 boost/1.86.0
echo "Loaded: gcc/13.2.0, cmake/4.1.1, ninja/1.13.1, boost/1.86.0"

# Install Python dependencies
echo ""
echo "[2/5] Installing Python dependencies..."
pip3 install click pyyaml tabulate pandas --quiet

# Copy patched install script into DCPerf
echo ""
echo "[3/5] Installing patched TaoBench install script..."
cp "${SCRIPT_DIR}/installation_patches/install_tao_bench_x86_64.sh" \
   "${DCPERF_ROOT}/packages/tao_bench/install_tao_bench_x86_64.sh"
chmod +x "${DCPERF_ROOT}/packages/tao_bench/install_tao_bench_x86_64.sh"

# Run the install
echo ""
echo "[4/5] Running TaoBench install (45-90 minutes)..."
cd "${DCPERF_ROOT}"
./benchpress_cli.py install tao_bench_standalone

# Copy binaries and shared libs to benchmark_binaries/
echo ""
echo "[5/5] Copying binaries and libraries to ${DEST}..."

TAO_BENCH="${DCPERF_ROOT}/benchmarks/tao_bench"

if ! [ -f "${TAO_BENCH}/tao_bench_server" ]; then
    echo "ERROR: tao_bench_server not found — build may have failed"
    exit 1
fi

mkdir -p "${DEST}/lib"

# Binaries
cp "${TAO_BENCH}/tao_bench_server" "${DEST}/"
cp "${TAO_BENCH}/tao_bench_client" "${DEST}/"

# Shared library
cp "${TAO_BENCH}/build-deps/lib/libevent-2.1.so.7" "${DEST}/lib/"

# Config and cert files
cp "${TAO_BENCH}/db_items.json" "${DEST}/"
cp "${TAO_BENCH}/leader_sizes.json" "${DEST}/"
cp -r "${TAO_BENCH}/certs" "${DEST}/"
cp -r "${TAO_BENCH}/affinitize" "${DEST}/"

# Python run scripts
cp "${PKG}/run.py" "${DEST}/"
cp "${PKG}/run_standalone.py" "${DEST}/"
cp "${PKG}/run_autoscale.py" "${DEST}/"
cp "${PKG}/args_utils.py" "${DEST}/"
cp "${PKG}/parser.py" "${DEST}/"

# Wrapper script with LD_LIBRARY_PATH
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
echo ""
echo "  Binaries copied to: ${DEST}/"
echo "    tao_bench_server  (server — PIN profiling target)"
echo "    tao_bench_client  (client — generates load)"
echo "    run_server.sh     (wrapper with LD_LIBRARY_PATH set)"
echo ""
echo "  To commit: git add benchmark_binaries/DCPerf/taobench/"
echo "============================================"
