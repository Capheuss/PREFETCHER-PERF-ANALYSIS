# ECE382N Final Project — Spring 2026
### Contributors: cmr4983 · gwl459

---

## Overview

This repository contains the final project for ECE382N (Spring 2026). It uses [ChampSim](https://github.com/Capheuss/ChampSim) as the microarchitecture simulator and [AutoChamp](https://github.com/Capheuss/autochamp) to automate building, launching, and collecting simulation results on TACC Lonestar6.

The project is structured as follows:

```
ECE382N-FINAL-PROJECT-SP26-cmr4983-gwl459/
├── benchmark_binaries/  # Compiled binaries for custom trace generation workloads
├── job_files/           # Temporary SLURM job files (auto-generated, auto-deleted)
├── results/             # Simulation output, organized by date and run index
├── traces/              # SPEC CPU ChampSim trace files (tracked via Git LFS)
└── scripts/             # Utility scripts
```

---

## Dependencies

- [ChampSim](https://github.com/Capheuss/ChampSim) — included as a submodule at `../ChampSim`
- [AutoChamp](https://github.com/Capheuss/autochamp) — included as a submodule at `../ChampSim/autochamp`
- Python 3
- TACC Lonestar6 access with a valid allocation (`CCR26004`)

---

## Getting Started

### 1. Initialize Submodules

```bash
git submodule update --init --recursive
```

### 2. Obtain SPEC ChampSim Traces

SPEC CPU trace files are tracked via **Git LFS** and are included directly in this repository — no separate download step is required. After cloning (with LFS enabled), the `traces/` directory will be populated automatically.

If Git LFS is not yet installed on your system:

```bash
# On TACC Lonestar6
module load git-lfs
git lfs install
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

- **Traces via Git LFS:** All SPEC CPU ChampSim trace files in `traces/` are stored using Git Large File Storage (LFS). Cloning this repo without LFS support will result in pointer files rather than the actual trace data. Run `git lfs pull` after cloning if traces are missing.
- **`benchmark_binaries/`:** This directory holds compiled binaries for all custom workloads used to generate project-specific ChampSim traces. Each subdirectory corresponds to a benchmark whose traces are being collected for simulation.