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
│   ├── shared/build/         # Temporary build artifacts, cleaned after install
│   └── django/               # Django runtime data (Cassandra, Java 8, memcached)
├── bbv_tracer/               # BBV PIN tool source for SimPoint BBV collection
├── job_files/                # Temporary SLURM job files (auto-generated, auto-deleted)
├── results/                  # Simulation output, organized by date and run index
├── scripts/                  # Utility and setup scripts
│   ├── config.sh             # Central tool path configuration (source before running pipeline)
│   ├── setup_feedsim.sh      # Full FeedSim build + binary copy for Stampede3
│   ├── setup_taobench.sh     # Full TaoBench build + binary copy for Stampede3
│   ├── setup_django.sh       # Full Django build + artifact copy for Stampede3
│   ├── setup_tools.sh        # Builds bbtrace.so, SimPoint, and ChampSim tracer
│   └── installation_patches/ # Patched DCPerf install scripts for Stampede3
│       ├── install_feedsim.sh
│       ├── install_tao_bench_x86_64.sh
│       ├── install_django_workload.sh
│       └── install_django_workload_x86_64_centos9.sh
├── vectors/                  # BBV output files for SimPoint (gitignored, can be large)
└── traces/                   # ChampSim trace files (tracked via Git LFS)
```

---

## Dependencies

- [ChampSim](https://github.com/Capheuss/ChampSim) — included as a submodule
- [AutoChamp](https://github.com/Capheuss/autochamp) — included as a submodule under ChampSim
- [DCPerf](https://github.com/facebookresearch/DCPerf) — included as a submodule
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

Trace files are tracked via **Git LFS**. After cloning with LFS enabled, the `traces/` directory will be populated automatically.

```bash
git lfs install
git lfs pull
```

### 3. Configure AutoChamp

Edit `ChampSim/autochamp/autochamp-config.cfg` with your TACC username and paths. See the [AutoChamp README](https://github.com/Capheuss/autochamp) for details.

### 4. Build, Launch, and Collect

```bash
# Build ChampSim binaries
python3 ChampSim/autochamp/auto-champ.py -f ChampSim/autochamp/autochamp-config.cfg -b

# Launch simulations
python3 ChampSim/autochamp/auto-champ.py -f ChampSim/autochamp/autochamp-config.cfg -l

# Collect results
python3 ChampSim/autochamp/auto-champ.py -f ChampSim/autochamp/autochamp-config.cfg -c
```

---

## DCPerf Benchmark Binaries

Pre-compiled binaries for FeedSim, TaoBench, and Django are available in `benchmark_binaries/DCPerf/` and can be used directly for trace generation without recompiling. Each directory includes bundled shared libraries and wrapper scripts that handle `LD_LIBRARY_PATH` automatically.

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

**Build artifacts** are stored in `benchmarks_data/shared/build/` (shared across all three benchmarks to avoid re-downloading common packages) and deleted after each install completes.

**Runtime data** that must persist (Cassandra, Java 8, memcached) is stored in `benchmarks_data/django/` for Django. FeedSim and TaoBench store their runtime libs inside the DCPerf submodule directory.

The `benchmarks_data/` directory is automatically added to `.gitignore` on first run.

**TaoBench optimization:** If FeedSim has already been built, TaoBench automatically reuses its compiled libraries (gflags, glog, libevent, etc.) to save compile time. If not, it builds its own copies independently.

### Prerequisites

Start an interactive compute session on Stampede3 (120 minutes maximum):
```bash
idev -m 120
```

> **Note:** Django install takes ~60-90 minutes. If your session expires mid-install, simply start a new idev session and re-run the script — all steps check if already completed and skip accordingly.

### Installing FeedSim (~30-60 minutes)

```bash
bash scripts/setup_feedsim.sh
```

Requires modules: `gcc/13.2.0`, `cmake/4.1.1`, `ninja/1.13.1`, `boost/1.86.0`

Output binaries: `benchmark_binaries/DCPerf/feedsim/`

### Installing TaoBench (~45-90 minutes)

```bash
bash scripts/setup_taobench.sh
```

Requires modules: `gcc/13.2.0`, `cmake/4.1.1`, `ninja/1.13.1`, `boost/1.86.0`

Output binaries: `benchmark_binaries/DCPerf/taobench/`

### Installing Django (~60-90 minutes)

```bash
bash scripts/setup_django.sh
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
- Uses system Boost 1.86.0 module instead of compiling from source
- Fixes CMake 4.x compatibility (`cmake_minimum_required` version range syntax)
- Patches third-party cmake files to find locally-built glog, gflags, double-conversion, OpenSSL
- Fixes OpenSSL 3.x API compatibility in wangle's `SSLUtil.h`
- Removes unused Boost components (`--with-mpi`, `--with-python`, `--with-graph_parallel`) that fail on Stampede3
- Fixes zlib download URL (old `zlib.net` URL returns 404)
- Downloads Java 8 JDK locally for Cassandra (no root needed)
- Redirects Cassandra data directories to `benchmarks_data/django/` (no root needed)

