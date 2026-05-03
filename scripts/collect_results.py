#!/usr/bin/env python3
"""
collect_results.py — Aggregate ChampSim results with SimPoint weighting.

Usage:
    python collect_results.py --date 2026-04-19 --run 1
    python collect_results.py --date 2026-04-19 --run 1 --csv results.csv
    python collect_results.py --date 2026-04-19 --run 1 --cache L1D L2C LLC

Environment:
    REPO_ROOT  — path to repo root, e.g.:
        export REPO_ROOT=/work/11289/cmr4983/ls6/ECE382N-FINAL-Project-SP26-cmr4983-gwl459

Directory layout:
    $REPO_ROOT/results/<date>/1_cores/<run>/<suite>/<bench>/
        <trace_stem>_bin:<prefetcher>.o<jobid>
    $REPO_ROOT/vectors/weights/<suite>_<bench>.T.0.weights
    $REPO_ROOT/vectors/simpoints/<suite>_<bench>.T.0.simpoints

Trace-name to simpoint-interval mapping
----------------------------------------
Trace names encode start instruction in millions:
    tinymlperf_ad0M       -> slice starts at instruction 0
    tinymlperf_ad112400M  -> slice starts at instruction 112,400 M

The .simpoints file stores interval *indices* (0-based integers):
    562  0   <- interval index 562, cluster 0
    0    1   <- interval index 0,   cluster 1

So:  trace_M = interval_index x sim_M_stride
     e.g. 112400 = 562 x 200

The stride is inferred automatically from the data.

Raw output columns (per simpoint row)
--------------------------------------
  date, run, suite, benchmark, simpoint, trace_start_M, weight, prefetcher
  ipc, cycles, instructions
  <cache>_demand_load, <cache>_demand_miss          <- demand traffic
  <cache>_pf_requested, <cache>_pf_issued           <- prefetch volume
  <cache>_pf_useful, <cache>_pf_useless, <cache>_pf_total

Derived metrics (computed after weighted aggregation, on weighted rows only)
-----------------------------------------------------------------------------
  speedup                    IPC / IPC_none
  <cache>_pf_accuracy        useful / (useful + useless)   [0-1]
  <cache>_pf_coverage        useful / (baseline_miss + useful)  [0-1]
  <cache>_pf_bw_overhead     issued / demand_load   [ratio]
  <cache>_miss_reduction     1 - (miss_with_pf / miss_none)  [0-1]

  "baseline" for coverage/miss_reduction is always the 'none' prefetcher.
"""

import argparse
import json
import math
import os
import re
import sys
from collections import Counter, defaultdict
from pathlib import Path

import pandas as pd


# ---------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------

DEFAULT_CACHES    = ["L1D", "L2C", "LLC"]
DEFAULT_SIM_M_STRIDE = 200

CACHE_KEY_MAP = {
    "L1D":  "cpu0_L1D",
    "L1I":  "cpu0_L1I",
    "L2C":  "cpu0_L2C",
    "LLC":  "LLC",
    "STLB": "cpu0_STLB",
    "DTLB": "cpu0_DTLB",
    "ITLB": "cpu0_ITLB",
}

# Prefetcher name used as the no-prefetch baseline for derived metrics
BASELINE_PREFETCHER = "none"


# ---------------------------------------------------------------------------
# Path helpers
# ---------------------------------------------------------------------------

def find_repo_root() -> Path:
    root = os.environ.get("REPO_ROOT")
    if root:
        return Path(root)
    raise EnvironmentError(
        "REPO_ROOT is not set. Export it before running:\n"
        "  export REPO_ROOT=/work/11289/cmr4983/ls6/"
        "ECE382N-FINAL-Project-SP26-cmr4983-gwl459"
    )

def results_dir(repo: Path, date: str, run: int) -> Path:
    return repo / "results" / date / "1_cores" / str(run)

def weights_path(repo: Path, suite: str, bench: str) -> Path:
    return repo / "vectors" / "weights" / f"{suite}_{bench}.T.0.weights"

def simpoints_path(repo: Path, suite: str, bench: str) -> Path:
    return repo / "vectors" / "simpoints" / f"{suite}_{bench}.T.0.simpoints"


# ---------------------------------------------------------------------------
# SimPoint stride inference
# ---------------------------------------------------------------------------

