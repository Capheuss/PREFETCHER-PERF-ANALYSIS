#!/bin/bash
# =============================================================================
# setup_tinymlperf.sh
# ECE382N SP26 Final Project — cmr4983 & gwl459
#
# Builds TensorFlow Lite from source and compiles the TinyMLPerf inference
# harness binary for ChampSim trace generation.
#
# Environment (Stampede3 / Lonestar6):
#   module load gcc/13.2.0 cmake/4.1.1 ninja/1.13.1
#
# Hardware: x86-64 with AVX-512 (Sapphire Rapids)
#   NOTE: The compiled harness and ruy kernels use AVX-512 instructions.
#         Running on CPUs without AVX-512 will cause SIGILL.
#         Tested on Stampede3 SPR partition (Intel Xeon Platinum 8480+).
#
# TensorFlow version: v2.15.0
#
# Usage:
#   source scripts/config.sh
#   bash scripts/setup_benchmark/setup_tinymlperf.sh
#
# What this script does:
#   1. Clones TensorFlow v2.15.0 (shallow) to $TFLITE_SRC_DIR
#   2. Patches psimd CMakeLists.txt for CMake 4.x compatibility
#   3. Configures TFLite CMake build (CPU only, no GPU/NNAPI)
#   4. Builds libtensorflow-lite.a and all companion static libs
#   5. Compiles tinyml_harness binary and validates all three benchmarks
#
# Output:
#   $TFLITE_BUILD_DIR/libtensorflow-lite.a   (and companion libs)
#   $REPO_ROOT/scripts/tinymlperf/tinyml_harness
#
# Replication notes for non-Stampede3 systems:
#   - Requires GCC >= 13, CMake >= 3.16
#   - If CPU lacks AVX-512, rebuild ruy without AVX-512:
#     add -DRUY_ENABLE_AVX512=OFF to the cmake configure step
#   - GitHub must be reachable for TensorFlow clone and FetchContent deps
# =============================================================================

set -euo pipefail

# ---------------------------------------------------------------------------
# Source config if not already sourced
# ---------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"

if [[ -z "${PIN_ROOT:-}" ]]; then
    echo "[setup_tinymlperf] Sourcing config.sh..."
    source "${REPO_ROOT}/scripts/config.sh"
fi

# ---------------------------------------------------------------------------
# Paths
# ---------------------------------------------------------------------------
# TFLITE_SRC_DIR and TFLITE_BUILD_DIR come from config.sh.
# Defaults: ${REPO_ROOT}/tflite/tensorflow_src and ${REPO_ROOT}/tflite/build
# Override by setting them before sourcing config.sh, e.g.:
#   export TFLITE_SRC_DIR=/work2/.../tensorflow_src
#   source scripts/config.sh
HARNESS_SRC="${REPO_ROOT}/scripts/tinymlperf/tinyml_harness.cpp"
HARNESS_BIN="${REPO_ROOT}/scripts/tinymlperf/tinyml_harness"
TINY_MODELS="${REPO_ROOT}/MLPerf/tiny/benchmark/training"

TF_VERSION="v2.15.0"

# ---------------------------------------------------------------------------
# Module loading
# ---------------------------------------------------------------------------
echo "[setup_tinymlperf] Loading modules..."
module load gcc/13.2.0 cmake/4.1.1 ninja/1.13.1 2>/dev/null || true

# Verify tools
gcc --version | head -1
cmake --version | head -1

# ---------------------------------------------------------------------------
# Step 1: Clone TensorFlow (shallow)
# ---------------------------------------------------------------------------
if [[ -f "${TFLITE_SRC_DIR}/tensorflow/lite/CMakeLists.txt" ]]; then
    echo "[setup_tinymlperf] TensorFlow source already present at ${TFLITE_SRC_DIR}, skipping clone."
else
    echo "[setup_tinymlperf] Cloning TensorFlow ${TF_VERSION} (shallow)..."
    git clone --depth=1 --branch "${TF_VERSION}" \
        https://github.com/tensorflow/tensorflow.git \
        "${TFLITE_SRC_DIR}"
    echo "[setup_tinymlperf] Clone complete."
fi

# ---------------------------------------------------------------------------
# Step 2: Configure TFLite CMake build
# ---------------------------------------------------------------------------
mkdir -p "${TFLITE_BUILD_DIR}"

if [[ -f "${TFLITE_BUILD_DIR}/libtensorflow-lite.a" ]]; then
    echo "[setup_tinymlperf] libtensorflow-lite.a already exists, skipping CMake build."
