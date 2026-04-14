# ECE382N Final Project — Spring 2026
### Contributors: Christopher Rodolph · Grace Li

---

## Overview

This repository contains the final project for ECE382N (Spring 2026). It uses [ChampSim](https://github.com/Capheuss/ChampSim) as the microarchitecture simulator and [AutoChamp](https://github.com/Capheuss/autochamp) to automate building, launching, and collecting simulation results on TACC Lonestar6.

The project pipeline is:
**DCPerf workload binaries → PIN (BBV collection) → SimPoint (phase analysis) → ChampSim traces → ChampSim simulation**

```
ECE382N-FINAL-PROJECT-SP26-cmr4983-gwl459/
├── benchmark_binaries/       # Pre-compiled binaries for custom trace generation
│   └── DCPerf/
│       ├── feedsim/          # FeedSim server + client + shared libs
│       ├── taobench/         # TaoBench server + client + shared libs
│       └── django/           # Django uWSGI + libicachebuster + siege + memcached
├── benchmarks_data/          # Runtime data and build artifacts (gitignored)
│   ├── build/                # Temporary build artifacts, cleaned after each install
│   └── django/               # Django runtime data (Cassandra, Java 8, memcached)
├── bbv_tracer/               # BBV PIN tool source for SimPoint BBV collection
├── job_files/                # Temporary SLURM job files (auto-generated, auto-deleted)
├── results/                  # Simulation output, organized by date and run index
├── scripts/                  # Utility and setup scripts
│   ├── config.sh             # Central tool path configuration (source before running pipeline)
│   ├── setup_tools.sh        # Builds bbtrace.so, SimPoint, and ChampSim tracer
│   ├── generate_traces.sh    # Submits trace generation SLURM job
│   ├── download_spectraces.sh # Submits SPEC trace download SLURM job
│   ├── add_workloads.sh      # Generates cvp_subset.txt from trace directories
│   ├── setup/                # Benchmark build + binary copy scripts
│   │   ├── setup_feedsim.sh
│   │   ├── setup_taobench.sh
│   │   └── setup_django.sh
│   ├── run/                  # Benchmark trace collection scripts (BBV + ChampSim)
│   │   ├── run_feedsim_trace.sh
│   │   ├── run_taobench_trace.sh
│   │   └── run_django_trace.sh
│   ├── slurms/               # SLURM job scripts (called by their .sh counterparts)
│   │   ├── generate_traces.slurm
│   │   └── download_spectraces.slurm
│   └── installation_patches/ # Patched DCPerf install scripts for Stampede3
│       ├── install_feedsim.sh
│       ├── install_tao_bench_x86_64.sh
│       ├── install_django_workload.sh
│       └── install_django_workload_x86_64_centos9.sh
├── vectors/                  # BBV output files for SimPoint (gitignored, can be large)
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
- TACC Stampede3/Lonestar6 access with a valid allocation (`CCR26004`)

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

## DCPerf Benchmark Binaries

Pre-compiled binaries for FeedSim, TaoBench, and Django are available in `benchmark_binaries/DCPerf/` and can be used directly for trace generation without recompiling. Each directory includes bundled shared libraries and wrapper scripts that handle `LD_LIBRARY_PATH` automatically. The binaries are stored in the repository as `.tar.gz` archives — extract the relevant archive before use. These archives can also be used to regenerate SimPoint profiles and trace files if desired.

### Running FeedSim

```bash
cd benchmark_binaries/DCPerf/feedsim

# Start the server (primary PIN profiling target)
./run_leafnode.sh --port=11222 --threads=48 --cpu_threads=32

# In a separate terminal, start the client to generate load
./DriverNodeRank --server 0.0.0.0:11222 --threads=8 --connections=4
```

### Running TaoBench Standalone

```bash
cd benchmark_binaries/DCPerf/taobench
export LD_LIBRARY_PATH="$(pwd)/lib:$LD_LIBRARY_PATH"

# Run standalone (server + client on same machine)
python3 run_standalone.py

# Or run the server only (for PIN profiling)
./run_server.sh -c 180000 -u nobody -m 16384 -t 16 -B binary -p 11211
```

### Running Django

```bash
cd benchmark_binaries/DCPerf/django

# Start memcached daemon
./memcached -d -p 11211

# Run uWSGI server (PIN profiling target)
./run_uwsgi.sh --ini uwsgi.ini
```

> **Note:** Django also requires Cassandra running in the background. See `SETUP_NOTES.txt` in the django binary directory for full runtime instructions.

---

## Building DCPerf Benchmarks from Source (Stampede3)

The setup scripts handle the entire build process end-to-end: loading modules, patching install scripts, compiling, and copying artifacts to `benchmark_binaries/`. All three scripts are **fully independent** and can be run in any order.

### How the Scripts Work

Each setup script:
1. Copies a patched install script from `scripts/installation_patches/` into the DCPerf submodule
2. Runs the benchpress install
3. Copies compiled binaries and shared libs to `benchmark_binaries/DCPerf/<benchmark>/`
4. Cleans up temporary build artifacts

**Build artifacts** (source tarballs, intermediate object files) are downloaded and compiled in `benchmarks_data/build/` as a temporary working space during installation. Once a benchmark finishes building, its compiled outputs are copied to their final destinations and the build directory is cleaned up. Each setup script manages this independently.

**Runtime data** that must persist (Cassandra, Java 8, memcached) is stored in `benchmarks_data/django/` for Django. FeedSim and TaoBench store their runtime libs inside the DCPerf submodule directory.

The `benchmarks_data/` directory is automatically added to `.gitignore` on first run.

**TaoBench optimization:** If FeedSim has already been built, TaoBench automatically reuses its compiled libraries (gflags, glog, libevent, etc.) to save compile time. If not, it builds its own copies independently.

### Prerequisites

Start an interactive compute session on Stampede3 (120 minutes maximum):
```bash
idev -m 120
```

> **Note:** Django install takes ~60-90 minutes. If your session expires mid-install, start a new idev session and re-run the script — all steps check whether they have already been completed and skip accordingly.

### Installing FeedSim (~30-60 minutes)

```bash
bash scripts/setup/setup_feedsim.sh
```

Requires modules: `gcc/13.2.0`, `cmake/4.1.1`, `ninja/1.13.1`, `boost/1.86.0`

Output binaries: `benchmark_binaries/DCPerf/feedsim/`

### Installing TaoBench (~45-90 minutes)

```bash
bash scripts/setup/setup_taobench.sh
```

Requires modules: `gcc/13.2.0`, `cmake/4.1.1`, `ninja/1.13.1`, `boost/1.86.0`

Output binaries: `benchmark_binaries/DCPerf/taobench/`

### Installing Django (~60-90 minutes)

```bash
bash scripts/setup/setup_django.sh
```

Requires modules: `gcc/13.2.0`, `cmake/4.1.1`

Output artifacts: `benchmark_binaries/DCPerf/django/`

Runtime data (Cassandra, Java 8, memcached): `benchmarks_data/django/`

### After Building

Commit the compiled binaries to the repo:
```bash
git add benchmark_binaries/
git commit -m "Add compiled DCPerf binaries"
git push
```

### About the Patches

The install scripts in `scripts/installation_patches/` apply all required changes inline during the build. Key changes for Stampede3 (Rocky Linux 9) compatibility:

- Routes Rocky Linux 9 to the CentOS 9 installer (compatible distro)
- Skips `dnf`/`apt` package installs — uses TACC modules or builds from source
- Uses the system Boost 1.86.0 module instead of compiling from source
- Fixes CMake 4.x compatibility (`cmake_minimum_required` version range syntax)
- Patches third-party CMake files to find locally-built glog, gflags, double-conversion, OpenSSL
- Fixes OpenSSL 3.x API compatibility in wangle's `SSLUtil.h`
- Removes unused Boost components (`--with-mpi`, `--with-python`, `--with-graph_parallel`) that fail on Stampede3
- Fixes zlib download URL (old `zlib.net` URL returns 404)
- Downloads Java 8 JDK locally for Cassandra (no root needed)
- Redirects Cassandra data directories to `benchmarks_data/django/` (no root needed)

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
- **`bbtrace.so`** — PIN tool that collects Basic Block Vectors (BBVs) for SimPoint phase analysis. Source and pre-compiled binary live in `bbv_tracer/` in this repo. The pre-compiled binary targets x86_64 (Stampede3 SKX). If running on a different architecture, rebuild with `setup_tools.sh`.
- **`simpoint`** — SimPoint 3.2, clusters BBV data to identify representative simulation points. Downloaded and built at `$SIMPOINT_SRC`.
- **`champsim_tracer.so`** — PIN tool that generates ChampSim-format traces at identified simulation points. Source lives in `ChampSim/tracer/pin/`.

| Tool | Path |
|------|------|
| PIN binary | `$PIN_ROOT/pin` |
| bbtrace.so | `bbv_tracer/obj-intel64/bbtrace.so` |
| simpoint | `$SIMPOINT_SRC/bin/simpoint` |
| champsim_tracer.so | `ChampSim/tracer/pin/obj-intel64/champsim_tracer.so` |

### Build Notes

SimPoint 3.2 was written for older GCC versions. `setup_tools.sh` automatically applies all required patches for GCC 13 compatibility:
- Adds missing `#include <iostream>`, `#include <cstring>`, `#include <climits>` headers
- Adds `using namespace std` where needed
- Fixes `ifstream`/`ofstream` to `bool` implicit conversion removed in GCC 13

`bbtrace.cpp` in `bbv_tracer/` is already patched for GCC 13 — no additional fixes needed at build time.

---

## Trace Generation Pipeline

Once tools are built and `config.sh` has been sourced (see [Tool Locations and Configuration](#tool-locations-and-configuration)), the full pipeline runs as a single SLURM job submission.

### How the Pipeline Works

Each benchmark server is started directly under PIN from the beginning. The pipeline waits for the server port to open (checked via `/proc/net/tcp`), then adds a settling period before starting the load generator to ensure the server has fully initialized before requests arrive. This avoids capturing startup/initialization behavior in the traces.

The `champsim_tracer.so` implements **single-pass multi-simpoint tracing** — it reads the SimPoint output at startup, sorts windows by skip offset, and advances through the instruction stream opening and closing output files as `instrCount` enters and exits each window. `PIN_Detach()` is called after the last window completes, allowing the server to keep running.

### Running the Full Pipeline (SLURM)

Submit a trace generation job for a benchmark:

```bash
source scripts/config.sh
bash scripts/generate_traces.sh -b feedsim
```

This submits `scripts/slurms/generate_traces.slurm` which executes all three steps:

1. **BBV collection** — server started under PIN with `bbtrace.so`, load generator started after initialization, BBVs written to `vectors/BBVs/<benchmark>.T.0.bb`
2. **SimPoint analysis** — SimPoint clusters the BBV data to identify representative simulation points, output to `vectors/simpoints/` and `vectors/weights/`
3. **ChampSim trace generation** — server started under PIN with `champsim_tracer.so`, all simpoints captured in a single pass, raw traces compressed with `xz` to `traces/dcperf/<benchmark>/`

Optional flags:
```bash
bash scripts/generate_traces.sh \
    -b feedsim \
    -q spr \              # SLURM queue (default: spr)
    -i 200000000 \        # BBV interval size (default: 200M)
    -t 250000000 \        # instructions to trace per simpoint (default: 250M)
    -w 120 \              # server warmup seconds after client connects (default: 120)
    -k 5 \                # max SimPoint clusters (default: 5)
    -d 1800                # BBV collection duration in seconds (default: 600)
```

Monitor the job:
```bash
squeue -j <job_id>
tail -f job_files/gen_trace_feedsim_<job_id>.o
```

### Running Steps Manually

If you need to run individual steps on an idev node:

**Step 1 — Collect BBVs** (server started under PIN, client started after initialization):
```bash
bash scripts/run/run_feedsim_trace.sh --mode bbv --bbv-duration 1800
bash scripts/run/run_taobench_trace.sh --mode bbv --bbv-duration 1800
bash scripts/run/run_django_trace.sh --mode bbv --bbv-duration 1800
```

Longer BBV collection (20-30 minutes) produces more intervals for better SimPoint clustering. BBV files are written to `vectors/BBVs/<benchmark>.T.0.bb`.

**Step 2 — Run SimPoint:**
```bash
# Replace <benchmark> with feedsim, taobench, or django
${SIMPOINT} \
    -loadFVFile ${VECTORS_DIR}/BBVs/<benchmark>.T.0.bb \
    -saveSimpoints ${VECTORS_DIR}/simpoints/<benchmark>.T.0.simpoints \
    -saveSimpointWeights ${VECTORS_DIR}/weights/<benchmark>.T.0.weights \
    -maxK 5
```

**Step 3 — Generate traces** (single-pass, all simpoints captured in one PIN attach):
```bash
bash scripts/run/run_feedsim_trace.sh --mode trace
bash scripts/run/run_taobench_trace.sh --mode trace
bash scripts/run/run_django_trace.sh --mode trace
```

### Vectors Directory Structure

```
vectors/
├── BBVs/
│   ├── feedsim.T.0.bb       # bbtrace output (one file per benchmark)
│   ├── taobench.T.0.bb
│   └── django.T.0.bb
├── simpoints/
│   ├── feedsim.T.0.simpoints
│   ├── taobench.T.0.simpoints
│   └── django.T.0.simpoints
└── weights/
    ├── feedsim.T.0.weights
    ├── taobench.T.0.weights
    └── django.T.0.weights
```

### Trace Naming

Traces are saved to `traces/dcperf/<benchmark>/` named `<benchmark>_sp<N>_cluster<C>.champsimtrace.xz`. Trace files are not committed to the repository.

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

- **Traces not stored in this repo:** Trace files are not tracked by git. SPEC traces are downloaded via `bash scripts/download_spectraces.sh`. DCPerf traces are generated via the trace generation pipeline and stored in `traces/dcperf/<benchmark>/`.
- **Binaries compiled for x86_64:** All binaries in `benchmark_binaries/DCPerf/` target Stampede3 SKX nodes (x86_64, Rocky Linux 9, GCC 13.2.0) and will not run on ARM.
- **Shared libraries bundled:** Use the provided wrapper scripts (`run_leafnode.sh`, `run_server.sh`, `run_uwsgi.sh`) or manually set `LD_LIBRARY_PATH` to the `lib/` subdirectory.
- **`vectors/` is gitignored:** BBV output files from PIN can be very large for long-running server workloads. They are stored in `vectors/` which is gitignored. They are only needed as intermediate files to generate SimPoint output and can be deleted afterwards.
- **`benchmarks_data/` is gitignored:** This directory contains runtime data and build artifacts. It is created automatically by the setup scripts and should not be committed.
- **`bbv_tracer/` pre-compiled for x86_64:** The compiled `obj-intel64/bbtrace.so` is committed to the repo and targets Stampede3 SKX nodes (x86_64). If running on a different architecture, rebuild by running `bash scripts/setup_tools.sh`.
- **`scripts/config.sh` must be sourced:** Always run `source scripts/config.sh` before executing any trace generation commands. Use `git update-index --skip-worktree scripts/config.sh` to prevent local path edits from being tracked by git.
- **DCPerf submodule modifications:** The setup scripts modify install scripts inside the DCPerf submodule. These changes are intentionally ignored via `.gitmodules` (`ignore = dirty`) so they never appear as uncommitted changes in the main repo.
- **Build artifacts on Stampede3:** Full DCPerf build artifacts are preserved at `/work2/11289/cmr4983/ls6/ECE382N-FINAL-Project-SP26-cmr4983-gwl459/DCPerf/benchmarks/` as a backup.