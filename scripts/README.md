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

## Benchmark Installation (`setup_benchmark/`)

Build benchmarks from source on Stampede3. All scripts are independent and can be run in any order.

### DCPerf Benchmarks

| Script | Description |
|--------|-------------|
| `setup_benchmark/setup_feedsim.sh` | Builds FeedSim (`LeafNodeRank`, `DriverNodeRank`) |
| `setup_benchmark/setup_taobench.sh` | Builds TaoBench (`tao_bench_server`, `tao_bench_client`) |
| `setup_benchmark/setup_django.sh` | Builds Django workload (`uwsgi`, `libicachebuster.so`, `siege`, `memcached`) |

```bash
idev -m 120
bash scripts/setup_benchmark/setup_feedsim.sh
bash scripts/setup_benchmark/setup_taobench.sh
bash scripts/setup_benchmark/setup_django.sh
```

### TinyMLPerf Benchmarks

| Script | Description |
|--------|-------------|
| `setup_benchmark/setup_tinymlperf.sh` | Builds TensorFlow Lite v2.15.0 from source and compiles `tinyml_harness` |

```bash
# Run on a login node — the TFLite build is submitted as a SLURM job internally
bash scripts/setup_benchmark/setup_tinymlperf.sh
```

This script clones TensorFlow v2.15.0, configures a CPU-only static TFLite build, compiles `scripts/tinymlperf/tinyml_harness`, and validates all three benchmarks with 10 test iterations each. Build time is approximately 30 minutes on a Stampede3 SPR node.

**Replication note:** The compiled harness uses AVX-512 instructions targeting Stampede3 SPR nodes. A pre-compiled binary is included at `scripts/tinymlperf/tinyml_harness` for use on Stampede3 with `module load gcc/13.2.0`. Running this binary on CPUs without AVX-512 will produce `SIGILL` — rebuild from source for other hardware.

---

## Trace Generation

### Full Pipeline (SLURM — recommended)

`generate_traces.sh` submits the full BBV → SimPoint → ChampSim trace pipeline as a single SLURM job for both DCPerf and TinyMLPerf benchmarks:

```bash
# DCPerf
bash scripts/generate_traces.sh -b feedsim
bash scripts/generate_traces.sh -b taobench
bash scripts/generate_traces.sh -b django

# TinyMLPerf
bash scripts/generate_traces.sh -b tinymlperf_ic
bash scripts/generate_traces.sh -b tinymlperf_kws
bash scripts/generate_traces.sh -b tinymlperf_ad
```

Options:

| Flag | Description | Default |
|------|-------------|---------|
| `-b BENCHMARK` | Benchmark name (required) | — |
| `-q QUEUE` | SLURM partition | `spr` |
| `-i INTERVAL` | BBV interval size (instructions) | `200000000` |
| `-t TRACE_LEN` | Instructions to trace per simpoint | `250000000` |
| `-k MAXK` | Max SimPoint clusters | `3` |
| `-w WARMUP` | Warmup seconds before PIN attach — DCPerf only | `60` |
| `-d BBV_DURATION` | BBV collection duration (seconds) — DCPerf only | `9000` |
| `-l` | Run locally in current idev session instead of submitting | — |

### Manual Steps (`run/`)

For running individual pipeline steps on an idev node:

| Script | Description |
|--------|-------------|
| `run/run_feedsim_trace.sh` | BBV collection and trace generation for FeedSim |
| `run/run_taobench_trace.sh` | BBV collection and trace generation for TaoBench |
| `run/run_django_trace.sh` | BBV collection and trace generation for Django |
| `run/run_tinymlperf_trace.sh` | BBV collection and trace generation for TinyMLPerf (ic, kws, ad) |

**DCPerf:**
```bash
bash scripts/run/run_feedsim_trace.sh --mode bbv   # Step 1: collect BBVs
# Run SimPoint manually (Step 2)
bash scripts/run/run_feedsim_trace.sh --mode trace # Step 3: generate traces
```

**TinyMLPerf** (requires `--benchmark` since one script handles all three):
```bash
bash scripts/run/run_tinymlperf_trace.sh --mode bbv   --benchmark tinymlperf_ic
bash scripts/run/run_tinymlperf_trace.sh --mode bbv   --benchmark tinymlperf_kws
bash scripts/run/run_tinymlperf_trace.sh --mode bbv   --benchmark tinymlperf_ad
# Run SimPoint manually (Step 2)
bash scripts/run/run_tinymlperf_trace.sh --mode trace --benchmark tinymlperf_ic
bash scripts/run/run_tinymlperf_trace.sh --mode trace --benchmark tinymlperf_kws
bash scripts/run/run_tinymlperf_trace.sh --mode trace --benchmark tinymlperf_ad
```

**Key design difference:** DCPerf run scripts attach PIN to a running server process via `-pid` after a warmup period. TinyMLPerf wraps the `tinyml_harness` binary under PIN from the start — no server, no warmup, runs to completion. The harness is single-threaded by design so `champsim_tracer`'s global atomic `instrCount` produces correct simpoint counts.

---

## TinyMLPerf Inference Harness (`tinymlperf/`)

| File | Description |
|------|-------------|
| `tinymlperf/tinyml_harness.cpp` | Native TFLite inference harness — loads a `.tflite` model, generates synthetic inputs, and loops inference N times |
| `tinymlperf/tinyml_harness` | Pre-compiled binary for Stampede3 SPR (x86-64, AVX-512, GCC 13) |

The harness accepts three arguments: `<model.tflite> <benchmark: ic|kws|ad> [num_iterations]`. It forces single-threaded execution (`SetNumThreads(1)`) and disables all delegates (no XNNPACK, NNAPI, GPU) to produce a deterministic, traceable instruction stream.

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
bash scripts/add_workloads.sh cpu2017 dcperf tinymlperf
bash scripts/add_workloads.sh cpu2006 cpu2017 dcperf tinymlperf
```

---

## SLURM Scripts (`slurms/`)

Called automatically by their `.sh` counterparts — do not submit directly.

| Script | Called by |
|--------|-----------|
| `slurms/generate_traces.slurm` | `generate_traces.sh` — handles both DCPerf and TinyMLPerf via `case` branches |
| `slurms/download_spectraces.slurm` | `download_spectraces.sh` |

---

## Installation Patches (`setup_benchmark/installation_patches/`)

Patched DCPerf install scripts for Stampede3 (Rocky Linux 9, GCC 13.2.0). Copied into the DCPerf submodule automatically by the `setup_benchmark/` scripts — do not run directly.

| Script | Description |
|--------|-------------|
| `install_feedsim.sh` | Patched FeedSim install for Stampede3 |
| `install_tao_bench_x86_64.sh` | Patched TaoBench install for Stampede3 |
| `install_django_workload.sh` | Routes Rocky Linux 9 to CentOS 9 installer |
| `install_django_workload_x86_64_centos9.sh` | Patched Django install for Stampede3 |