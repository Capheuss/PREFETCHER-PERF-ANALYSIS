#!/bin/bash
# run_tinymlperf_trace.sh
# TinyMLPerf inference trace generation pipeline for ChampSim.
# Handles BBV collection and ChampSim trace generation for the three
# TinyMLPerf benchmarks: ic (ResNet), kws (DS-CNN), ad (AutoEncoder).
#
# Called by generate_traces.slurm — do not invoke directly.
#
# Usage:
#   bash scripts/run/run_tinymlperf_trace.sh --mode bbv   --benchmark tinymlperf_ic
#   bash scripts/run/run_tinymlperf_trace.sh --mode trace --benchmark tinymlperf_ic
#
# Prerequisites:
#   source scripts/config.sh
#   Harness must be built: bash scripts/setup_benchmark/setup_tinymlperf.sh
#
# Key design decisions vs DCPerf run scripts:
#   - TinyMLPerf benchmarks are run-to-completion inference jobs, not servers.
#     PIN wraps the binary from the start (not -pid attach) — no warmup needed.
#   - The harness runs single-threaded (SetNumThreads=1, no delegates) so
#     champsim_tracer's global atomic instrCount gives correct simpoint counts.
#   - --warmup and --bbv-duration are accepted but ignored — they are DCPerf
#     server concepts with no equivalent here. generate_traces.slurm passes
#     them uniformly; silently ignoring avoids special-casing in the SLURM script.
#   - --benchmark is required because one script handles ic, kws, and ad,
#     unlike DCPerf where each benchmark has its own script.

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../config.sh"

# ============================================================
# Configuration
# ============================================================
MODE="bbv"
BENCHMARK_FULL=""
INTERVAL=200000000
TRACE_LEN=250000000
ITERATIONS=""       # auto-set per benchmark below if not specified

# Parse arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        --mode)         MODE="$2";           shift 2 ;;
        --benchmark)    BENCHMARK_FULL="$2"; shift 2 ;;
        --interval)     INTERVAL="$2";       shift 2 ;;
        --trace-len)    TRACE_LEN="$2";      shift 2 ;;
        --iterations)   ITERATIONS="$2";     shift 2 ;;
        --warmup)       shift 2 ;;           # accepted, ignored (DCPerf server concept)
        --bbv-duration) shift 2 ;;           # accepted, ignored (DCPerf server concept)
        *) echo "Unknown option: $1"; exit 1 ;;
    esac
done

# ============================================================
# Validate and resolve benchmark
# ============================================================
if [ -z "${BENCHMARK_FULL}" ]; then
    echo "ERROR: --benchmark <tinymlperf_ic|tinymlperf_kws|tinymlperf_ad> is required"
    exit 1
fi

# Strip tinymlperf_ prefix -> ic, kws, ad
BENCH="${BENCHMARK_FULL#tinymlperf_}"

TINY_MODELS="${REPO_ROOT}/MLPerf/tiny/benchmark/training"

case "${BENCH}" in
    ic)
        MODEL="${TINY_MODELS}/image_classification/trained_models/pretrainedResnet.tflite"
        [ -z "${ITERATIONS}" ] && ITERATIONS=5000
        ;;
    kws)
        MODEL="${TINY_MODELS}/keyword_spotting/trained_models/kws_ref_model_float32.tflite"
        [ -z "${ITERATIONS}" ] && ITERATIONS=10000
        ;;
    ad)
        # AD runs ~40K iter/s — needs more iterations to generate sufficient BBV intervals
        MODEL="${TINY_MODELS}/anomaly_detection/trained_models/ad01_fp32.tflite"
        [ -z "${ITERATIONS}" ] && ITERATIONS=1000000
        ;;
    *)
        echo "ERROR: Unknown benchmark '${BENCHMARK_FULL}'."
        echo "  Must be one of: tinymlperf_ic, tinymlperf_kws, tinymlperf_ad"
        exit 1
        ;;
esac

HARNESS="${REPO_ROOT}/scripts/tinymlperf/tinyml_harness"
BBV_OUT="${VECTORS_DIR}/BBVs/${BENCHMARK_FULL}"          # PIN -o arg (no .bb extension)
BBV_FILE="${VECTORS_DIR}/BBVs/${BENCHMARK_FULL}.T.0.bb"
SP_FILE="${VECTORS_DIR}/simpoints/${BENCHMARK_FULL}.T.0.simpoints"
WT_FILE="${VECTORS_DIR}/weights/${BENCHMARK_FULL}.T.0.weights"
TRACE_DIR="${REPO_ROOT}/traces/tinymlperf/${BENCH}"