def _infer_sim_M_stride(trace_M_values: set, known_interval_indices: set) -> int:
    """
    Infer stride: trace_M = interval_index x stride.
    Try all (trace_M, interval_index) pairs where both are non-zero and
    trace_M % interval_index == 0; return the mode of trace_M // interval_index.
    Falls back to GCD of trace_M values, then to DEFAULT_SIM_M_STRIDE.
    """
    strides = []
    for m in trace_M_values:
        if m <= 0:
            continue
        for idx in known_interval_indices:
            if idx <= 0:
                continue
            if m % idx == 0:
                strides.append(m // idx)
    if strides:
        return Counter(strides).most_common(1)[0][0]

    nonzero_M = [m for m in trace_M_values if m > 0]
    if nonzero_M:
        g = nonzero_M[0]
        for v in nonzero_M[1:]:
            g = math.gcd(g, v)
        if g > 0:
            return g

    return DEFAULT_SIM_M_STRIDE


# ---------------------------------------------------------------------------
# File parsers
# ---------------------------------------------------------------------------

def parse_weights(path: Path) -> dict:
    weights = {}
    with open(path) as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            parts = line.split()
            weights[int(parts[1])] = float(parts[0])
    return weights


def parse_simpoints(path: Path) -> dict:
    simpoints = {}
    with open(path) as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            parts = line.split()
            interval, cluster = int(parts[0]), int(parts[1])
            simpoints[cluster] = interval
    return simpoints


# Marker that ChampSim prints immediately before the Region of Interest stats
# and the JSON blob. Everything before this line is warmup/debug output and
# should be skipped — prefetchers like Triangel emit millions of debug lines
# before the simulation section, making full-file reads slow and error-prone.
_SIM_MARKER = "=== Simulation ==="


def _read_after_simulation_marker(filepath: Path) -> str:
    """
    Stream the file line-by-line until the === Simulation === marker is found,
    then return the remainder of the file as a single string.

    This avoids loading large debug preambles (e.g. Triangel emits ~144K lines
    of prefetch_line debug output before the marker) into memory and prevents
    false [{ matches inside that debug text from confusing the JSON extractor.

    Falls back to reading the full file if the marker is absent, so older
    ChampSim outputs without the marker continue to work.
    """
    try:
        with open(filepath, errors="replace") as f:
            for line in f:
                if line.strip() == _SIM_MARKER:
                    return f.read()
            # Marker not found — rewind and return full contents
            f.seek(0)
            return f.read()
    except OSError as e:
        raise


def extract_json_blob(text: str):
    """
    Find and parse the ChampSim JSON results array from the simulation-section
    text (i.e. everything after === Simulation ===).

    Scans all '[{' positions right-to-left and returns the first that parses
    as a non-empty list, avoiding confusion with inner arrays (e.g. 'cores').
    """
    candidates = []
    pos = 0
    while True:
        idx = text.find("[{", pos)
        if idx == -1:
            break
        candidates.append(idx)
        pos = idx + 1

    for idx in reversed(candidates):
        raw = text[idx:].rstrip()
        end = raw.rfind("]")
        if end == -1:
            continue
        snippet = raw[: end + 1]
        try:
            parsed = json.loads(snippet)
            if isinstance(parsed, list) and parsed:
                return parsed
        except json.JSONDecodeError:
            continue
    return None


def _sum_hits_misses(access_dict: dict) -> tuple:
    """
    Sum hit/miss counts across all access types (LOAD, RFO, PREFETCH, etc.)
    for a single cache level's JSON dict.
    Returns (total_demand_load_accesses, total_demand_load_misses).
    We count only LOAD type for demand traffic (excludes prefetch re-fetches).
    """
    load  = access_dict.get("LOAD", {})
    hits  = sum(load.get("hit",  [0]))
    misses = sum(load.get("miss", [0]))
    return hits + misses, misses


def _parse_text_fallback(sim_text: str, caches: list) -> dict | None:
    """
    Fallback parser that extracts metrics from ChampSim's plain-text output.

    Used when the JSON blob is absent — typically because the job hit the
    SLURM wall-clock limit and was killed before ChampSim could write the
    JSON block at the very end.  The text stats (IPC line, per-cache ACCESS/
    HIT/MISS lines, PREFETCH REQUESTED lines) are flushed incrementally and
    are always present in a completed simulation section.

    Returns the same flat dict as the JSON path, or None if the text cannot
    be parsed either.
    """
    # IPC / instructions / cycles
    ipc_m = re.search(
        r"CPU 0 cumulative IPC:\s+([\d.]+)\s+"
        r"instructions:\s+(\d+)\s+cycles:\s+(\d+)",
        sim_text,
    )
    if not ipc_m:
        return None

    instructions = int(ipc_m.group(2))
    cycles       = int(ipc_m.group(3))
    ipc          = float(ipc_m.group(1))

    record: dict = {
        "ipc":          ipc,
        "cycles":       cycles,
        "instructions": instructions,
    }

    # Map from the cache name used in collect_results to the prefix in the
    # text output.  LLC is "cpu0->LLC"; others are "cpu0->cpu0_<NAME>".
    TEXT_KEY = {
        "L1D":  "cpu0->cpu0_L1D",
        "L1I":  "cpu0->cpu0_L1I",
        "L2C":  "cpu0->cpu0_L2C",
        "LLC":  "cpu0->LLC",
        "DTLB": "cpu0->cpu0_DTLB",
        "ITLB": "cpu0->cpu0_ITLB",
        "STLB": "cpu0->cpu0_STLB",
    }

    for cache_name in caches:
        prefix   = cache_name.lower()
        text_key = TEXT_KEY.get(cache_name, f"cpu0->{cache_name}")

        # Demand LOAD line: "<key> LOAD  ACCESS: N  HIT: N  MISS: N ..."
        load_m = re.search(
            rf"{re.escape(text_key)}\s+LOAD\s+ACCESS:\s+(\d+)"
            rf"\s+HIT:\s+(\d+)\s+MISS:\s+(\d+)",
            sim_text,
        )
        if load_m:
            demand_load = int(load_m.group(1))
            demand_miss = int(load_m.group(3))
        else:
            demand_load = demand_miss = 0

        # Prefetch summary line: "<key> PREFETCH REQUESTED: N ISSUED: N ..."
        pf_m = re.search(
            rf"{re.escape(text_key)}\s+PREFETCH REQUESTED:\s+(\d+)"
            rf"\s+ISSUED:\s+(\d+)\s+USEFUL:\s+(\d+)\s+USELESS:\s+(\d+)",
            sim_text,
        )
        if pf_m:
            pf_req     = int(pf_m.group(1))
            pf_issued  = int(pf_m.group(2))
            pf_useful  = int(pf_m.group(3))
            pf_useless = int(pf_m.group(4))
        else:
            pf_req = pf_issued = pf_useful = pf_useless = 0

        record[f"{prefix}_demand_load"]  = demand_load
        record[f"{prefix}_demand_miss"]  = demand_miss
        record[f"{prefix}_pf_requested"] = pf_req
        record[f"{prefix}_pf_issued"]    = pf_issued
        record[f"{prefix}_pf_useful"]    = pf_useful
        record[f"{prefix}_pf_useless"]   = pf_useless
        record[f"{prefix}_pf_total"]     = pf_useful + pf_useless

    return record


def parse_champsim_output(filepath: Path, caches: list) -> dict:
    """
    Parse a ChampSim .o<jobid> file.
    Returns a flat metrics dict, or None on failure.

    Raw fields extracted per cache level:
        <prefix>_demand_load   - total demand load accesses (hits + misses)
        <prefix>_demand_miss   - demand load misses
        <prefix>_pf_requested  - prefetches requested by prefetcher
        <prefix>_pf_issued     - prefetches actually issued into cache
        <prefix>_pf_useful     - prefetches that were used before eviction
        <prefix>_pf_useless    - prefetches evicted before use
        <prefix>_pf_total      - useful + useless
    """
    try:
        # Read only the portion after === Simulation === to avoid loading
        # large debug preambles (e.g. Triangel prefetch_line spam) into memory
        text = _read_after_simulation_marker(filepath)
    except OSError as e:
        print(f"  [WARN] Cannot read {filepath}: {e}", file=sys.stderr)
        return None

    blob = extract_json_blob(text)
    if blob is None:
        # JSON absent — job likely hit the wall-clock limit and was killed
        # before ChampSim wrote the final JSON block.  Try the text fallback.
        result = _parse_text_fallback(text, caches)
        if result is not None:
            print(
                f"  [INFO] {filepath.name}: no JSON blob — metrics parsed from text output",
                file=sys.stderr,
            )
            return result
        print(
            f"  [WARN] {filepath.name}: no JSON blob and text parse also failed — skipping",
            file=sys.stderr,
        )
        return None

    sim  = blob[0]
    roi  = sim.get("roi", sim)
    cores = roi.get("cores", [])
    if not cores:
        print(f"  [WARN] No core data in {filepath}", file=sys.stderr)
        return None

    core         = cores[0]
    instructions = core.get("instructions", 0)
    cycles       = core.get("cycles", 1)
    ipc          = instructions / cycles if cycles else 0.0

    record = {
        "ipc":          ipc,
        "cycles":       cycles,
        "instructions": instructions,
    }

    for cache_name in caches:
        json_key   = CACHE_KEY_MAP.get(cache_name, cache_name)
        cache_data = roi.get(json_key, {})
        prefix     = cache_name.lower()

        demand_load, demand_miss = _sum_hits_misses(cache_data)

        record[f"{prefix}_demand_load"]    = demand_load
        record[f"{prefix}_demand_miss"]    = demand_miss
        record[f"{prefix}_pf_requested"]   = cache_data.get("prefetch requested", 0)
        record[f"{prefix}_pf_issued"]      = cache_data.get("prefetch issued",    0)
        record[f"{prefix}_pf_useful"]      = cache_data.get("useful prefetch",    0)
        record[f"{prefix}_pf_useless"]     = cache_data.get("useless prefetch",   0)
        record[f"{prefix}_pf_total"]       = (
            record[f"{prefix}_pf_useful"] + record[f"{prefix}_pf_useless"]
        )

    return record


# ---------------------------------------------------------------------------
# Filename parsing
# ---------------------------------------------------------------------------

RESULT_FILE_RE = re.compile(
    r"^(?P<trace>.+?)(?:_bin[:\-]|_(?=champsim_))(?P<prefetcher>champsim_\w+?)(?:\.o\d+)?$"
)

# Matches the numeric slice identifier in a trace stem.
# Handles both conventions:
#   tinymlperf_ad112400M  ->  (112400, M)  value = interval * stride
#   603.bwaves_s-891B     ->  (891,    B)  value IS the interval index, stride=1
# Match the numeric slice identifier immediately preceded by any non-digit
# character (letter, dot, underscore, dash).  This handles both conventions:
#   tinymlperf_ic1200M  -- number follows a letter directly (no separator)
#   603.bwaves_s-891B   -- number follows a dash
TRACE_NUM_RE = re.compile(r"(?<=[^0-9])(\d+)([MB])(?:\.champsimtrace)?")

# Extracts benchmark name from a cpu-style trace stem:
#   603.bwaves_s-891B.champsimtrace.xz  ->  603.bwaves_s
#   429.mcf-22B.champsimtrace.xz        ->  429.mcf
# Returns None for non-cpu traces where bench comes from directory layout.
BENCH_FROM_TRACE_RE = re.compile(r"^(\d+\.\S+?)-\d+[MB]")


def parse_result_filename(name: str):
    m = RESULT_FILE_RE.match(name)
    if not m:
        return None
    trace = m.group("trace").replace(".champsimtrace.xz", "").replace(".champsimtrace", "")
    return trace, m.group("prefetcher")


def trace_num_and_suffix(trace_stem: str):
    """
    Return (numeric_value, suffix_char) from a trace stem, e.g.:
        tinymlperf_ad112400M  ->  (112400, M)
        603.bwaves_s-891B     ->  (891,    B)
    Returns (0, M) if no match found.
    """
    m = TRACE_NUM_RE.search(trace_stem)
    if m:
        return int(m.group(1)), m.group(2)
    return 0, "M"


def prefetcher_short(prefetcher: str) -> str:
    return prefetcher.replace("champsim_", "")


# ---------------------------------------------------------------------------
# Derived metrics
# ---------------------------------------------------------------------------

def _safe_div(numerator, denominator):
    """Return numerator/denominator, or NaN if denominator is 0 or NaN."""
    try:
        if denominator == 0 or pd.isna(denominator):
            return float("nan")
        return numerator / denominator
    except Exception:
        return float("nan")


def compute_derived_metrics(df: pd.DataFrame, caches: list, baseline: str = BASELINE_PREFETCHER) -> pd.DataFrame:
    """
    Add derived metrics to the weighted-rows section of df.

    Operates only on rows where simpoint == 'weighted'.  Raw simpoint rows
    are left unchanged (derived metrics don't make sense per-slice).

    Metrics added
    -------------
    speedup
        IPC relative to the 'none' baseline for the same suite/benchmark.
        speedup > 1 means the prefetcher is faster.

    Per cache level:
    <cache>_pf_accuracy
        useful / (useful + useless)
        How precise the prefetcher is: 1.0 = every prefetch was used.

    <cache>_pf_coverage
        useful / (none_demand_miss + useful)
        What fraction of the 'none' baseline misses were eliminated.
        1.0 = all misses covered; 0.0 = no benefit.
        NOTE: uses none-run demand_miss as the opportunity denominator,
        which is the standard definition. Results > 1.0 are possible if
        the prefetcher also causes speculative re-fetches that show as
        demand misses in the none run but aren't in the prefetcher run;
        this is rare in practice.

    <cache>_pf_bw_overhead
        issued / demand_load
        Prefetch bandwidth as a fraction of demand bandwidth at that level.
        0.0 = no extra traffic; 1.0 = doubled the traffic.

    <cache>_miss_reduction
        1 - (demand_miss_with_pf / demand_miss_none)
        Fraction of misses eliminated vs the none baseline.
        1.0 = all misses gone; 0.0 = no change; negative = more misses.
    """
    weighted = df["simpoint"] == "weighted"

    # Pull out the none baseline rows for joining
    none_mask = weighted & (df["prefetcher"] == baseline)
    baseline  = df[none_mask].set_index(["suite", "benchmark"])

    if baseline.empty:
        print(
            f"  [INFO] No '{baseline}' prefetcher found; "
            "speedup, coverage, and miss_reduction will be NaN.",
            file=sys.stderr,
        )

    # --- speedup ---
    if not baseline.empty:
        ipc_none = baseline["ipc"].rename("_ipc_none")
        df = df.join(ipc_none, on=["suite", "benchmark"])
        df.loc[weighted, "speedup"] = df.loc[weighted, "ipc"] / df.loc[weighted, "_ipc_none"]
        df.drop(columns=["_ipc_none"], inplace=True)
    else:
        df["speedup"] = float("nan")

    # --- per-cache derived metrics ---
    for cache in caches:
        p = cache.lower()

        useful_col   = f"{p}_pf_useful"
        useless_col  = f"{p}_pf_useless"
        total_col    = f"{p}_pf_total"
        issued_col   = f"{p}_pf_issued"
        miss_col     = f"{p}_demand_miss"
        load_col     = f"{p}_demand_load"

        # Accuracy: useful / (useful + useless)
        df.loc[weighted, f"{p}_pf_accuracy"] = (
            df.loc[weighted, useful_col] /
            df.loc[weighted, total_col].replace(0, float("nan"))
        )

        # Coverage and miss reduction need the none baseline miss count
        if not baseline.empty and miss_col in baseline.columns:
            none_miss = baseline[miss_col].rename("_none_miss")
            df = df.join(none_miss, on=["suite", "benchmark"])

            # coverage = useful / (none_miss + useful)
            denom = df.loc[weighted, "_none_miss"] + df.loc[weighted, useful_col]
            df.loc[weighted, f"{p}_pf_coverage"] = (
                df.loc[weighted, useful_col] / denom.replace(0, float("nan"))
            )

            # miss_reduction = 1 - (miss_with_pf / miss_none)
            df.loc[weighted, f"{p}_miss_reduction"] = 1.0 - (
                df.loc[weighted, miss_col] /
                df.loc[weighted, "_none_miss"].replace(0, float("nan"))
            )

            df.drop(columns=["_none_miss"], inplace=True)
        else:
            df[f"{p}_pf_coverage"]   = float("nan")
            df[f"{p}_miss_reduction"] = float("nan")

        # BW overhead = issued / demand_load
        if load_col in df.columns:
            df.loc[weighted, f"{p}_pf_bw_overhead"] = (
                df.loc[weighted, issued_col] /
                df.loc[weighted, load_col].replace(0, float("nan"))
            )
        else:
            df[f"{p}_pf_bw_overhead"] = float("nan")

    return df


# ---------------------------------------------------------------------------
# Core collection logic
# ---------------------------------------------------------------------------

def collect(date: str, run: int, repo: Path, caches: list, baseline: str = BASELINE_PREFETCHER) -> pd.DataFrame:
    base = results_dir(repo, date, run)
    if not base.exists():
        raise FileNotFoundError(f"Results directory not found: {base}")

    rows = []

    for suite_dir in sorted(base.iterdir()):
        if not suite_dir.is_dir():
            continue
        suite = suite_dir.name

        # Two layouts are supported:
        #
        # A) Nested (tinymlperf):  suite_dir/bench_dir/<result_files>
        #    bench name = bench_dir.name (e.g. "ad")
        #
        # B) Flat (cpu2006/cpu2017):  suite_dir/<result_files>
        #    bench name is embedded in each filename (e.g. "603.bwaves_s")
        #    detected when suite_dir contains result files directly
        #
        # We check whether suite_dir contains any result files at the top
        # level.  If it does, treat it as layout B; otherwise use layout A.

        top_level_results = [
            f for f in suite_dir.iterdir()
            if f.is_file() and parse_result_filename(f.name) is not None
        ]

        if top_level_results:
            # Layout B: group files by the bench name extracted from filename
            bench_file_map = defaultdict(list)
            for result_file in top_level_results:
                trace_stem, _ = parse_result_filename(result_file.name)
                bm = BENCH_FROM_TRACE_RE.match(trace_stem)
                bench_name = bm.group(1) if bm else trace_stem.split("-")[0]
                bench_file_map[bench_name].append(result_file)
            bench_dirs_to_process = [
                (bench_name, suite_dir, files)
                for bench_name, files in sorted(bench_file_map.items())
            ]
        else:
            # Layout A: each sub-directory is a benchmark
            bench_dirs_to_process = [
                (d.name, d, None)
                for d in sorted(suite_dir.iterdir())
                if d.is_dir()
            ]

        for bench, bench_dir, prefiltered_files in bench_dirs_to_process:

            # ---- Load SimPoint weights ---------------------------------------
            w_path  = weights_path(repo, suite, bench)
            sp_path = simpoints_path(repo, suite, bench)

            if not w_path.exists() or not sp_path.exists():
                print(
                    f"  [WARN] Missing weights/simpoints for {suite}/{bench}",
                    file=sys.stderr,
                )
                interval_weight = {}
            else:
                weights_map   = parse_weights(w_path)
                simpoints_map = parse_simpoints(sp_path)
                interval_weight = {
                    interval: weights_map.get(cluster, 0.0)
                    for cluster, interval in simpoints_map.items()
                }
                total_w = sum(interval_weight.values())
                if total_w > 0 and abs(total_w - 1.0) > 1e-4:
                    print(
                        f"  [WARN] {suite}/{bench} weights sum to {total_w:.4f}, "
                        "renormalising",
                        file=sys.stderr,
                    )
                    interval_weight = {k: v / total_w for k, v in interval_weight.items()}

            # ---- Pass 1: collect filenames & M/B-values -------------------
            # For flat (cpu) layout prefiltered_files is already set;
            # for nested (tinymlperf) layout scan bench_dir directly.
            #
            # Two filename conventions can coexist for the same run:
            #   <trace>_bin:<pf>.o<jobid>   SLURM-named output file
            #   <trace>_bin:<pf>             no-suffix output file
            # Both match the regex and represent the same result.
            # We deduplicate on (trace_stem, prefetcher), preferring the
            # .o<jobid> file when both are present.
            file_iter = (
                sorted(prefiltered_files)
                if prefiltered_files is not None
                else sorted(bench_dir.iterdir())
            )
            # key: (trace_stem, prefetcher) -> (result_file, trace_M)
            # key: (trace_stem, prefetcher) -> (result_file, trace_M, has_jobid, is_nonempty)
            seen_keys: dict = {}
            for result_file in file_iter:
                parsed = parse_result_filename(result_file.name)
                if parsed is None:
                    continue
                trace_stem, prefetcher = parsed
                trace_M, _suffix = trace_num_and_suffix(trace_stem)
                key          = (trace_stem, prefetcher)
                has_jobid    = bool(re.search(r"\.o\d+$", result_file.name))
                is_nonempty  = result_file.stat().st_size > 0
                if key not in seen_keys:
                    seen_keys[key] = (result_file, trace_M, has_jobid, is_nonempty)
                else:
                    _, _, existing_jobid, existing_nonempty = seen_keys[key]
                    # Priority: non-empty > empty; within same emptiness, no-suffix > .o<jobid>
                    # The no-suffix file is the direct ChampSim stdout redirect and is
                    # always preferred over the SLURM .o copy when both are non-empty.
                    better = (
                        (is_nonempty and not existing_nonempty) or
                        (is_nonempty == existing_nonempty and not has_jobid and existing_jobid)
                    )
                    if better:
                        seen_keys[key] = (result_file, trace_M, has_jobid, is_nonempty)
            # Warn once per skipped empty file with no non-empty counterpart
            for (trace_stem, pf), (rf, tm, hj, nonempty) in seen_keys.items():
                if not nonempty:
                    print(
                        f"  [SKIP] {rf.name}: file is empty — skipping",
                        file=sys.stderr,
                    )
            result_files_info = [
                (rf, trace_stem, pf, tm)
                for (trace_stem, pf), (rf, tm, _, nonempty) in seen_keys.items()
                if nonempty
            ]

            if not result_files_info:
                continue

            # ---- Infer M-stride ---------------------------------------------
            trace_M_set  = {info[3] for info in result_files_info}
            sim_M_stride = _infer_sim_M_stride(trace_M_set, set(interval_weight.keys()))

            print(
                f"  {suite}/{bench}: {len(result_files_info)} files, "
                f"stride={sim_M_stride}M, "
                f"trace_M={sorted(trace_M_set)}, "
                f"intervals={sorted(interval_weight.keys())}",
                file=sys.stderr,
            )

            # ---- Pass 2: parse each result file -----------------------------
            # raw_metric_cols are the ones we weighted-average across simpoints
            raw_metric_cols = (
                ["ipc", "cycles", "instructions"]
                + [
                    f"{c.lower()}_{s}"
                    for c in caches
                    for s in ("demand_load", "demand_miss",
                              "pf_requested", "pf_issued",
                              "pf_useful", "pf_useless", "pf_total")
                ]
            )

            pref_rows = defaultdict(list)

            for result_file, trace_stem, prefetcher, trace_M in result_files_info:
                simpoint_idx = (trace_M // sim_M_stride) if sim_M_stride > 0 else trace_M
                metrics = parse_champsim_output(result_file, caches)
                if metrics is None:
                    continue

                weight = interval_weight.get(simpoint_idx)
                if weight is None:
                    if interval_weight:
                        # Trace interval not in the SimPoint set — skip it.
                        # The .simpoints file is the ground truth; any result
                        # file whose computed interval is absent was not part
                        # of the sampling campaign (stale run, extra slice, etc).
                        print(
                            f"  [SKIP] interval {simpoint_idx} "
                            f"(trace M={trace_M}, stride={sim_M_stride}) "
                            f"not in simpoint set {sorted(interval_weight)}",
                            file=sys.stderr,
                        )
                    continue

                pf_name = prefetcher_short(prefetcher)
                rows.append({
                    "date":          date,
                    "run":           run,
                    "suite":         suite,
                    "benchmark":     bench,
                    "simpoint":      simpoint_idx,
                    "trace_start_M": trace_M,
                    "weight":        weight,
                    "prefetcher":    pf_name,
                    **metrics,
                })
                pref_rows[pf_name].append(
                    {"simpoint": simpoint_idx, "weight": weight, **metrics}
                )

            # ---- Weighted aggregate per prefetcher --------------------------
            for pref, sp_rows in pref_rows.items():
                valid = [r for r in sp_rows if r.get("weight") is not None]
                if not valid:
                    continue
                w_sum = sum(r["weight"] for r in valid)
                if w_sum == 0:
                    continue

                weighted_row = {
                    "date":          date,
                    "run":           run,
                    "suite":         suite,
                    "benchmark":     bench,
                    "simpoint":      "weighted",
                    "trace_start_M": None,
                    "weight":        round(w_sum, 6),
                    "prefetcher":    pref,
                }
                for col in raw_metric_cols:
                    if col in valid[0]:
                        weighted_row[col] = (
                            sum(r["weight"] * r[col] for r in valid) / w_sum
                        )
                rows.append(weighted_row)

    if not rows:
        raise RuntimeError(
            f"No result files found under {base}. "
            "Check that --date and --run are correct."
        )

    df = pd.DataFrame(rows)

    # ---- Compute derived metrics on weighted rows ---------------------------
    df = compute_derived_metrics(df, caches, baseline)

    # ---- Column ordering ----------------------------------------------------
    meta_cols = ["date", "run", "suite", "benchmark", "simpoint",
                 "trace_start_M", "weight", "prefetcher"]
    # Group raw and derived columns by cache level for readability
    ordered_metric_cols = ["ipc", "cycles", "instructions", "speedup"]
    for c in caches:
        p = c.lower()
        ordered_metric_cols += [
            f"{p}_demand_load",    f"{p}_demand_miss",
            f"{p}_pf_requested",   f"{p}_pf_issued",
            f"{p}_pf_useful",      f"{p}_pf_useless",   f"{p}_pf_total",
            f"{p}_pf_accuracy",    f"{p}_pf_coverage",
            f"{p}_pf_bw_overhead", f"{p}_miss_reduction",
        ]
    # Any remaining columns not explicitly ordered go at the end
    extra = [c for c in df.columns if c not in meta_cols + ordered_metric_cols]
    final_cols = meta_cols + [c for c in ordered_metric_cols if c in df.columns] + extra

    return df[final_cols]


# ---------------------------------------------------------------------------
# Display helpers
# ---------------------------------------------------------------------------

def print_summary_table(df: pd.DataFrame, caches: list) -> None:
    weighted = df[df["simpoint"] == "weighted"].copy()
    if weighted.empty:
        print("No weighted results to display.")
        return

    def pivot_print(title, col, fmt=".4f"):
        if col not in weighted.columns:
            return
        print(f"\n{'=' * 72}")
        print(title)
        print("=" * 72)
        tbl = weighted.pivot_table(
            index=["suite", "benchmark"], columns="prefetcher", values=col
        )
        print(tbl.round(4).to_string())

    pivot_print("IPC  (weighted)", "ipc")
    pivot_print("SPEEDUP over none baseline  (weighted)", "speedup")

    for cache in caches:
        p = cache.lower()
        pivot_print(f"{cache}  accuracy  = useful / (useful+useless)",
                    f"{p}_pf_accuracy")
        pivot_print(f"{cache}  coverage  = useful / (none_miss + useful)",
                    f"{p}_pf_coverage")
        pivot_print(f"{cache}  miss reduction  vs none baseline",
                    f"{p}_miss_reduction")
        pivot_print(f"{cache}  BW overhead  = issued / demand_load",
                    f"{p}_pf_bw_overhead")


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------

def main():
    parser = argparse.ArgumentParser(
        description="Collect and aggregate ChampSim SimPoint results."
    )
    parser.add_argument("--date", required=True,
                        help="Run date YYYY-MM-DD, e.g. 2026-04-19")
    parser.add_argument("--run", type=int, required=True,
                        help="Run number (used in 1_cores/<run>/ path)")
    parser.add_argument("--cache", nargs="+", default=DEFAULT_CACHES,
                        dest="caches", metavar="CACHE",
                        help=(f"Cache levels (default: {' '.join(DEFAULT_CACHES)}). "
                              f"Valid: {', '.join(CACHE_KEY_MAP.keys())}"))
    parser.add_argument("--csv", metavar="FILE",
                        help="Write full results table to CSV")
    parser.add_argument("--repo-root", metavar="PATH",
                        help="Override REPO_ROOT environment variable")
    parser.add_argument("--no-simpoints", action="store_true",
                        help="Omit per-simpoint rows; keep only weighted rows")
    parser.add_argument("--baseline", default=BASELINE_PREFETCHER,
                        metavar="PREFETCHER",
                        help=(f"Prefetcher name used as no-prefetch baseline "
                              f"(default: {BASELINE_PREFETCHER})"))

    args = parser.parse_args()

    repo = Path(args.repo_root) if args.repo_root else None
    if repo is None:
        try:
            repo = find_repo_root()
        except EnvironmentError as e:
            print(f"ERROR: {e}", file=sys.stderr)
            sys.exit(1)

    print(f"Repo root  : {repo}")
    print(f"Date       : {args.date}")
    print(f"Run        : {args.run}")
    print(f"Caches     : {', '.join(args.caches)}")
    print(f"Baseline   : {BASELINE_PREFETCHER}")

    try:
        df = collect(args.date, args.run, repo, args.caches, args.baseline)
    except (FileNotFoundError, RuntimeError) as e:
        print(f"ERROR: {e}", file=sys.stderr)
        sys.exit(1)

    if args.no_simpoints:
        df = df[df["simpoint"] == "weighted"]

    print_summary_table(df, args.caches)

    print("\n" + "=" * 72)
    print("FULL TABLE")
    print("=" * 72)
    with pd.option_context("display.max_rows", None,
                           "display.max_columns", None,
                           "display.width", 240):
        print(df.to_string(index=False))

    if args.csv:
        out = Path(args.csv)
        df.to_csv(out, index=False)
        print(f"\nResults written to: {out}")
    else:
        print("\nTip: pass --csv results.csv to save for plotting.")


if __name__ == "__main__":
    main()