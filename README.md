# ECE382N Final Project — Spring 2026
### Contributors: cmr4983 · gwl459

---

## Overview

This repository contains the final project for ECE382N (Spring 2026). It uses [ChampSim](https://github.com/Capheuss/ChampSim) as the microarchitecture simulator and [AutoChamp](https://github.com/Capheuss/autochamp) to automate building, launching, and collecting simulation results on TACC Lonestar6.

The project pipeline is:
**DCPerf workload binaries → PIN (BBV collection) → SimPoint (phase analysis) → ChampSim traces → ChampSim simulation**

The repository is structured as follows:

```
ECE382N-FINAL-PROJECT-SP26-cmr4983-gwl459/
├── benchmark_binaries/       # Compiled binaries for custom trace generation workloads
│   └── DCPerf/
│       ├── feedsim/          # FeedSim server + client binaries + shared libs
│       └── taobench/         # TaoBench server + client binaries + shared libs
├── job_files/                # Temporary SLURM job files (auto-generated, auto-deleted)
├── results/                  # Simulation output, organized by date and run index
├── traces/                   # ChampSim trace files (tracked via Git LFS)
│   ├── spec/                 # SPEC CPU traces
│   └── dcperf/               # DCPerf-generated traces (FeedSim, TaoBench, Django)
└── scripts/                  # Utility scripts
```

---

## Dependencies

- [ChampSim](https://github.com/Capheuss/ChampSim) — included as a submodule at `../ChampSim`
- [AutoChamp](https://github.com/Capheuss/autochamp) — included as a submodule at `../ChampSim/autochamp`
- Python 3
- Intel PIN (for BBV collection) — available on TACC from a previous lab
- SimPoint — for phase analysis
- TACC Lonestar6/Stampede3 access with a valid allocation (`CCR26004`)

---

## Getting Started

### 1. Initialize Submodules

```bash
git submodule update --init --recursive
```

### 2. Obtain ChampSim Traces

Trace files are tracked via **Git LFS** and are included directly in this repository. After cloning (with LFS enabled), the `traces/` directory will be populated automatically.

If Git LFS is not yet installed on your system:

```bash
# On TACC
module load git-lfs   # or: git lfs install
git lfs pull
```

### 3. Configure AutoChamp

Edit `../ChampSim/autochamp/autochamp-config.cfg` and fill in your TACC username and any paths that need updating. See the [AutoChamp README](https://github.com/Capheuss/autochamp) for full configuration details.

### 4. Build, Launch, and Collect

```bash
# Build ChampSim binaries
python3 ../ChampSim/autochamp/auto-champ.py -f ../ChampSim/autochamp/autochamp-config.cfg -b

# Launch simulations
python3 ../ChampSim/autochamp/auto-champ.py -f ../ChampSim/autochamp/autochamp-config.cfg -l

# Collect results
python3 ../ChampSim/autochamp/auto-champ.py -f ../ChampSim/autochamp/autochamp-config.cfg -c
```

---

## DCPerf Benchmark Binaries

The `benchmark_binaries/DCPerf/` directory contains pre-compiled binaries for [DCPerf](https://github.com/facebookresearch/DCPerf) workloads, compiled on Stampede3 (SKX nodes, Rocky Linux 9, GCC 13.2.0). These are used to generate custom ChampSim traces via the PIN → SimPoint pipeline.

### Binaries Included

| Benchmark | Binary | Description |
|-----------|--------|-------------|
| FeedSim | `LeafNodeRank` | Server binary — the target for PIN profiling |
| FeedSim | `DriverNodeRank` | Client binary — generates load against the server |
| TaoBench | `tao_bench_server` | Patched memcached server (TAO cache simulation) |
| TaoBench | `tao_bench_client` | Patched memtier client |
| Django | `*` | (in progress) |

Each benchmark directory includes a `lib/` subdirectory with all required shared libraries and a wrapper script that sets `LD_LIBRARY_PATH` automatically.

### Running FeedSim

FeedSim is a client-server workload. The server (`LeafNodeRank`) is the primary target for PIN profiling.

**Start the server:**
```bash
cd benchmark_binaries/DCPerf/feedsim
./run_leafnode.sh --port=11222 --threads=48 --cpu_threads=32
```

**Start the client (in a separate terminal) to generate load:**
```bash
./DriverNodeRank --server 0.0.0.0:11222 --threads=8 --connections=4
```

**Or use the full run script:**
```bash
./run.sh
```

### Running TaoBench Standalone

TaoBench runs server and client on the same machine in standalone mode.

```bash
cd benchmark_binaries/DCPerf/taobench
export LD_LIBRARY_PATH="$(pwd)/lib:$LD_LIBRARY_PATH"
python3 run_standalone.py
```

**Server only (for PIN profiling):**
```bash
./run_server.sh -c 180000 -u nobody -m 16384 -t 16 -B binary -p 11211
```

---

## Trace Generation Pipeline

Custom DCPerf traces are generated using Intel PIN for basic block vector (BBV) collection, followed by SimPoint for phase analysis.

### Step 1 — Collect BBV with PIN

```bash
# Set PIN root (adjust path as needed)
export PIN_ROOT=/path/to/pin

# Run LeafNodeRank under PIN to collect BBV
# (start the DriverNodeRank client separately to generate load)
$PIN_ROOT/pin -t $PIN_ROOT/source/tools/SimPoint/obj-intel64/bbv.so \
    -o feedsim.bb \
    -interval 100000000 \
    -- ./benchmark_binaries/DCPerf/feedsim/LeafNodeRank \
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

Use the SimPoint output to generate ChampSim-compatible traces. Place generated traces in `traces/dcperf/feedsim/`.

---

## Results Structure

AutoChamp organizes simulation outputs under `results/` by date and run index:

```
results/
└── YYYY-MM-DD/
    └── 1_cores/
        ├── 1/    # First launch set of the day
        ├── 2/    # Second launch set of the day
        └── ...
```

---

## Notes

- **Traces via Git LFS:** All trace files in `traces/` are stored using Git LFS. Cloning without LFS support will result in pointer files. Run `git lfs pull` after cloning if traces are missing.
- **DCPerf binaries compiled for x86_64:** The binaries in `benchmark_binaries/DCPerf/` were compiled for x86_64 (Stampede3 SKX nodes) and will not run on ARM systems.
- **Shared libraries bundled:** Each benchmark binary directory includes its required shared libraries in `lib/`. Always use the provided wrapper scripts (`run_leafnode.sh`, `run_server.sh`) or set `LD_LIBRARY_PATH` manually to point to the `lib/` directory before running binaries directly.
- **Installation artifacts on Stampede3:** Full DCPerf build artifacts are preserved at `/work2/11289/cmr4983/ls6/ECE382N-FINAL-Project-SP26-cmr4983-gwl459/DCPerf/benchmarks/` on Stampede3 as a backup in case additional files are needed.
- **Django:** Django workload binary installation is in progress and will be added to `benchmark_binaries/DCPerf/django/` when complete.