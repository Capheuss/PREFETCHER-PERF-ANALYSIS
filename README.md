# Prefetcher Performance Analysis
### Authors: Christopher Rodolph ([@Capheuss](https://github.com/Capheuss)) · Grace Li ([@WinterDraken](https://github.com/WinterDraken))

---

## Overview

This repository contains a prefetcher performance analysis, originally developed as the final project for ECE382N (Spring 2026) by Christopher Rodolph and Grace Li. It uses [ChampSim](https://github.com/Capheuss/ChampSim) as the microarchitecture simulator and [AutoChamp](https://github.com/Capheuss/autochamp) to automate building, launching, and collecting simulation results on TACC Stampede3.

The project evaluates prefetcher performance across two workload classes:

- **DCPerf** — datacenter server workloads (Django, FeedSim, TaoBench)
- **TinyMLPerf** — embedded ML inference workloads (ResNet/IC, DS-CNN/KWS, AutoEncoder/AD)

The full pipeline is:
**Workload binaries → PIN (BBV collection) → SimPoint (phase analysis) → ChampSim traces → ChampSim simulation**

```
PREFETCHER-PERF-ANALYSIS/
├── benchmarks_data/          # Runtime data (gitignored)
│   └── django/               # Django runtime data (Cassandra, Java 8, memcached)
├── bbv_tracer/               # BBV PIN tool source for SimPoint BBV collection
├── job_files/                # Temporary SLURM job files (auto-generated)
├── results/                  # Simulation output, organized by date and run index
├── scripts/                  # Utility and setup scripts
│   ├── config.sh             # Central tool path configuration (source before running pipeline)
│   ├── setup_tools.sh        # Builds bbtrace.so, SimPoint, and ChampSim tracer
│   ├── generate_traces.sh    # Submits trace generation SLURM job (DCPerf + TinyMLPerf)
│   ├── download_spectraces.sh # Submits SPEC trace download SLURM job
│   ├── add_workloads.sh      # Generates cvp_subset.txt from trace directories
│   ├── setup_benchmark/      # Benchmark build scripts
│   │   ├── setup_feedsim.sh
│   │   ├── setup_taobench.sh
│   │   ├── setup_django.sh
│   │   ├── setup_tinymlperf.sh   # Builds TFLite + tinyml_harness binary
│   │   └── installation_patches/ # Patched DCPerf install scripts for Stampede3
│   │       ├── install_feedsim.sh
│   │       ├── install_tao_bench_x86_64.sh
│   │       ├── install_django_workload.sh
│   │       └── install_django_workload_x86_64_centos9.sh
│   ├── run/                  # Benchmark trace collection scripts (BBV + ChampSim)
│   │   ├── run_feedsim_trace.sh
│   │   ├── run_taobench_trace.sh
│   │   ├── run_django_trace.sh
│   │   └── run_tinymlperf_trace.sh  # Handles ic, kws, and ad via --benchmark flag
│   ├── slurms/               # SLURM job scripts
│   │   ├── generate_traces.slurm
│   │   └── download_spectraces.slurm
│   └── tinymlperf/           # TinyMLPerf inference harness
│       ├── tinyml_harness.cpp    # Native TFLite inference harness source
│       └── tinyml_harness        # Compiled binary (x86-64, AVX-512, Stampede3 SPR)
├── vectors/                  # BBV output files for SimPoint (gitignored)
└── traces/                   # ChampSim trace files (not tracked; generated or downloaded locally)
    ├── cpu2006/              # SPEC CPU2006 traces
    ├── cpu2017/              # SPEC CPU2017 traces
    ├── dcperf/               # DCPerf traces (FeedSim, TaoBench, Django)
    └── tinymlperf/           # TinyMLPerf traces (ic, kws, ad)
```

---

## Dependencies

- [ChampSim](https://github.com/Capheuss/ChampSim) — included as a submodule
- [AutoChamp](https://github.com/Capheuss/autochamp) — included as a submodule under ChampSim
- [DCPerf](https://github.com/facebookresearch/DCPerf) — included as a submodule
- [TinyMLPerf](https://github.com/mlcommons/tiny) — included as a submodule at `MLPerf/tiny`
- Python 3
- Intel PIN — for BBV collection and trace generation (user-provided)
- SimPoint 3.2 — for phase analysis (built by `setup_tools.sh`)
- TensorFlow Lite v2.15.0 — built from source by `setup_tinymlperf.sh`
- TACC Stampede3 access with a valid allocation (`CCR26004`)

---

## Getting Started

### 1. Clone and Initialize Submodules

```bash
git clone --recurse-submodules https://github.com/Capheuss/PREFETCHER-PERF-ANALYSIS.git
cd PREFETCHER-PERF-ANALYSIS
```

Or if already cloned:
```bash
git submodule update --init --recursive
```

### 2. Obtain ChampSim Traces

SPEC traces are **not stored in this repository** and must be downloaded separately. Two options:

**Option A — Submit a SLURM batch job (recommended):**
```bash
bash scripts/download_spectraces.sh
```

**Option B — Run directly in an `idev` session:**
```bash
source scripts/slurms/download_spectraces.slurm
```

DCPerf and TinyMLPerf traces are generated locally using the trace generation pipeline described in the [Trace Generation Pipeline](#trace-generation-pipeline) section.

### 3. Configure AutoChamp

Edit `ChampSim/autochamp_config/autochamp-config.cfg` with your TACC username and paths. See the [AutoChamp README](https://github.com/Capheuss/autochamp) for details.

### 4. Build, Launch, and Collect

AutoChamp resolves all config paths relative to the working directory, so these commands must be run from the `ChampSim/` directory:

```bash
cd ChampSim

# Build ChampSim binaries
python3 autochamp/auto-champ.py -f autochamp_config/autochamp-config.cfg -b

# Launch simulations
python3 autochamp/auto-champ.py -f autochamp_config/autochamp-config.cfg -l

# Collect results
python3 autochamp/auto-champ.py -f autochamp_config/autochamp-config.cfg -c
```

---

## Building DCPerf Benchmarks from Source (Stampede3)

The setup scripts handle the entire build process: loading modules, patching install scripts, and compiling. Benchmarks are built in-place within the DCPerf submodule and run directly from there. Django runtime data (Cassandra, Java 8, memcached) is stored in `benchmarks_data/django/` which is gitignored.

### Setup Scripts

```bash
# FeedSim (10-20 minutes)
bash scripts/setup_benchmark/setup_feedsim.sh

# Django (20-30 minutes)
bash scripts/setup_benchmark/setup_django.sh

# TaoBench (20-30 minutes)
bash scripts/setup_benchmark/setup_taobench.sh
```

Each script:
1. Copies a patched install script from `scripts/setup_benchmark/installation_patches/` into the DCPerf submodule
2. Runs the benchpress install
3. All binaries remain in `DCPerf/benchmarks/<benchmark>/` — no separate copy step

### Installation Patches

The patched scripts in `scripts/setup_benchmark/installation_patches/` adapt DCPerf's upstream install scripts for Stampede3:

**FeedSim (`install_feedsim.sh`):**
- Fixes CMake 4.x compatibility
- Patches third-party CMake files to find locally-built dependencies
- Fixes OpenSSL 3.x API compatibility
- Removes unsupported Boost components
- Fixes zlib download URL

**Django (`install_django_workload_x86_64_centos9.sh`):**
- Downloads Java 8 JDK locally (no root needed)
- Redirects Cassandra data to `benchmarks_data/django/` (no root needed)

---

## Building TinyMLPerf Benchmarks (Stampede3)

TinyMLPerf uses a native x86-64 inference harness built on top of TensorFlow Lite. The pre-trained `.tflite` model files are included in the `MLPerf/tiny` submodule — no dataset downloads are required.

### TinyMLPerf Benchmarks

| Benchmark | Model | Input Shape | Access Pattern |
|-----------|-------|-------------|----------------|
| `tinymlperf_ic` | ResNet (CIFAR-10) | `[1,32,32,3]` float32 | Dense 2D conv, regular strides |
| `tinymlperf_kws` | DS-CNN (Speech Commands) | `[1,49,10,1]` float32 | 1D depthwise conv, temporal |
| `tinymlperf_ad` | AutoEncoder (ToyADMOS) | `[1,640]` float32 | Fully-connected, irregular |

These three benchmarks were selected to provide diverse memory access signatures for prefetcher analysis.

### Setup

```bash
# Builds TensorFlow Lite v2.15.0 from source (~30 minutes) and compiles the harness
bash scripts/setup_benchmark/setup_tinymlperf.sh
```

This script:
1. Clones TensorFlow v2.15.0 (shallow) to `${REPO_ROOT}/tflite/tensorflow_src` (default; override by setting TFLITE_SRC_DIR before sourcing config.sh)
2. Configures and builds TFLite as a static library (CPU only, no GPU/NNAPI, single-threaded)
3. Compiles `scripts/tinymlperf/tinyml_harness` and validates all three benchmarks

**Replication notes:**
- Requires GCC >= 13, CMake >= 3.16, and GitHub network access from the build node
- The compiled harness uses AVX-512 instructions (Intel Sapphire Rapids). Running on CPUs without AVX-512 will produce `SIGILL`. Rebuild with `-DRUY_ENABLE_AVX512=OFF` for older hardware.
- A pre-compiled binary is included at `scripts/tinymlperf/tinyml_harness` for use on Stampede3 SPR nodes with `module load gcc/13.2.0` — it will not be portable to other systems without rebuilding.

---

## Trace Generation Tool Setup

Three tools are required for the full PIN → SimPoint → ChampSim pipeline.

### Tool Locations and Configuration

Before building or running any pipeline scripts, update the path variables in `scripts/config.sh` to match your system, then source it:

```bash
# 1. Open scripts/config.sh and update these two lines:
#      PIN_ROOT="${PIN_ROOT:-/path/to/pin-3.30}"
#      SIMPOINT_SRC="${SIMPOINT_SRC:-/path/to/SimPoint.3.2}"
#    Stampede3 (cmr4983) paths are already noted as comments in config.sh.

# 2. Source config.sh once per shell session before running any scripts:
source scripts/config.sh
```

Then build all three tools with:

```bash
bash scripts/setup_tools.sh
```

This builds:
- **`bbtrace.so`** — PIN tool that collects Basic Block Vectors (BBVs) for SimPoint phase analysis. Source and pre-compiled binary live in `bbv_tracer/`. The pre-compiled binary targets x86_64 (Stampede3 SKX).
- **`simpoint`** — SimPoint 3.2, clusters BBV data to identify representative simulation points. Downloaded and built at `$SIMPOINT_SRC`.
- **`champsim_tracer.so`** — PIN tool that generates ChampSim-format traces at identified simulation points. Source lives in `ChampSim/tracer/pin/`.

| Tool | Path |
|------|------|
| PIN binary | `$PIN_ROOT/pin` |
| bbtrace.so | `bbv_tracer/obj-intel64/bbtrace.so` |
| simpoint | `$SIMPOINT_SRC/bin/simpoint` |
| champsim_tracer.so | `ChampSim/tracer/pin/obj-intel64/champsim_tracer.so` |

---

## Trace Generation Pipeline

Once tools are built and `config.sh` has been sourced, the full pipeline runs as a single SLURM job submission for all benchmarks — both DCPerf and TinyMLPerf use the same entry point.

### How the Pipeline Works

**DCPerf benchmarks** (Django, FeedSim, TaoBench) are long-running servers. Each server is started normally without PIN and allowed to fully initialize (Cassandra connected, workers spawned, steady state reached). PIN is then attached to the server worker process via `-pid` after a warmup period. This ensures:

- No startup/initialization behavior is captured in traces
- Cassandra/memcached connections succeed at normal speed before PIN overhead begins
- BBV and trace collections use identical conditions (1 worker, warm server, PIN attached post-init)

**TinyMLPerf benchmarks** (ic, kws, ad) are run-to-completion inference jobs. PIN wraps the `tinyml_harness` binary from the start — there is no server, no client, and no warmup phase needed. The harness is explicitly single-threaded (`SetNumThreads(1)`, no delegates) so `champsim_tracer`'s global atomic `instrCount` produces correct per-simpoint instruction counts.

The `champsim_tracer.so` implements **single-pass multi-simpoint tracing** for both workload types — it reads the SimPoint output at startup, sorts windows by skip offset, and advances through the instruction stream in a single pass. `PIN_ExitApplication(0)` is called after the last window completes.

### Running the Full Pipeline (SLURM)

Submit a trace generation job for any benchmark:

```bash
source scripts/config.sh

# DCPerf
bash scripts/generate_traces.sh -b feedsim
bash scripts/generate_traces.sh -b django
bash scripts/generate_traces.sh -b taobench

# TinyMLPerf
bash scripts/generate_traces.sh -b tinymlperf_ic
bash scripts/generate_traces.sh -b tinymlperf_kws
bash scripts/generate_traces.sh -b tinymlperf_ad
```

All benchmarks go through the same `generate_traces.slurm` which executes all three steps:

1. **BBV collection** — PIN bbtrace collects basic block vectors, written to `vectors/BBVs/<benchmark>.T.0.bb`
2. **SimPoint analysis** — SimPoint clusters the BBV data, output to `vectors/simpoints/` and `vectors/weights/`
3. **ChampSim trace generation** — PIN champsim_tracer captures all simpoints in a single pass, compressed to `traces/dcperf/<benchmark>/` or `traces/tinymlperf/<bench>/`

Optional flags:
```bash
bash scripts/generate_traces.sh \
    -b tinymlperf_ic \
    -q spr \              # SLURM queue (default: spr)
    -i 200000000 \        # BBV interval size (default: 200M)
    -t 250000000 \        # instructions to trace per simpoint (default: 250M)
    -k 3 \                # max SimPoint clusters (default: 3)
    -w 60 \               # warmup seconds, DCPerf only (default: 60)
    -d 9000               # BBV collection duration, DCPerf only (default: 9000)
```

Monitor the job:
```bash
squeue -j <job_id>
tail -f job_files/trace_tinymlperf_ic_<job_id>.o
```

### Running Steps Manually

**Step 1 — Collect BBVs:**
```bash
# DCPerf
bash scripts/run/run_feedsim_trace.sh --mode bbv --bbv-duration 9000
bash scripts/run/run_django_trace.sh  --mode bbv --bbv-duration 9000

# TinyMLPerf
bash scripts/run/run_tinymlperf_trace.sh --mode bbv --benchmark tinymlperf_ic
bash scripts/run/run_tinymlperf_trace.sh --mode bbv --benchmark tinymlperf_kws
bash scripts/run/run_tinymlperf_trace.sh --mode bbv --benchmark tinymlperf_ad
```

**Step 2 — Run SimPoint:**
```bash
${SIMPOINT} \
    -loadFVFile ${VECTORS_DIR}/BBVs/<benchmark>.T.0.bb \
    -saveSimpoints ${VECTORS_DIR}/simpoints/<benchmark>.T.0.simpoints \
    -saveSimpointWeights ${VECTORS_DIR}/weights/<benchmark>.T.0.weights \
    -maxK 3
```

**Step 3 — Generate traces:**
```bash
# DCPerf
bash scripts/run/run_feedsim_trace.sh --mode trace
bash scripts/run/run_django_trace.sh  --mode trace

# TinyMLPerf
bash scripts/run/run_tinymlperf_trace.sh --mode trace --benchmark tinymlperf_ic
bash scripts/run/run_tinymlperf_trace.sh --mode trace --benchmark tinymlperf_kws
bash scripts/run/run_tinymlperf_trace.sh --mode trace --benchmark tinymlperf_ad
```

### Vectors Directory Structure

```
vectors/
├── BBVs/
│   ├── feedsim.T.0.bb
│   ├── django.T.0.bb
│   ├── tinymlperf_ic.T.0.bb
│   ├── tinymlperf_kws.T.0.bb
│   └── tinymlperf_ad.T.0.bb
├── simpoints/
│   ├── feedsim.T.0.simpoints
│   ├── django.T.0.simpoints
│   ├── tinymlperf_ic.T.0.simpoints
│   ├── tinymlperf_kws.T.0.simpoints
│   └── tinymlperf_ad.T.0.simpoints
└── weights/
    ├── feedsim.T.0.weights
    ├── django.T.0.weights
    ├── tinymlperf_ic.T.0.weights
    ├── tinymlperf_kws.T.0.weights
    └── tinymlperf_ad.T.0.weights
```

---

## Results Structure

```
results/
└── YYYY-MM-DD/
    └── 1_cores/
        ├── 1/
        ├── 2/
        └── ...
```

---

## Notes

- **Traces not stored in this repo:** SPEC traces are downloaded via `bash scripts/download_spectraces.sh`. DCPerf and TinyMLPerf traces are generated via the pipeline and stored in `traces/dcperf/<benchmark>/` and `traces/tinymlperf/<bench>/` respectively.
- **`vectors/` is gitignored:** BBV output files can be very large. They are only needed as intermediate files for SimPoint and can be deleted afterwards.
- **`benchmarks_data/` is gitignored:** Contains Django runtime data (Cassandra, Java 8, memcached). Created automatically by `setup_django.sh`.
- **`bbv_tracer/` pre-compiled for x86_64:** The compiled `obj-intel64/bbtrace.so` targets Stampede3 SKX nodes. Rebuild with `bash scripts/setup_tools.sh` for other architectures.
- **TinyMLPerf harness binary:** `scripts/tinymlperf/tinyml_harness` is compiled for Stampede3 SPR nodes (AVX-512, GCC 13). It will not run on CPUs without AVX-512. Rebuild with `bash scripts/setup_benchmark/setup_tinymlperf.sh` for other systems.
- **TFLite build artifacts** are at `${REPO_ROOT}/tflite/` by default (gitignored). Override by setting `TFLITE_SRC_DIR` and `TFLITE_BUILD_DIR` before sourcing `config.sh` — for example if you want the build on a scratch filesystem to avoid filling your repo's allocation.
- **`scripts/config.sh` must be sourced:** Always run `source scripts/config.sh` before executing any trace generation commands. Use `git update-index --skip-worktree scripts/config.sh` to prevent local path edits from being tracked.
- **DCPerf submodule modifications:** The setup scripts modify install scripts inside the DCPerf submodule. These changes are intentionally ignored via `.gitmodules` (`ignore = dirty`).
- **Build artifacts on Stampede3:** Full DCPerf build artifacts are at `${REPO_ROOT}/DCPerf/benchmarks/`.
- **MLPerf submodule:** The old `MLPerf/inference` and `MLPerf/training` submodules were replaced with `MLPerf/tiny` (mlcommons/tiny). The `.tflite` model files for all three TinyMLPerf benchmarks are included in the submodule under `MLPerf/tiny/benchmark/training/`.