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
    $REPO_ROOT/results/<date>/<run>_cores/<run>/<suite>/<bench>/
        <trace_stem>_bin:<prefetcher>.o<jobid>

    $REPO_ROOT/vectors/weights/<suite>_<bench>.T.0.weights
    $REPO_ROOT/vectors/simpoints/<suite>_<bench>.T.0.simpoints

How trace names map to simpoint intervals
-----------------------------------------
ChampSim trace names encode the *start instruction* in millions:
    tinymlperf_ad0M       -> slice starts at instruction 0
    tinymlperf_ad112400M  -> slice starts at instruction 112,400,000,000

The .simpoints file stores interval *indices* (0-based integers):
    562  0   <- interval index 562, cluster 0
    0    1   <- interval index 0,   cluster 1

Relationship:  trace_M_number = interval_index x sim_instructions_M_per_interval
               e.g.  112400   = 562           x 200

The script automatically infers the stride (200M in the above case) by
dividing each non-zero trace_M by each non-zero interval index and taking
the mode.  This is robust to any slice size ChampSim was configured with.

Output columns:
    date, run, suite, benchmark, simpoint, trace_start_M, weight, prefetcher,
    ipc, cycles, instructions,
    <cache>_pf_requested, <cache>_pf_issued,
    <cache>_pf_useful, <cache>_pf_useless, <cache>_pf_total

A "weighted" summary row (simpoint == "weighted") is appended per
bench/prefetcher pair combining all simpoints by their weights.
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
# Defaults / constants
# ---------------------------------------------------------------------------

DEFAULT_CACHES = ["L1D", "L2C", "LLC"]
DEFAULT_SIM_M_STRIDE = 200  # fallback: 200 M instructions per simpoint interval

# Map from user-facing cache name -> key used in ChampSim JSON output
CACHE_KEY_MAP = {
    "L1D":  "cpu0_L1D",
    "L1I":  "cpu0_L1I",
    "L2C":  "cpu0_L2C",
    "LLC":  "LLC",
    "STLB": "cpu0_STLB",
    "DTLB": "cpu0_DTLB",
    "ITLB": "cpu0_ITLB",
}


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
    return repo / "results" / date / f"1_cores" / str(run)


def weights_path(repo: Path, suite: str, bench: str) -> Path:
    return repo / "vectors" / "weights" / f"{suite}_{bench}.T.0.weights"


def simpoints_path(repo: Path, suite: str, bench: str) -> Path:
    return repo / "vectors" / "simpoints" / f"{suite}_{bench}.T.0.simpoints"


# ---------------------------------------------------------------------------
# SimPoint stride inference
# ---------------------------------------------------------------------------

def _infer_sim_M_stride(trace_M_values: set[int], known_interval_indices: set[int]) -> int:
    """
    Infer the number of millions of instructions represented by each
    simpoint interval slot.

    For every pair (trace_M, interval_index) where both are non-zero and
    trace_M is divisible by interval_index, compute stride = trace_M / idx.
    Return the most common stride across all such pairs.

    Example:
        trace_M_values={0, 112400}, known_interval_indices={0, 562}
        -> 112400 / 562 = 200  => stride = 200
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

    # Fallback 1: GCD of non-zero trace M values
    nonzero_M = [m for m in trace_M_values if m > 0]
    if nonzero_M:
        g = nonzero_M[0]
        for v in nonzero_M[1:]:
            g = math.gcd(g, v)
        if g > 0:
            return g

    # Fallback 2: hardcoded default
    return DEFAULT_SIM_M_STRIDE


# ---------------------------------------------------------------------------
# File parsers
# ---------------------------------------------------------------------------

def parse_weights(path: Path) -> dict[int, float]:
    """Return {cluster_id: weight} from a .weights file."""
    weights: dict[int, float] = {}
    with open(path) as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            parts = line.split()
            weights[int(parts[1])] = float(parts[0])
    return weights


def parse_simpoints(path: Path) -> dict[int, int]:
    """Return {cluster_id: interval_index} from a .simpoints file."""
    simpoints: dict[int, int] = {}
    with open(path) as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            parts = line.split()
            interval, cluster = int(parts[0]), int(parts[1])
            simpoints[cluster] = interval
    return simpoints


def extract_json_blob(text: str) -> list | None:
    """
    ChampSim appends a JSON array at the end of its output.

    We scan ALL '[{' positions and try each from right-to-left until one
    parses as a non-empty list.  This avoids confusing the inner 'cores'
    array (which also starts with '[{') with the outer simulation array.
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