# ============================================================
# Validate tools and inputs
# ============================================================
if ! [ -f "${HARNESS}" ]; then
    echo "ERROR: tinyml_harness not found at ${HARNESS}"
    echo "Run: bash scripts/setup_benchmark/setup_tinymlperf.sh"
    exit 1
fi

if ! [ -f "${MODEL}" ]; then
    echo "ERROR: Model not found at ${MODEL}"
    exit 1
fi

mkdir -p "${VECTORS_DIR}/BBVs"
mkdir -p "${VECTORS_DIR}/simpoints"
mkdir -p "${VECTORS_DIR}/weights"
mkdir -p "${TRACE_DIR}"

echo "============================================"
echo "  TinyMLPerf Trace Collection (mode: ${MODE})"
echo "  Benchmark:  ${BENCHMARK_FULL}"
echo "  Model:      ${MODEL}"
echo "  Iterations: ${ITERATIONS}"
echo "  Interval:   ${INTERVAL}"
[ "${MODE}" = "trace" ] && echo "  Trace len:  ${TRACE_LEN}"
echo "============================================"

if [ "${MODE}" = "bbv" ]; then
    echo "[1/1] Collecting BBVs with PIN bbtrace..."
    rm -f "${BBV_FILE}"

    ${PIN} -t "${BBV_TOOL}" \
        -o "${BBV_OUT}" \
        -interval "${INTERVAL}" \
        -- "${HARNESS}" "${MODEL}" "${BENCH}" "${ITERATIONS}"

    if ! [ -f "${BBV_FILE}" ]; then
        echo "ERROR: BBV file not generated: ${BBV_FILE}"
        exit 1
    fi

    echo ""
    echo "BBV collection complete."
    echo "  Output:    ${BBV_FILE}"
    echo "  File size: $(du -sh ${BBV_FILE} | cut -f1)"
    echo "  Intervals: $(wc -l < ${BBV_FILE})"
    echo ""
    echo "Next step — run SimPoint (handled by generate_traces.slurm):"
    echo "  \${SIMPOINT} \\"
    echo "      -loadFVFile ${BBV_FILE} \\"
    echo "      -saveSimpoints ${SP_FILE} \\"
    echo "      -saveSimpointWeights ${WT_FILE} \\"
    echo "      -maxK 3"

elif [ "${MODE}" = "trace" ]; then
    # ============================================================
    # ChampSim Trace Generation — single pass, all simpoints
    # ============================================================
    if ! [ -f "${SP_FILE}" ]; then
        echo "ERROR: SimPoints file not found: ${SP_FILE}"
        echo "Run BBV collection and SimPoint first (--mode bbv)."
        exit 1
    fi

    if ! [ -f "${WT_FILE}" ]; then
        echo "ERROR: Weights file not found: ${WT_FILE}"
        exit 1
    fi

    echo "[1/1] Generating ChampSim traces with PIN champsim_tracer..."

    ${PIN} -t "${CHAMPSIM_TRACER}" \
        -simpoints "${SP_FILE}" \
        -weights   "${WT_FILE}" \
        -output    "${TRACE_DIR}" \
        -benchmark "${BENCHMARK_FULL}" \
        -trace_len "${TRACE_LEN}" \
        -interval  "${INTERVAL}" \
        -- "${HARNESS}" "${MODEL}" "${BENCH}" "${ITERATIONS}"

    # Validate trace count matches simpoint count
    EXPECTED=$(wc -l < "${SP_FILE}")
    ACTUAL=$(find "${TRACE_DIR}" -name "*.champsimtrace.xz" | wc -l)
    echo ""
    if [ "${ACTUAL}" -lt "${EXPECTED}" ]; then
        echo "WARNING: Only ${ACTUAL}/${EXPECTED} simpoints were traced — PIN may have exited early."
        echo "  Check that ITERATIONS is large enough to reach all simpoint windows."
    else
        echo "All ${ACTUAL} simpoints traced successfully."
    fi

    # Compress any uncompressed trace files (champsim_tracer may output raw files)
    echo "Compressing trace files..."
    for raw_file in "${TRACE_DIR}"/*.champsimtrace.xz; do
        [ -f "${raw_file}" ] || continue
        filename=$(basename "${raw_file}")
        raw_unext="${TRACE_DIR}/${filename%.xz}"
        mv "${raw_file}" "${raw_unext}"
        echo "  Compressing ${filename}..."
        xz -T0 "${raw_unext}"
        SIZE=$(du -sh "${raw_unext}.xz" | cut -f1)
        echo "  Done: ${filename} (${SIZE})"
    done

    echo ""
    echo "Traces:"
    ls -lh "${TRACE_DIR}/"

else
    echo "ERROR: Unknown mode '${MODE}'. Use --mode bbv or --mode trace."
    exit 1
fi