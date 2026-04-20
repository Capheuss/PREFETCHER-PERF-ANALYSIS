#!/bin/bash
#----------------------------------------------------
# SLURM job script for ChampSim trace generation pipeline
#   for TACC Stampede3 SKX nodes
#
# Do not submit this script directly. Use generate_traces.sh:
#   bash scripts/generate_traces.sh -b feedsim
#   bash scripts/generate_traces.sh -b taobench -q skx-dev
#
# Parameters are passed in via --export from generate_traces.sh:
#   BENCHMARK   — feedsim, taobench, or django
#   INTERVAL    — BBV interval size (default: 200000000)
#   TRACE_LEN   — instructions to trace per simpoint (default: 250000000)
#   WARMUP      — server warmup seconds (default: 60)
#   MAXK        — max SimPoint clusters (default: 30)
#   EMAIL       — sourced from scripts/config.sh via --export=ALL
#   PIN_ROOT    — sourced from scripts/config.sh via --export=ALL
#   SIMPOINT_SRC — sourced from scripts/config.sh via --export=ALL
#----------------------------------------------------

#SBATCH -N 1                                    # Total # of nodes
#SBATCH -n 1                                    # Total # of mpi tasks
#SBATCH -t 15:00:00                              # Max Runtime
#SBATCH --mail-type=all                         # Email at begin, end, and fail
#SBATCH -A CCR26004                             # Allocation name

# ---------------------------------------------------
# Environment setup
# ---------------------------------------------------
# Source config first to get REPO_ROOT and all tool paths
# PIN_ROOT and SIMPOINT_SRC are passed in via --export=ALL from generate_traces.sh
# SLURM_SUBMIT_DIR is the directory from which sbatch was called (the repo root)
source "${SLURM_SUBMIT_DIR}/scripts/config.sh"

cd "${REPO_ROOT}"
mkdir -p job_files vectors

# Load modules
module load gcc/13.2.0 cmake/4.1.1

# Rebuild PIN tools if source is newer than binary
echo "Checking PIN tools..."
BBV_SRC="${REPO_ROOT}/bbv_tracer/bbtrace.cpp"
BBV_BIN="${REPO_ROOT}/bbv_tracer/obj-intel64/bbtrace.so"
if [ ! -f "${BBV_BIN}" ] || [ "${BBV_SRC}" -nt "${BBV_BIN}" ]; then
    echo "Rebuilding bbtrace.so..."
    cd "${REPO_ROOT}/bbv_tracer"
    make PIN_ROOT="${PIN_ROOT}" TARGET=intel64 obj-intel64/bbtrace.so
    cd "${REPO_ROOT}"
else
    echo "bbtrace.so is up to date."
fi

TRACER_SRC="${REPO_ROOT}/ChampSim/tracer/pin/champsim_tracer.cpp"
TRACER_BIN="${REPO_ROOT}/ChampSim/tracer/pin/obj-intel64/champsim_tracer.so"
if [ ! -f "${TRACER_BIN}" ] || [ "${TRACER_SRC}" -nt "${TRACER_BIN}" ]; then
    echo "Rebuilding champsim_tracer.so..."
    cd "${REPO_ROOT}/ChampSim/tracer/pin"
    make PIN_ROOT="${PIN_ROOT}"
    cd "${REPO_ROOT}"
else
    echo "champsim_tracer.so is up to date."
fi

# Apply exported overrides (passed from generate_traces.sh)
INTERVAL="${INTERVAL:-200000000}"
TRACE_LEN="${TRACE_LEN:-250000000}"
WARMUP="${WARMUP:-30}"
MAXK="${MAXK:-3}"
BBV_DURATION="${BBV_DURATION:-600}"  # seconds to collect BBVs (default 10 min)

# ---------------------------------------------------
# Validate
# ---------------------------------------------------
if [ -z "${BENCHMARK:-}" ]; then
    echo "ERROR: BENCHMARK not set. Submit via generate_traces.sh."
    exit 1
fi

echo "============================================"
echo "  DCPerf ChampSim Trace Generation"
echo "  Benchmark: ${BENCHMARK}"
echo "  Interval:  ${INTERVAL}"
echo "  TraceLEN:  ${TRACE_LEN}"
echo "  Warmup:    ${WARMUP}s"
echo "  MaxK:      ${MAXK}"
echo "  Job ID:    ${SLURM_JOB_ID}"
echo "  Started:   $(date)"
echo "============================================"

