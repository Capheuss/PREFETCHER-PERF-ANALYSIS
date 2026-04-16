# ECE382N Final Project — Spring 2026
### Contributors: Christopher Rodolph · Grace Li

---

## Overview

This repository contains the final project for ECE382N (Spring 2026). It uses [ChampSim](https://github.com/Capheuss/ChampSim) as the microarchitecture simulator and [AutoChamp](https://github.com/Capheuss/autochamp) to automate building, launching, and collecting simulation results on TACC Stampede3.

The project pipeline is:
**DCPerf workload binaries → PIN (BBV collection) → SimPoint (phase analysis) → ChampSim traces → ChampSim simulation**

```
ECE382N-FINAL-PROJECT-SP26-cmr4983-gwl459/
├── benchmarks_data/          # Runtime data (gitignored)
│   └── django/               # Django runtime data (Cassandra, Java 8, memcached)
├── bbv_tracer/               # BBV PIN tool source for SimPoint BBV collection
├── job_files/                # Temporary SLURM job files (auto-generated)
├── results/                  # Simulation output, organized by date and run index
├── scripts/                  # Utility and setup scripts
│   ├── config.sh             # Central tool path configuration (source before running pipeline)
│   ├── setup_tools.sh        # Builds bbtrace.so, SimPoint, and ChampSim tracer
│   ├── generate_traces.sh    # Submits trace generation SLURM job
│   ├── download_spectraces.sh # Submits SPEC trace download SLURM job
│   ├── add_workloads.sh      # Generates cvp_subset.txt from trace directories
│   ├── setup_benchmark/      # Benchmark build scripts
│   │   ├── setup_feedsim.sh
│   │   ├── setup_taobench.sh
│   │   ├── setup_django.sh
│   │   └── installation_patches/  # Patched DCPerf install scripts for Stampede3
│   │       ├── install_feedsim.sh
│   │       ├── install_tao_bench_x86_64.sh
│   │       ├── install_django_workload.sh
│   │       └── install_django_workload_x86_64_centos9.sh
│   ├── run/                  # Benchmark trace collection scripts (BBV + ChampSim)
│   │   ├── run_feedsim_trace.sh
│   │   ├── run_taobench_trace.sh
│   │   └── run_django_trace.sh
│   └── slurms/               # SLURM job scripts
│       ├── generate_traces.slurm
│       └── download_spectraces.slurm
├── vectors/                  # BBV output files for SimPoint (gitignored)
└── traces/                   # ChampSim trace files (tracked via Git LFS)
    ├── cpu2006/              # SPEC CPU2006 traces
    ├── cpu2017/              # SPEC CPU2017 traces
    └── dcperf/               # All DCPerf traces (FeedSim, TaoBench, Django)
```

---

## Dependencies

- [ChampSim](https://github.com/Capheuss/ChampSim) — included as a submodule
- [AutoChamp](https://github.com/Capheuss/autochamp) — included as a submodule under ChampSim
- [DCPerf](https://github.com/facebookresearch/DCPerf) — included as a submodule
- [MLPerf Training](https://github.com/mlcommons/training) — included as a submodule at `MLPerf/training`
- [MLPerf Inference](https://github.com/mlcommons/inference) — included as a submodule at `MLPerf/inferencing`
- Python 3
- Intel PIN — for BBV collection and trace generation (user-provided)
- SimPoint 3.2 — for phase analysis (built by `setup_tools.sh`)
- TACC Stampede3 access with a valid allocation (`CCR26004`)

---

## Getting Started

### 1. Clone and Initialize Submodules

```bash
git clone --recurse-submodules https://github.com/Capheuss/ECE382N-FINAL-PROJECT-SP26-cmr4983-gwl459.git
cd ECE382N-FINAL-PROJECT-SP26-cmr4983-gwl459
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

DCPerf traces are generated locally using the trace generation pipeline described in the [Trace Generation Pipeline](#trace-generation-pipeline) section.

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

Once tools are built and `config.sh` has been sourced, the full pipeline runs as a single SLURM job submission.

### How the Pipeline Works

Each benchmark server is started normally without PIN and allowed to fully initialize (Cassandra connected, workers spawned, steady state reached). PIN is then attached to the server worker process via `-pid` after a warmup period. This ensures:

- No startup/initialization behavior is captured in traces
- Cassandra/memcached connections succeed at normal speed before PIN overhead begins
- BBV and trace collections use identical conditions (1 worker, warm server, PIN attached post-init)

The `champsim_tracer.so` implements **single-pass multi-simpoint tracing** — it reads the SimPoint output at startup, sorts windows by skip offset, and advances through the instruction stream in a single pass. `PIN_ExitApplication(0)` is called after the last window completes.

### Running the Full Pipeline (SLURM)

Submit a trace generation job for a benchmark:

```bash
source scripts/config.sh
bash scripts/generate_traces.sh -b feedsim
bash scripts/generate_traces.sh -b django
```

This submits `scripts/slurms/generate_traces.slurm` which executes all three steps:

1. **BBV collection** — server started normally, PIN bbtrace attached after warmup, BBVs written to `vectors/BBVs/<benchmark>.T.0.bb`
2. **SimPoint analysis** — SimPoint clusters the BBV data, output to `vectors/simpoints/` and `vectors/weights/`
3. **ChampSim trace generation** — server started normally, PIN champsim_tracer attached after warmup, all simpoints captured in a single pass, compressed to `traces/dcperf/<benchmark>/`

Optional flags:
```bash
bash scripts/generate_traces.sh \
    -b django \
    -q spr \              # SLURM queue (default: spr)
    -i 200000000 \        # BBV interval size (default: 200M)
    -t 250000000 \        # instructions to trace per simpoint (default: 250M)
    -w 60 \               # warmup seconds before attaching PIN (default: 60)
    -k 5 \                # max SimPoint clusters (default: 5)
    -d 9000               # BBV collection duration in seconds (default: 600)
```

Monitor the job:
```bash
squeue -j <job_id>
tail -f job_files/trace_django_<job_id>.o
```

### Running Steps Manually

**Step 1 — Collect BBVs:**
```bash
bash scripts/run/run_feedsim_trace.sh --mode bbv --bbv-duration 9000
bash scripts/run/run_django_trace.sh --mode bbv --bbv-duration 9000
```

Longer BBV collection produces more intervals for better SimPoint clustering.

**Step 2 — Run SimPoint:**
```bash
${SIMPOINT} \
    -loadFVFile ${VECTORS_DIR}/BBVs/<benchmark>.T.0.bb \
    -saveSimpoints ${VECTORS_DIR}/simpoints/<benchmark>.T.0.simpoints \
    -saveSimpointWeights ${VECTORS_DIR}/weights/<benchmark>.T.0.weights \
    -maxK 5
```

**Step 3 — Generate traces:**
```bash
bash scripts/run/run_feedsim_trace.sh --mode trace
bash scripts/run/run_django_trace.sh --mode trace
```

### Vectors Directory Structure

```
vectors/
├── BBVs/
│   ├── feedsim.T.0.bb
│   └── django.T.0.bb
├── simpoints/
│   ├── feedsim.T.0.simpoints
│   └── django.T.0.simpoints
└── weights/
    ├── feedsim.T.0.weights
    └── django.T.0.weights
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

- **Traces not stored in this repo:** SPEC traces are downloaded via `bash scripts/download_spectraces.sh`. DCPerf traces are generated via the pipeline and stored in `traces/dcperf/<benchmark>/`.
- **`vectors/` is gitignored:** BBV output files can be very large. They are only needed as intermediate files for SimPoint and can be deleted afterwards.
- **`benchmarks_data/` is gitignored:** Contains Django runtime data (Cassandra, Java 8, memcached). Created automatically by `setup_django.sh`.
- **`bbv_tracer/` pre-compiled for x86_64:** The compiled `obj-intel64/bbtrace.so` targets Stampede3 SKX nodes. Rebuild with `bash scripts/setup_tools.sh` for other architectures.
- **`scripts/config.sh` must be sourced:** Always run `source scripts/config.sh` before executing any trace generation commands. Use `git update-index --skip-worktree scripts/config.sh` to prevent local path edits from being tracked.
- **DCPerf submodule modifications:** The setup scripts modify install scripts inside the DCPerf submodule. These changes are intentionally ignored via `.gitmodules` (`ignore = dirty`).
- **Build artifacts on Stampede3:** Full DCPerf build artifacts are at `${REPO_ROOT}/DCPerf/benchmarks/`.