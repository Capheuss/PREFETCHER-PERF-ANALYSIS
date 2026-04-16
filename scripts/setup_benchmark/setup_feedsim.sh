#!/bin/bash
# setup_feedsim.sh
# Installs FeedSim from DCPerf.
# Binaries remain in DCPerf/benchmarks/feedsim/ and are run directly from there.
#
# Run from the repo root: bash scripts/setup_benchmark/setup_feedsim.sh
#
# Prerequisites:
#   - TACC idev session (idev -m 120)
#   - DCPerf submodule initialized (git submodule update --init --recursive)

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../config.sh"
DCPERF_ROOT="${REPO_ROOT}/DCPerf"

echo "============================================"
echo "  FeedSim Setup for Stampede3"
echo "  Repo:   ${REPO_ROOT}"
echo "  DCPerf: ${DCPERF_ROOT}"
echo "============================================"

if ! [ -f "${DCPERF_ROOT}/benchpress_cli.py" ]; then
    echo "ERROR: DCPerf submodule not found. Run: git submodule update --init --recursive"
    exit 1
fi

echo ""
echo "[1/3] Loading modules..."
module load gcc/13.2.0 cmake/4.1.1 ninja/1.13.1 boost/1.86.0
echo "Loaded: gcc/13.2.0, cmake/4.1.1, ninja/1.13.1, boost/1.86.0"

echo ""
echo "[2/3] Installing Python dependencies..."
pip3 install click pyyaml tabulate pandas --quiet

echo ""
echo "[3/3] Installing patched FeedSim install script and running build (10-20 minutes)..."
cp "${SCRIPT_DIR}/setup_benchmark/installation_patches/install_feedsim.sh" \
   "${DCPERF_ROOT}/packages/feedsim/install_feedsim.sh"
chmod +x "${DCPERF_ROOT}/packages/feedsim/install_feedsim.sh"

cd "${DCPERF_ROOT}"
./benchpress_cli.py install feedsim_default

SERVER="${DCPERF_ROOT}/benchmarks/feedsim/src/build/workloads/ranking/LeafNodeRank"
if ! [ -f "${SERVER}" ]; then
    echo "ERROR: LeafNodeRank not found — build may have failed"
    exit 1
fi

echo ""
echo "============================================"
echo "  FeedSim setup complete!"
echo "  Binaries: ${DCPERF_ROOT}/benchmarks/feedsim/"
echo "============================================"