# ---------------------------------------------------
# Step 1: Collect BBVs
# ---------------------------------------------------
echo ""
echo "[Step 1/3] Collecting BBVs with PIN..."
echo "Started: $(date)"

# Remove stale files from previous runs to prevent old data being used
mkdir -p "${VECTORS_DIR}/BBVs"
rm -f "${VECTORS_DIR}/BBVs/${BENCHMARK}.T.0.bb"
rm -f "${VECTORS_DIR}/simpoints/${BENCHMARK}.T.0.simpoints"
rm -f "${VECTORS_DIR}/weights/${BENCHMARK}.T.0.weights"
echo "Cleared stale BBV/simpoint files."

case "${BENCHMARK}" in
    tinymlperf_ic|tinymlperf_kws|tinymlperf_ad)
        bash "scripts/run/run_tinymlperf_trace.sh" \
            --mode bbv \
            --benchmark "${BENCHMARK}" \
            --interval "${INTERVAL}"
        ;;
    *)
        bash "scripts/run/run_${BENCHMARK}_trace.sh" \
            --mode bbv \
            --interval "${INTERVAL}" \
            --warmup "${WARMUP}" \
            --bbv-duration "${BBV_DURATION}"
        ;;
esac

if ! [ -f "${VECTORS_DIR}/BBVs/${BENCHMARK}.T.0.bb" ]; then
    echo "ERROR: BBV file not generated: ${VECTORS_DIR}/BBVs/${BENCHMARK}.T.0.bb"
    exit 1
fi
echo "BBV collection complete: $(date)"

# ---------------------------------------------------
# Step 2: Run SimPoint
# ---------------------------------------------------
echo ""
echo "[Step 2/3] Running SimPoint phase analysis..."
echo "Started: $(date)"

mkdir -p "${VECTORS_DIR}/simpoints"
mkdir -p "${VECTORS_DIR}/weights"

${SIMPOINT} \
    -loadFVFile "${VECTORS_DIR}/BBVs/${BENCHMARK}.T.0.bb" \
    -saveSimpoints "${VECTORS_DIR}/simpoints/${BENCHMARK}.T.0.simpoints" \
    -saveSimpointWeights "${VECTORS_DIR}/weights/${BENCHMARK}.T.0.weights" \
    -maxK "${MAXK}"

if ! [ -f "${VECTORS_DIR}/simpoints/${BENCHMARK}.T.0.simpoints" ]; then
    echo "ERROR: SimPoint output not generated."
    exit 1
fi

echo "SimPoint complete: $(date)"
echo "Simulation points identified:"
cat "${VECTORS_DIR}/simpoints/${BENCHMARK}.T.0.simpoints"

# ---------------------------------------------------
# Step 3: Generate ChampSim traces
# ---------------------------------------------------
echo ""
echo "[Step 3/3] Generating ChampSim traces..."
echo "Started: $(date)"

case "${BENCHMARK}" in
    tinymlperf_ic|tinymlperf_kws|tinymlperf_ad)
        bash "scripts/run/run_tinymlperf_trace.sh" \
            --mode trace \
            --benchmark "${BENCHMARK}" \
            --interval "${INTERVAL}" \
            --trace-len "${TRACE_LEN}"
        ;;
    *)
        bash "scripts/run/run_${BENCHMARK}_trace.sh" \
            --mode trace \
            --interval "${INTERVAL}" \
            --trace-len "${TRACE_LEN}" \
            --warmup "${WARMUP}"
        ;;
esac

echo ""
echo "============================================"
echo "  Trace generation complete!"
echo "  Finished:  $(date)"
case "${BENCHMARK}" in
    tinymlperf_ic|tinymlperf_kws|tinymlperf_ad)
        BENCH_SHORT="${BENCHMARK#tinymlperf_}"
        echo "  Traces:    ${REPO_ROOT}/traces/tinymlperf/${BENCH_SHORT}/"
        ls -lh "${REPO_ROOT}/traces/tinymlperf/${BENCH_SHORT}/"
        ;;
    *)
        echo "  Traces:    ${DCPERF_TRACES_DIR}/${BENCHMARK}/"
        ls -lh "${DCPERF_TRACES_DIR}/${BENCHMARK}/"
        ;;
esac
echo "============================================"

# ---------------------------------------------------