else
    echo "[setup_tinymlperf] Configuring TFLite CMake build..."
    cd "${TFLITE_BUILD_DIR}"

    # Pre-populate psimd source dir with patched CMakeLists.txt
    # Required because CMake 4.x removed compatibility with cmake_minimum_required < 3.5
    # and psimd declares an old version. PSIMD_SOURCE_DIR tells TFLite's cmake to skip
    # the FetchContent download and use our pre-patched version instead.
    if [[ ! -f "${TFLITE_BUILD_DIR}/psimd-source/CMakeLists.txt" ]]; then
        echo "[setup_tinymlperf] Patching psimd for CMake 4.x compatibility..."
        mkdir -p "${TFLITE_BUILD_DIR}/psimd-source"
        curl -s https://raw.githubusercontent.com/Maratyszcza/psimd/master/CMakeLists.txt \
            | sed 's/cmake_minimum_required(VERSION [0-9][0-9.]*/cmake_minimum_required(VERSION 3.5/' \
            > "${TFLITE_BUILD_DIR}/psimd-source/CMakeLists.txt"
    fi

    cmake "${TFLITE_SRC_DIR}/tensorflow/lite" \
        -DCMAKE_BUILD_TYPE=Release \
        -DTFLITE_ENABLE_GPU=OFF \
        -DTFLITE_ENABLE_NNAPI=OFF \
        -DTFLITE_ENABLE_XNNPACK=ON \
        -DCMAKE_C_COMPILER=gcc \
        -DCMAKE_CXX_COMPILER=g++ \
        -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
        -DPSIMD_SOURCE_DIR="${TFLITE_BUILD_DIR}/psimd-source" \
        2>&1 | tail -5

    echo "[setup_tinymlperf] CMake configure complete."

    # ---------------------------------------------------------------------------
    # Step 3: Build TFLite (submit as SLURM job if not in interactive session)
    # ---------------------------------------------------------------------------
    NCORES=$(nproc 2>/dev/null || echo 8)

    echo "[setup_tinymlperf] Building TFLite with ${NCORES} cores..."
    echo "[setup_tinymlperf] This will take 15-30 minutes..."

    make -j"${NCORES}" 2>&1
    echo "[setup_tinymlperf] TFLite build complete."
fi

# Verify the main library exists
if [[ ! -f "${TFLITE_BUILD_DIR}/libtensorflow-lite.a" ]]; then
    echo "[setup_tinymlperf] ERROR: libtensorflow-lite.a not found after build!"
    exit 1
fi
echo "[setup_tinymlperf] libtensorflow-lite.a: $(du -sh ${TFLITE_BUILD_DIR}/libtensorflow-lite.a | cut -f1)"

# ---------------------------------------------------------------------------
# Step 4: Compile tinyml_harness
# ---------------------------------------------------------------------------
echo "[setup_tinymlperf] Compiling tinyml_harness..."

if [[ ! -f "${HARNESS_SRC}" ]]; then
    echo "[setup_tinymlperf] ERROR: ${HARNESS_SRC} not found!"
    echo "  Make sure tinyml_harness.cpp is present in scripts/tinymlperf/"
    exit 1
fi

