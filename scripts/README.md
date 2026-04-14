# scripts/

Utility and setup scripts for the ECE382N Final Project pipeline.

**Before running any script**, update `config.sh` with your local paths and source it:
```bash
source scripts/config.sh
```

---

## Configuration

| File | Description |
|------|-------------|
| `config.sh` | Central configuration — defines `REPO_ROOT`, `PIN_ROOT`, `SIMPOINT_SRC`, tool paths, and trace directories. Edit this file once for your system, then source it before running anything. Use `git update-index --skip-worktree scripts/config.sh` to prevent local edits from being tracked. |

---

## Tool Setup

| Script | Description |
|--------|-------------|
| `setup_tools.sh` | Builds `bbtrace.so` (BBV collector), SimPoint 3.2, and `champsim_tracer.so`. Run once after cloning or when switching architectures. |

---

## Benchmark Installation (`setup/`)

Build DCPerf benchmarks from source on Stampede3 and copy compiled binaries to `benchmark_binaries/`. All three scripts are independent and can be run in any order.

| Script | Description |
|--------|-------------|
| `setup/setup_feedsim.sh` | Builds FeedSim (`LeafNodeRank`, `DriverNodeRank`) |
| `setup/setup_taobench.sh` | Builds TaoBench (`tao_bench_server`, `tao_bench_client`) |
| `setup/setup_django.sh` | Builds Django workload (`uwsgi`, `libicachebuster.so`, `siege`, `memcached`) |

```bash
idev -m 120
bash scripts/setup/setup_feedsim.sh
bash scripts/setup/setup_taobench.sh
bash scripts/setup/setup_django.sh
```

---

## Trace Generation

### Full Pipeline (SLURM — recommended)

`generate_traces.sh` submits the full BBV → SimPoint → ChampSim trace pipeline as a single SLURM job:

```bash
bash scripts/generate_traces.sh -b feedsim
bash scripts/generate_traces.sh -b taobench -q skx-dev
bash scripts/generate_traces.sh -b django -i 200000000 -t 250000000
```

Options: `-b BENCHMARK` (required), `-q QUEUE`, `-i INTERVAL`, `-t TRACE_LEN`, `-w WARMUP`, `-k MAXK`

### Manual Steps (`run/`)

For running individual pipeline steps on an idev node:

| Script | Description |
|--------|-------------|
| `run/run_feedsim_trace.sh` | BBV collection and trace generation for FeedSim |
| `run/run_taobench_trace.sh` | BBV collection and trace generation for TaoBench |
| `run/run_django_trace.sh` | BBV collection and trace generation for Django |

```bash
bash scripts/run/run_feedsim_trace.sh --mode bbv     # Step 1: collect BBVs
# Run SimPoint manually (Step 2)
bash scripts/run/run_feedsim_trace.sh --mode trace   # Step 3: generate traces
```

---

## SPEC Trace Download

```bash
bash scripts/download_spectraces.sh           # download to traces/
bash scripts/download_spectraces.sh traces/ -q normal
```

---

## Workload Configuration

```bash
# Generate cvp_subset.txt for AutoChamp from selected trace directories
bash scripts/add_workloads.sh cpu2017 dcperf
bash scripts/add_workloads.sh cpu2006 cpu2017 dcperf
```

---

## SLURM Scripts (`slurms/`)

Called automatically by their `.sh` counterparts — do not submit directly.

| Script | Called by |
|--------|-----------|
| `slurms/generate_traces.slurm` | `generate_traces.sh` |
| `slurms/download_spectraces.slurm` | `download_spectraces.sh` |

---

## Installation Patches (`installation_patches/`)

Patched DCPerf install scripts for Stampede3 (Rocky Linux 9, GCC 13.2.0). Copied into the DCPerf submodule automatically by the `setup/` scripts — do not run directly.

| Script | Description |
|--------|-------------|
| `install_feedsim.sh` | Patched FeedSim install for Stampede3 |
| `install_tao_bench_x86_64.sh` | Patched TaoBench install for Stampede3 |
| `install_django_workload.sh` | Routes Rocky Linux 9 to CentOS 9 installer |
| `install_django_workload_x86_64_centos9.sh` | Patched Django install for Stampede3 |
