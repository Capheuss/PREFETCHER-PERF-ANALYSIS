#!/bin/bash
# setup_feedsim.sh
# Installs FeedSim from DCPerf on Stampede3 and copies binaries to benchmark_binaries/
# Run from the repo root: bash scripts/setup_feedsim.sh
#
# Prerequisites:
#   - TACC Stampede3 idev session (idev -m 120)
#   - DCPerf submodule initialized (git submodule update --init --recursive)

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(readlink -f "${SCRIPT_DIR}/..")"
DCPERF_ROOT="${REPO_ROOT}/DCPerf"
DEST="${REPO_ROOT}/benchmark_binaries/DCPerf/feedsim"

echo "============================================"
echo "  FeedSim Setup for Stampede3"
echo "  Repo:  ${REPO_ROOT}"
echo "  DCPerf: ${DCPERF_ROOT}"
echo "  Output: ${DEST}"
echo "============================================"

# Verify DCPerf submodule is initialized
if ! [ -f "${DCPERF_ROOT}/benchpress_cli.py" ]; then
    echo "ERROR: DCPerf submodule not found at ${DCPERF_ROOT}"
    echo "Run: git submodule update --init --recursive"
    exit 1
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
echo "[3/5] Installing patched FeedSim install script..."
cp "${SCRIPT_DIR}/installation_patches/install_feedsim.sh" \
   "${DCPERF_ROOT}/packages/feedsim/install_feedsim.sh"
chmod +x "${DCPERF_ROOT}/packages/feedsim/install_feedsim.sh"

# Run the install
echo ""
echo "[4/5] Running FeedSim install (30-60 minutes)..."
cd "${DCPERF_ROOT}"
./benchpress_cli.py install feedsim_default

# Copy binaries and shared libs to benchmark_binaries/
echo ""
echo "[5/5] Copying binaries and libraries to ${DEST}..."

BUILD="${DCPERF_ROOT}/benchmarks/feedsim/src/build/workloads/ranking"
LOCAL="${DCPERF_ROOT}/benchmarks/feedsim/third_party/local"
OPENSSL="${DCPERF_ROOT}/benchmarks/feedsim/third_party/build-deps"

if ! [ -f "${BUILD}/LeafNodeRank" ]; then
    echo "ERROR: LeafNodeRank not found — build may have failed"
    exit 1
fi

mkdir -p "${DEST}/lib"

# Binaries
cp "${BUILD}/LeafNodeRank" "${DEST}/"
cp "${BUILD}/DriverNodeRank" "${DEST}/"

# Shared libraries
cp "${LOCAL}/lib64/libglog.so.0" "${DEST}/lib/"
cp "${LOCAL}/lib/liblz4.so.1" "${DEST}/lib/"
cp "${LOCAL}/lib/libevent-2.1.so.7" "${DEST}/lib/"
cp "${LOCAL}/lib/libevent_pthreads-2.1.so.7" "${DEST}/lib/"
cp "${LOCAL}/lib/libjemalloc.so.2" "${DEST}/lib/"
cp "${LOCAL}/lib/libgflags.so.2.2" "${DEST}/lib/"
cp "${OPENSSL}/lib/libssl.so.1.1" "${DEST}/lib/"
cp "${OPENSSL}/lib/libcrypto.so.1.1" "${DEST}/lib/"

# Run scripts
cp "${DCPERF_ROOT}/benchmarks/feedsim/run.sh" "${DEST}/"
cp "${DCPERF_ROOT}/benchmarks/feedsim/run-feedsim-multi.sh" "${DEST}/"
cp -r "${DCPERF_ROOT}/benchmarks/feedsim/src/scripts" "${DEST}/"

# Wrapper script with LD_LIBRARY_PATH
cat > "${DEST}/run_leafnode.sh" << 'EOF'
#!/bin/bash
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export LD_LIBRARY_PATH="${SCRIPT_DIR}/lib:${LD_LIBRARY_PATH:-}"
exec "${SCRIPT_DIR}/LeafNodeRank" "$@"
EOF
chmod +x "${DEST}/run_leafnode.sh"

echo ""
echo "============================================"
echo "  FeedSim setup complete!"
echo ""
echo "  Binaries copied to: ${DEST}/"
echo "    LeafNodeRank      (server — PIN profiling target)"
echo "    DriverNodeRank    (client — generates load)"
echo "    run_leafnode.sh   (wrapper with LD_LIBRARY_PATH set)"
echo ""
echo "  To commit: git add benchmark_binaries/DCPerf/feedsim/"
echo "============================================"
