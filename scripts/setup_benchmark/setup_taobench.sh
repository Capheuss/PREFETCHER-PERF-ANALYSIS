#!/bin/bash
# setup_taobench.sh
# Installs TaoBench Standalone from DCPerf on Stampede3.
# Binaries remain in DCPerf/benchmarks/tao_bench/ and are run directly from there.
#
# Run from the repo root: bash scripts/setup_benchmark/setup_taobench.sh
#
# Prerequisites:
#   - TACC Stampede3 idev session (idev -m 120)
#   - DCPerf submodule initialized (git submodule update --init --recursive)
#   - Recommended: run setup_feedsim.sh first (TaoBench reuses its compiled libs if available)

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../config.sh"
DCPERF_ROOT="${REPO_ROOT}/DCPerf"

echo "============================================"
echo "  TaoBench Setup for Stampede3"
echo "  Repo:   ${REPO_ROOT}"
echo "  DCPerf: ${DCPERF_ROOT}"
echo "============================================"

if ! [ -f "${DCPERF_ROOT}/benchpress_cli.py" ]; then
    echo "ERROR: DCPerf submodule not found. Run: git submodule update --init --recursive"
    exit 1
fi

FEEDSIM_LOCAL="${DCPERF_ROOT}/benchmarks/feedsim/third_party/local"
if [ -d "${FEEDSIM_LOCAL}" ] && [ -f "${FEEDSIM_LOCAL}/lib/libgflags.so" ]; then
    echo "Found FeedSim pre-built libs — TaoBench will reuse them."
else
    echo "WARNING: FeedSim libs not found. TaoBench will build its own copies."
    echo "Running setup_feedsim.sh first is recommended to save time."
fi

echo ""
echo "[1/3] Loading modules..."
module load gcc/13.2.0 cmake/4.1.1 ninja/1.13.1 boost/1.86.0
echo "Loaded: gcc/13.2.0, cmake/4.1.1, ninja/1.13.1, boost/1.86.0"

echo ""
echo "[2/3] Installing Python dependencies..."
pip3 install click pyyaml tabulate pandas --quiet

echo ""
echo "[3/3] Installing patched TaoBench install script and running build (45-90 minutes)..."
cp "${SCRIPT_DIR}/setup_benchmark/installation_patches/install_tao_bench_x86_64.sh" \
   "${DCPERF_ROOT}/packages/tao_bench/install_tao_bench_x86_64.sh"
chmod +x "${DCPERF_ROOT}/packages/tao_bench/install_tao_bench_x86_64.sh"

cd "${DCPERF_ROOT}"
./benchpress_cli.py install tao_bench_standalone

TAO_BENCH="${DCPERF_ROOT}/benchmarks/tao_bench"
if ! [ -f "${TAO_BENCH}/tao_bench_server" ]; then
    echo "ERROR: tao_bench_server not found — build may have failed"
    exit 1
fi

echo ""
echo "============================================"
echo "  TaoBench setup complete!"
echo "  Binaries: ${TAO_BENCH}/"
echo "============================================"