---

## Trace Generation Tool Setup

Three tools are required for the full PIN → SimPoint → ChampSim pipeline. Build them all with:

```bash
bash scripts/setup_tools.sh
```

This builds:
- **`bbtrace.so`** — PIN tool that collects Basic Block Vectors (BBVs) for SimPoint phase analysis. Source and pre-compiled binary live in `bbv_tracer/` in this repo. The pre-compiled binary targets x86_64 (Stampede3 SKX). If running on a different architecture, rebuild with `setup_tools.sh`.
- **`simpoint`** — SimPoint 3.2, clusters BBV data to identify representative simulation points. Downloaded and built at `$SIMPOINT_SRC`.
- **`champsim_tracer.so`** — PIN tool that generates ChampSim-format traces at identified simulation points. Source lives in `ChampSim/tracer/pin/`.

### Required Environment Variables

Before running `setup_tools.sh` or any trace generation scripts, set the following environment variables. The scripts will fail with a clear error if they are not set.

```bash
# Path to your Intel PIN installation
export PIN_ROOT=/path/to/pin-3.30

# Path to SimPoint 3.2 source directory (downloaded automatically if missing)
export SIMPOINT_SRC=/path/to/SimPoint.3.2
```

These can also be set inline:
```bash
PIN_ROOT=/path/to/pin-3.30 SIMPOINT_SRC=/path/to/SimPoint.3.2 bash scripts/setup_tools.sh
```

On Stampede3 (cmr4983):
```bash
export PIN_ROOT=/work2/11289/cmr4983/stampede3/Lab3/pin-3.30
export SIMPOINT_SRC=/work2/11289/cmr4983/stampede3/SimPoint.3.2
```

### Tool Locations

| Tool | Path |
|------|------|
| PIN binary | `$PIN_ROOT/pin` |
| bbtrace.so | `bbv_tracer/obj-intel64/bbtrace.so` |
| simpoint | `$SIMPOINT_SRC/bin/simpoint` |
| champsim_tracer.so | `ChampSim/tracer/pin/obj-intel64/champsim_tracer.so` |

All paths are exported as variables in `scripts/config.sh` (`$PIN`, `$BBV_TOOL`, `$SIMPOINT`, `$CHAMPSIM_TRACER`). Always source this file before running any pipeline commands.

### Build Notes

Both `bbtrace.so` and SimPoint 3.2 were written for older GCC versions. `setup_tools.sh` automatically applies all required patches for GCC 13 compatibility:
- Replaces deprecated PIN macros (`LOCALVAR`, `LOCALFUN`, `LOCALTYPE`) with standard C++ equivalents
- Adds missing `#include <iostream>`, `#include <cstring>`, `#include <climits>` headers
- Adds `using namespace std` where needed
- Fixes `ifstream`/`ofstream` to `bool` implicit conversion removed in GCC 13

---

## Trace Generation Pipeline

Once tools are built, set environment variables and source `config.sh` before running any pipeline step:

```bash
export PIN_ROOT=/path/to/pin-3.30
export SIMPOINT_SRC=/path/to/SimPoint.3.2
source scripts/config.sh
```

### Step 1 — Collect BBVs with PIN

Run the target binary under PIN with `bbtrace.so` while the workload is under load. The interval size controls SimPoint granularity — 100M instructions is a common choice.