g++ -O2 -std=c++17 \
    -o "${HARNESS_BIN}" \
    "${HARNESS_SRC}" \
    -I"${TFLITE_SRC_DIR}" \
    -I"${TFLITE_BUILD_DIR}/flatbuffers/include" \
    -I"${TFLITE_BUILD_DIR}/_deps/abseil-cpp-src" \
    -Wl,--start-group \
    "${TFLITE_BUILD_DIR}/libtensorflow-lite.a" \
    "${TFLITE_BUILD_DIR}"/_deps/ruy-build/ruy/libruy_*.a \
    "${TFLITE_BUILD_DIR}"/_deps/ruy-build/ruy/profiler/libruy_profiler_*.a \
    "${TFLITE_BUILD_DIR}"/_deps/xnnpack-build/libXNNPACK.a \
    "${TFLITE_BUILD_DIR}/pthreadpool/libpthreadpool.a" \
    "${TFLITE_BUILD_DIR}"/_deps/flatbuffers-build/libflatbuffers.a \
    "${TFLITE_BUILD_DIR}"/_deps/fft2d-build/libfft2d_fftsg.a \
    "${TFLITE_BUILD_DIR}"/_deps/fft2d-build/libfft2d_fftsg2d.a \
    "${TFLITE_BUILD_DIR}"/_deps/fft2d-build/libfft2d_alloc.a \
    "${TFLITE_BUILD_DIR}"/_deps/farmhash-build/libfarmhash.a \
    "${TFLITE_BUILD_DIR}"/_deps/cpuinfo-build/libcpuinfo.a \
    "${TFLITE_BUILD_DIR}"/_deps/cpuinfo-build/libcpuinfo_internals.a \
    "${TFLITE_BUILD_DIR}"/_deps/gemmlowp-build/libeight_bit_int_gemm.a \
    "${TFLITE_BUILD_DIR}"/_deps/abseil-cpp-build/absl/base/libabsl_*.a \
    "${TFLITE_BUILD_DIR}"/_deps/abseil-cpp-build/absl/strings/libabsl_*.a \
    "${TFLITE_BUILD_DIR}"/_deps/abseil-cpp-build/absl/synchronization/libabsl_*.a \
    "${TFLITE_BUILD_DIR}"/_deps/abseil-cpp-build/absl/log/libabsl_*.a \
    "${TFLITE_BUILD_DIR}"/_deps/abseil-cpp-build/absl/status/libabsl_*.a \
    "${TFLITE_BUILD_DIR}"/_deps/abseil-cpp-build/absl/hash/libabsl_*.a \
    "${TFLITE_BUILD_DIR}"/_deps/abseil-cpp-build/absl/numeric/libabsl_*.a \
    "${TFLITE_BUILD_DIR}"/_deps/abseil-cpp-build/absl/time/libabsl_*.a \
    "${TFLITE_BUILD_DIR}"/_deps/abseil-cpp-build/absl/types/libabsl_*.a \
    "${TFLITE_BUILD_DIR}"/_deps/abseil-cpp-build/absl/debugging/libabsl_*.a \
    "${TFLITE_BUILD_DIR}"/_deps/abseil-cpp-build/absl/profiling/libabsl_*.a \
    "${TFLITE_BUILD_DIR}"/_deps/abseil-cpp-build/absl/random/libabsl_*.a \
    "${TFLITE_BUILD_DIR}"/_deps/abseil-cpp-build/absl/crc/libabsl_*.a \
    "${TFLITE_BUILD_DIR}"/_deps/abseil-cpp-build/absl/container/libabsl_*.a \
    "${TFLITE_BUILD_DIR}"/_deps/abseil-cpp-build/absl/flags/libabsl_*.a \
    -Wl,--end-group \
    -Wl,-rpath,"${TFLITE_BUILD_DIR}" \
    -lpthread -ldl -lm

echo "[setup_tinymlperf] Compilation successful."

# ---------------------------------------------------------------------------
# Step 5: Verify binary and validate all three benchmarks
# ---------------------------------------------------------------------------
echo "[setup_tinymlperf] Checking for missing shared libraries..."
MISSING=$(ldd "${HARNESS_BIN}" | grep "not found" || true)
if [[ -n "${MISSING}" ]]; then
    echo "[setup_tinymlperf] WARNING: Missing libraries detected:"
    echo "${MISSING}"
    echo "  Add the GCC lib path: export LD_LIBRARY_PATH=/opt/apps/gcc/13.2.0/lib64:\$LD_LIBRARY_PATH"
else
    echo "[setup_tinymlperf] ldd: all libraries found."
fi

echo ""
echo "[setup_tinymlperf] Validating benchmarks (10 iterations each)..."

for bench in ic kws ad; do
    case "${bench}" in
        ic)  MODEL="${TINY_MODELS}/image_classification/trained_models/pretrainedResnet.tflite" ;;
        kws) MODEL="${TINY_MODELS}/keyword_spotting/trained_models/kws_ref_model_float32.tflite" ;;
        ad)  MODEL="${TINY_MODELS}/anomaly_detection/trained_models/ad01_fp32.tflite" ;;
    esac

    echo "--- ${bench} ---"
    if "${HARNESS_BIN}" "${MODEL}" "${bench}" 10 2>&1 | grep -E "Done\.|ERROR"; then
        echo "[setup_tinymlperf] ${bench}: OK"
    else
        echo "[setup_tinymlperf] ${bench}: FAILED"
        exit 1
    fi
done

echo ""
echo "============================================================"
echo "[setup_tinymlperf] Setup complete!"
echo "  Harness binary: ${HARNESS_BIN}"
echo "  Models:"
echo "    IC : ${TINY_MODELS}/image_classification/trained_models/pretrainedResnet.tflite"
echo "    KWS: ${TINY_MODELS}/keyword_spotting/trained_models/kws_ref_model_float32.tflite"
echo "    AD : ${TINY_MODELS}/anomaly_detection/trained_models/ad01_fp32.tflite"
echo ""
echo "  Next step: bash scripts/run/run_tinymlperf_trace.sh -b ic|kws|ad"
echo "============================================================"