# ECE382N Final Project — Spring 2026
### Contributors: cmr4983 · gwl459

---

## Overview

This repository contains the final project for ECE382N (Spring 2026). It uses [ChampSim](https://github.com/Capheuss/ChampSim) as the microarchitecture simulator and [AutoChamp](https://github.com/Capheuss/autochamp) to automate building, launching, and collecting simulation results on TACC Lonestar6.

The project pipeline is:
**DCPerf workload binaries → PIN (BBV collection) → SimPoint (phase analysis) → ChampSim traces → ChampSim simulation**

```
ECE382N-FINAL-PROJECT-SP26-cmr4983-gwl459/
├── benchmark_binaries/             # Pre-compiled binaries for custom trace generation workloads
│   └── DCPerf/
│       ├── feedsim/                # FeedSim server + client binaries + shared libs
│       └── taobench/               # TaoBench server + client binaries + shared libs
├── job_files/                      # Temporary SLURM job files (auto-generated, auto-deleted)
├── results/                        # Simulation output, organized by date and run index
├── scripts/                        # Utility and setup scripts
│   ├── setup_feedsim.sh            # Full FeedSim build + binary copy for Stampede3
│   ├── setup_taobench.sh           # Full TaoBench build + binary copy for Stampede3
│   └── installation_patches/       # Patched DCPerf install scripts for Stampede3
│       ├── install_feedsim.sh
│       └── install_tao_bench_x86_64.sh
└── traces/                         # ChampSim trace files (tracked via Git LFS)
```

---

## Dependencies

- [ChampSim](https://github.com/Capheuss/ChampSim) — included as a submodule
- [AutoChamp](https://github.com/Capheuss/autochamp) — included as a submodule under ChampSim
- [DCPerf](https://github.com/facebookresearch/DCPerf) — included as a submodule
- Python 3
- Intel PIN — for BBV collection (available from a previous lab on TACC)
- SimPoint — for phase analysis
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

Pre-compiled binaries for FeedSim and TaoBench are available in `benchmark_binaries/DCPerf/` and can be used directly for trace generation without recompiling. Each directory includes bundled shared libraries and wrapper scripts that handle `LD_LIBRARY_PATH` automatically.

If you need to recompile from source (e.g. for a different system or a fresh environment), use the setup scripts described below.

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

---

## Building DCPerf Benchmarks from Source (Stampede3)

The setup scripts handle the entire build process end-to-end: loading modules, installing Python dependencies, copying patched install scripts into DCPerf, running the build, and copying the resulting binaries and shared libraries into `benchmark_binaries/`.

### How the Scripts Work

**`setup_feedsim.sh`** builds all required libraries from scratch (gflags, glog, jemalloc, libevent, lz4, snappy, double-conversion, libiberty, libsodium, OpenSSL 1.1.1b) using a local prefix — no root required. Each library is skipped if already compiled, so re-runs are fast.

**`setup_taobench.sh`** automatically detects whether FeedSim's compiled libraries are available and reuses them if so. If FeedSim has not been built yet, it builds its own copies independently. This means both scripts can be run in any order or standalone.

### Prerequisites

Start an interactive compute session on Stampede3:
```bash
idev -m 180
```

### Installing FeedSim

```bash
bash scripts/setup_feedsim.sh
```

This will (~30-60 minutes):
1. Load modules: `gcc/13.2.0`, `cmake/4.1.1`, `ninja/1.13.1`, `boost/1.86.0`
2. Build all required libraries locally (skips any already compiled)
3. Apply all Stampede3 compatibility patches to third-party sources inline
4. Compile `LeafNodeRank` and `DriverNodeRank`
5. Copy binaries, shared libs, and run scripts to `benchmark_binaries/DCPerf/feedsim/`

### Installing TaoBench

```bash
bash scripts/setup_taobench.sh
```

This will (~45-90 minutes):
1. Load modules
2. Reuse FeedSim's compiled libs if available, otherwise build independently
3. Build folly via `getdeps.py`, then compile patched memcached and memtier
4. Copy binaries, shared libs, config files, and run scripts to `benchmark_binaries/DCPerf/taobench/`

### After Building

Commit the compiled binaries to the repo via Git LFS:
```bash
git lfs track "benchmark_binaries/**"
git add .gitattributes benchmark_binaries/
git commit -m "Add compiled DCPerf binaries"
git push
```

### About the Patches

The install scripts in `scripts/patches/` apply all required changes inline during the build — no manual patching steps needed. Key changes for Stampede3 compatibility:

- Skips `dnf`/`apt` package installs — uses TACC modules instead
- Uses system Boost 1.86.0 module instead of compiling from source
- Fixes CMake 4.x compatibility (`cmake_minimum_required` version range syntax)
- Patches third-party cmake files to find locally-built glog, gflags, double-conversion, OpenSSL
- Fixes OpenSSL 3.x API compatibility in wangle's `SSLUtil.h`
- Removes unused Boost components (`--with-mpi`, `--with-python`, `--with-graph_parallel`) that fail on Stampede3
- Fixes zlib download URL (old `zlib.net` URL returns 404)

---

## Trace Generation Pipeline

### Step 1 — Collect BBV with Intel PIN

```bash
export PIN_ROOT=/path/to/pin

# FeedSim — run server under PIN, start DriverNodeRank client separately to generate load
$PIN_ROOT/pin -t $PIN_ROOT/source/tools/SimPoint/obj-intel64/bbv.so \
    -o feedsim.bb -interval 100000000 \
    -- benchmark_binaries/DCPerf/feedsim/LeafNodeRank \
    --port=11222 --threads=48 --cpu_threads=32
```

### Step 2 — Run SimPoint

```bash
simpoint \
    -loadFVFile feedsim.bb \
    -saveSimpoints feedsim.simpoints \
    -saveSimpointWeights feedsim.weights \
    -maxK 30
```

### Step 3 — Generate ChampSim Traces

Use the SimPoint output to generate ChampSim-compatible traces and place them in `traces/dcperf/`.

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
- **Binaries compiled for x86_64:** Binaries in `benchmark_binaries/DCPerf/` target Stampede3 SKX nodes (x86_64, Rocky Linux 9, GCC 13.2.0) and will not run on ARM.
- **Shared libraries bundled:** Use the provided wrapper scripts (`run_leafnode.sh`, `run_server.sh`) or manually set `LD_LIBRARY_PATH` to point to the `lib/` subdirectory before running binaries directly.
- **Build artifacts on Stampede3:** Full DCPerf build artifacts are preserved at `/work2/11289/cmr4983/ls6/ECE382N-FINAL-Project-SP26-cmr4983-gwl459/DCPerf/benchmarks/` as a backup.
- **Django:** Django workload binary installation is in progress and will be added to `benchmark_binaries/DCPerf/django/` when complete.