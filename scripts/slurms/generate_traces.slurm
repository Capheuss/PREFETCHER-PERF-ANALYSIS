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

#SBATCH -J GEN_Trace                            # Job name
#SBATCH -o job_files/gen_trace_${BENCHMARK}_%j.o          # stdout output file
#SBATCH -e job_files/gen_trace_${BENCHMARK}_%j.e          # stderr error file
#SBATCH -N 1                                    # Total # of nodes
#SBATCH -n 1                                    # Total # of mpi tasks
#SBATCH -t 8:00:00                              # Runtime:
                                                #   feedsim:  ~3-4h
                                                #   taobench: ~4-5h
                                                #   django:   ~5-6h
#SBATCH --mail-type=all                         # Email at begin, end, and fail
#SBATCH --mail-user=${EMAIL}                    # Set via config.sh + --export=ALL
#SBATCH -A CCR26004                             # Allocation name

# ---------------------------------------------------
# Environment setup
# ---------------------------------------------------
# All tool paths (PIN_ROOT, SIMPOINT_SRC, REPO_ROOT, etc.) are passed in via
# --export=ALL from generate_traces.sh. Re-source config.sh using SLURM_SUBMIT_DIR
# (the repo root) in case any variables are missing from the environment.
source "${SLURM_SUBMIT_DIR}/scripts/config.sh"

cd "${REPO_ROOT}"
mkdir -p job_files vectors

# Load modules
module load gcc/13.2.0 cmake/4.1.1

# Apply exported overrides (passed from generate_traces.sh)
INTERVAL="${INTERVAL:-200000000}"
TRACE_LEN="${TRACE_LEN:-250000000}"
WARMUP="${WARMUP:-60}"
MAXK="${MAXK:-30}"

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

bash "scripts/run/run_${BENCHMARK}_trace.sh" \
    --mode bbv \
    --interval "${INTERVAL}" \
    --warmup "${WARMUP}"

if ! [ -f "${VECTORS_DIR}/${BENCHMARK}.T.0.bb" ]; then
    echo "ERROR: BBV file not generated: ${VECTORS_DIR}/${BENCHMARK}.T.0.bb"
    exit 1
fi
echo "BBV collection complete: $(date)"

# ---------------------------------------------------
# Step 2: Run SimPoint
# ---------------------------------------------------
echo ""
echo "[Step 2/3] Running SimPoint phase analysis..."
echo "Started: $(date)"

${SIMPOINT} \
    -loadFVFile "${VECTORS_DIR}/${BENCHMARK}.T.0.bb" \
    -saveSimpoints "${VECTORS_DIR}/${BENCHMARK}.T.0.simpoints" \
    -saveSimpointWeights "${VECTORS_DIR}/${BENCHMARK}.T.0.weights" \
    -maxK "${MAXK}"

if ! [ -f "${VECTORS_DIR}/${BENCHMARK}.T.0.simpoints" ]; then
    echo "ERROR: SimPoint output not generated."
    exit 1
fi

echo "SimPoint complete: $(date)"
echo "Simulation points identified:"
cat "${VECTORS_DIR}/${BENCHMARK}.T.0.simpoints"

# ---------------------------------------------------
# Step 3: Generate ChampSim traces
# ---------------------------------------------------
echo ""
echo "[Step 3/3] Generating ChampSim traces..."
echo "Started: $(date)"

bash "scripts/run/run_${BENCHMARK}_trace.sh" \
    --mode trace \
    --interval "${INTERVAL}" \
    --trace-len "${TRACE_LEN}" \
    --warmup "${WARMUP}"

echo ""
echo "============================================"
echo "  Trace generation complete!"
echo "  Finished:  $(date)"
echo "  Traces:    ${TRACES_DIR}/${BENCHMARK}/"
ls -lh "${TRACES_DIR}/${BENCHMARK}/"
echo "============================================"

# ---------------------------------------------------