**FeedSim** — start the client in a separate terminal to generate load:
```bash
mkdir -p ${VECTORS_DIR}
${PIN} -t ${BBV_TOOL} -o ${VECTORS_DIR}/feedsim -interval 100000000 \
    -- ${FEEDSIM_SERVER} --port=11222 --threads=48 --cpu_threads=32
```

**TaoBench** — start the client in a separate terminal:
```bash
${PIN} -t ${BBV_TOOL} -o ${VECTORS_DIR}/taobench -interval 100000000 \
    -- ${TAOBENCH_SERVER} -c 180000 -u nobody -m 16384 -t 16 -B binary -p 11211
```

**Django** — start the full benchmark first, then attach PIN to the running uWSGI process:
```bash
# Terminal 1: start benchmark
cd DCPerf && ./benchpress_cli.py run django_workload_default

# Terminal 2: attach PIN to running uWSGI
UWSGI_PID=$(pgrep -f "uwsgi --ini" | head -1)
${PIN} -pid ${UWSGI_PID} -t ${BBV_TOOL} -o ${VECTORS_DIR}/django -interval 100000000
```

### Step 2 — Run SimPoint

```bash
${SIMPOINT} \
    -loadFVFile ${VECTORS_DIR}/feedsim.T.0.bb \
    -saveSimpoints ${VECTORS_DIR}/feedsim.simpoints \
    -saveSimpointWeights ${VECTORS_DIR}/feedsim.weights \
    -maxK 30
```

### Step 3 — Generate ChampSim Traces

Use the SimPoint output to determine `-s` (instructions to skip) and `-t` (instructions to trace) for the ChampSim tracer. Run once per simulation point.

```bash
mkdir -p ${TRACES_DIR}/feedsim

# Example: simulation point starting at 500M instructions, trace 50M instructions
${PIN} -t ${CHAMPSIM_TRACER} \
    -o ${TRACES_DIR}/feedsim/feedsim_sp0.champsim.xz \
    -s 500000000 \
    -t 50000000 \
    -- ${FEEDSIM_SERVER} --port=11222 --threads=48 --cpu_threads=32
```

Place generated traces in `traces/dcperf/<benchmark>/` and commit via Git LFS.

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

- **Traces via Git LFS:** All trace files in `traces/` use Git LFS. Run `git lfs pull` after cloning if traces appear as pointer files.
- **Binaries compiled for x86_64:** All binaries in `benchmark_binaries/DCPerf/` target Stampede3 SKX nodes (x86_64, Rocky Linux 9, GCC 13.2.0) and will not run on ARM.
- **Shared libraries bundled:** Use the provided wrapper scripts (`run_leafnode.sh`, `run_server.sh`, `run_uwsgi.sh`) or manually set `LD_LIBRARY_PATH` to the `lib/` subdirectory.
- **`vectors/` is gitignored:** BBV output files from PIN can be very large for long-running server workloads. They are stored in `vectors/` which is gitignored. They are only needed as intermediate files to generate SimPoint output and can be deleted afterwards.
- **`benchmarks_data/` is gitignored:** This directory contains runtime data and build artifacts. It is created automatically by the setup scripts and should not be committed.
- **`bbv_tracer/` pre-compiled for x86_64:** The compiled `obj-intel64/bbtrace.so` is committed to the repo and targets Stampede3 SKX nodes (x86_64). If running on a different architecture, rebuild by running `bash scripts/setup_tools.sh`.
- **`scripts/config.sh` must be sourced:** Always run `source scripts/config.sh` (with `PIN_ROOT` and `SIMPOINT_SRC` set) before executing any trace generation commands.
- **DCPerf submodule modifications:** The setup scripts modify install scripts inside the DCPerf submodule. These changes are intentionally ignored via `.gitmodules` (`ignore = dirty`) so they never appear as uncommitted changes in the main repo.
- **Build artifacts on Stampede3:** Full DCPerf build artifacts are preserved at `/work2/11289/cmr4983/ls6/ECE382N-FINAL-Project-SP26-cmr4983-gwl459/DCPerf/benchmarks/` as a backup.