def parse_champsim_output(filepath: Path, caches: list[str]) -> dict | None:
    """
    Parse a ChampSim .o<jobid> output file.
    Returns a flat metrics dict, or None on failure.
    """
    try:
        text = filepath.read_text(errors="replace")
    except OSError as e:
        print(f"  [WARN] Cannot read {filepath}: {e}", file=sys.stderr)
        return None

    blob = extract_json_blob(text)
    if blob is None:
        print(f"  [WARN] No JSON blob found in {filepath}", file=sys.stderr)
        return None

    sim = blob[0]
    roi = sim.get("roi", sim)  # some ChampSim versions nest stats under "roi"

    cores = roi.get("cores", [])
    if not cores:
        print(f"  [WARN] No core data in {filepath}", file=sys.stderr)
        return None

    core         = cores[0]
    instructions = core.get("instructions", 0)
    cycles       = core.get("cycles", 1)
    ipc          = instructions / cycles if cycles else 0.0

    record: dict = {
        "ipc":          ipc,
        "cycles":       cycles,
        "instructions": instructions,
    }

    for cache_name in caches:
        json_key   = CACHE_KEY_MAP.get(cache_name, cache_name)
        cache_data = roi.get(json_key, {})
        prefix     = cache_name.lower()
        record[f"{prefix}_pf_requested"] = cache_data.get("prefetch requested", 0)
        record[f"{prefix}_pf_issued"]    = cache_data.get("prefetch issued",    0)
        record[f"{prefix}_pf_useful"]    = cache_data.get("useful prefetch",    0)
        record[f"{prefix}_pf_useless"]   = cache_data.get("useless prefetch",   0)
        record[f"{prefix}_pf_total"]     = (
            record[f"{prefix}_pf_useful"] + record[f"{prefix}_pf_useless"]
        )

    return record


# ---------------------------------------------------------------------------
# Filename parsing
# ---------------------------------------------------------------------------

# Matches filenames like:
#   tinymlperf_ad0M.champsimtrace.xz_bin:champsim_berti.o3040440
#   tinymlperf_ad112400M.champsimtrace.xz_bin:champsim_none.o3040511
RESULT_FILE_RE = re.compile(
    r"^(?P<trace>.+?)_bin[:\-](?P<prefetcher>champsim_[^.]+)\.o\d+$"
)

# Extracts the M-number from a trace stem, e.g. tinymlperf_ad112400M -> 112400
TRACE_M_RE = re.compile(r"(\d+)M(?:\.champsimtrace)?")


def parse_result_filename(name: str) -> tuple[str, str] | None:
    """Return (trace_stem, prefetcher_string) or None."""
    m = RESULT_FILE_RE.match(name)
    if not m:
        return None
    return m.group("trace"), m.group("prefetcher")


def prefetcher_short(prefetcher: str) -> str:
    """champsim_berti -> berti"""
    return prefetcher.replace("champsim_", "")


# ---------------------------------------------------------------------------
# Core collection logic
# ---------------------------------------------------------------------------

