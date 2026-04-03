# ECE382N Final Project — Spring 2026
### Contributors: cmr4983 · gwl459

---

## Overview

This repository contains the final project for ECE382N (Spring 2026). It uses [ChampSim](https://github.com/Capheuss/ChampSim) as the microarchitecture simulator and [AutoChamp](https://github.com/Capheuss/autochamp) to automate building, launching, and collecting simulation results on TACC Lonestar6.

The project is structured as follows:

```
ECE382N-FINAL-PROJECT-SP26-cmr4983-gwl459/
├── job_files/       # Temporary SLURM job files (auto-generated, auto-deleted)
├── results/         # Simulation output, organized by date and run index
├── traces/          # SPEC CPU ChampSim trace files
└── scripts/         # Utility scripts (e.g. trace download)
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

### 2. Download SPEC ChampSim Traces

Submit a batch job to download all SPEC CPU traces from the [DPC3 ChampSim Trace Repository](https://dpc3.compas.cs.stonybrook.edu/champsim-traces/speccpu/).

```bash
cd ECE382N-FINAL-PROJECT-SP26-cmr4983-gwl459
mkdir job_files
sbatch --mail-user=<user@utexas.edu> scripts/download_spectraces.slurm
```

> **Note:** Replace `<user@utexas.edu>` with your UT email address before submitting.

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

*(To be updated as the project develops)*