def collect(date: str, run: int, repo: Path, caches: list[str]) -> pd.DataFrame:
    base = results_dir(repo, date, run)
    if not base.exists():
        raise FileNotFoundError(f"Results directory not found: {base}")

    rows: list[dict] = []

    for suite_dir in sorted(base.iterdir()):
        if not suite_dir.is_dir():
            continue
        suite = suite_dir.name

        for bench_dir in sorted(suite_dir.iterdir()):
            if not bench_dir.is_dir():
                continue
            bench = bench_dir.name

            # ---- Load SimPoint data -----------------------------------------
            w_path  = weights_path(repo, suite, bench)
            sp_path = simpoints_path(repo, suite, bench)

            if not w_path.exists() or not sp_path.exists():
                print(
                    f"  [WARN] Missing weights/simpoints for {suite}/{bench}",
                    file=sys.stderr,
                )
                interval_weight: dict[int, float] = {}
            else:
                weights_map   = parse_weights(w_path)   # cluster -> weight
                simpoints_map = parse_simpoints(sp_path) # cluster -> interval_index

                # Build interval_index -> weight
                interval_weight = {
                    interval: weights_map.get(cluster, 0.0)
                    for cluster, interval in simpoints_map.items()
                }

                # Normalise (weights should already sum to ~1.0)
                total_w = sum(interval_weight.values())
                if total_w > 0 and abs(total_w - 1.0) > 1e-4:
                    print(
                        f"  [WARN] {suite}/{bench} weights sum to {total_w:.4f}, "
                        "renormalising",
                        file=sys.stderr,
                    )
                    interval_weight = {
                        k: v / total_w for k, v in interval_weight.items()
                    }

            # ---- Pass 1: scan filenames to collect trace M-values -----------
            # We need ALL M-values before we can infer the stride, so we do
            # a cheap filename-only scan first.
            result_files_info: list[tuple[Path, str, str, int]] = []
            for result_file in sorted(bench_dir.iterdir()):
                parsed = parse_result_filename(result_file.name)
                if parsed is None:
                    continue
                trace_stem, prefetcher = parsed
                m_match = TRACE_M_RE.search(trace_stem)
                trace_M = int(m_match.group(1)) if m_match else 0
                result_files_info.append(
                    (result_file, trace_stem, prefetcher, trace_M)
                )

            if not result_files_info:
                continue

            # Infer stride: trace_M_number = interval_index x stride
            trace_M_set  = {info[3] for info in result_files_info}
            sim_M_stride = _infer_sim_M_stride(trace_M_set, set(interval_weight.keys()))

            print(
                f"  {suite}/{bench}: {len(result_files_info)} files, "
                f"stride={sim_M_stride}M, "
                f"trace_M_values={sorted(trace_M_set)}, "
                f"interval_indices={sorted(interval_weight.keys())}",
                file=sys.stderr,
            )

            # ---- Pass 2: parse each result file ------------------------------
            pref_rows: dict[str, list[dict]] = defaultdict(list)

            for result_file, trace_stem, prefetcher, trace_M in result_files_info:
                # Map start-instruction M-value -> interval index
                simpoint_idx = (trace_M // sim_M_stride) if sim_M_stride > 0 else trace_M

                metrics = parse_champsim_output(result_file, caches)
                if metrics is None:
                    continue

                weight = interval_weight.get(simpoint_idx)
                if weight is None and interval_weight:
                    print(
                        f"  [WARN] No weight for interval {simpoint_idx} "
                        f"(trace M={trace_M}, stride={sim_M_stride}). "
                        f"Known: {sorted(interval_weight)}",
                        file=sys.stderr,
                    )

                pf_name = prefetcher_short(prefetcher)
                row = {
                    "date":          date,
                    "run":           run,
                    "suite":         suite,
                    "benchmark":     bench,
                    "simpoint":      simpoint_idx,
                    "trace_start_M": trace_M,
                    "weight":        weight,
                    "prefetcher":    pf_name,
                    **metrics,
                }
                rows.append(row)
                pref_rows[pf_name].append(
                    {"simpoint": simpoint_idx, "weight": weight, **metrics}
                )

            # ---- Weighted aggregate per prefetcher ---------------------------
            metric_cols = (
                ["ipc", "cycles", "instructions"]
                + [
                    f"{c.lower()}_{s}"
                    for c in caches
                    for s in ("pf_requested", "pf_issued",
                              "pf_useful", "pf_useless", "pf_total")
                ]
            )

            for pref, sp_rows in pref_rows.items():
                valid = [r for r in sp_rows if r.get("weight") is not None]
                if not valid:
                    continue
                w_sum = sum(r["weight"] for r in valid)
                if w_sum == 0:
                    continue

                weighted_row: dict = {
                    "date":          date,
                    "run":           run,
                    "suite":         suite,
                    "benchmark":     bench,
                    "simpoint":      "weighted",
                    "trace_start_M": None,
                    "weight":        round(w_sum, 6),
                    "prefetcher":    pref,
                }
                for col in metric_cols:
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

    # Reorder: metadata first, then metrics
    meta_cols   = ["date", "run", "suite", "benchmark", "simpoint",
                   "trace_start_M", "weight", "prefetcher"]
    metric_cols = [c for c in df.columns if c not in meta_cols]
    return df[meta_cols + metric_cols]


# ---------------------------------------------------------------------------
# Display helpers
# ---------------------------------------------------------------------------

def print_summary_table(df: pd.DataFrame, caches: list[str]) -> None:
    weighted = df[df["simpoint"] == "weighted"].copy()
    if weighted.empty:
        print("No weighted results to display.")
        return

    print("\n" + "=" * 70)
    print("WEIGHTED IPC BY PREFETCHER x BENCHMARK")
    print("=" * 70)
    ipc_pivot = weighted.pivot_table(
        index=["suite", "benchmark"], columns="prefetcher", values="ipc"
    )
    print(ipc_pivot.round(4).to_string())

    for cache in caches:
        prefix = cache.lower()
        cols   = [f"{prefix}_pf_requested", f"{prefix}_pf_issued",
                  f"{prefix}_pf_useful",    f"{prefix}_pf_useless"]
        avail  = [c for c in cols if c in weighted.columns]
        if not avail:
            continue
        print(f"\n{'=' * 70}")
        print(f"{cache} PREFETCH STATS (weighted averages)")
        print("=" * 70)
        print(
            weighted[["suite", "benchmark", "prefetcher"] + avail].to_string(index=False)
        )


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------

def main():
    parser = argparse.ArgumentParser(
        description="Collect and aggregate ChampSim SimPoint results."
    )
    parser.add_argument(
        "--date", required=True,
        help="Run date in YYYY-MM-DD format, e.g. 2026-04-19",
    )
    parser.add_argument(
        "--run", type=int, required=True,
        help="Run number (used in <run>_cores/<run>/ path)",
    )
    parser.add_argument(
        "--cache", nargs="+", default=DEFAULT_CACHES, dest="caches",
        metavar="CACHE",
        help=(
            f"Cache levels to extract prefetch stats for "
            f"(default: {' '.join(DEFAULT_CACHES)}). "
            f"Valid: {', '.join(CACHE_KEY_MAP.keys())}"
        ),
    )
    parser.add_argument(
        "--csv", metavar="FILE",
        help="Write full results table to this CSV file",
    )
    parser.add_argument(
        "--repo-root", metavar="PATH",
        help="Override REPO_ROOT environment variable",
    )
    parser.add_argument(
        "--no-simpoints", action="store_true",
        help="Omit per-simpoint rows; keep only weighted aggregate rows",
    )

    args = parser.parse_args()

    repo = Path(args.repo_root) if args.repo_root else None
    if repo is None:
        try:
            repo = find_repo_root()
        except EnvironmentError as e:
            print(f"ERROR: {e}", file=sys.stderr)
            sys.exit(1)

    print(f"Repo root : {repo}")
    print(f"Date      : {args.date}")
    print(f"Run       : {args.run}")
    print(f"Caches    : {', '.join(args.caches)}")

    try:
        df = collect(args.date, args.run, repo, args.caches)
    except (FileNotFoundError, RuntimeError) as e:
        print(f"ERROR: {e}", file=sys.stderr)
        sys.exit(1)

    if args.no_simpoints:
        df = df[df["simpoint"] == "weighted"]

    print_summary_table(df, args.caches)

    print("\n" + "=" * 70)
    print("FULL TABLE (all simpoints + weighted rows)")
    print("=" * 70)
    with pd.option_context(
        "display.max_rows",    None,
        "display.max_columns", None,
        "display.width",       220,
    ):
        print(df.to_string(index=False))

    if args.csv:
        out = Path(args.csv)
        df.to_csv(out, index=False)
        print(f"\nResults written to: {out}")
    else:
        print(
            "\nTip: pass --csv results.csv to save the full table "
            "for further analysis / plotting."
        )


if __name__ == "__main__":
    main()
