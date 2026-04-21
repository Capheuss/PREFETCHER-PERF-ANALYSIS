#!/usr/bin/env python3
"""
plot_results.py — Visualise prefetcher performance across benchmark eras.

Framing
-------
The subject of every chart is a single prefetcher.  The x-axis is the set of
benchmarks ordered chronologically by suite era (cpu2006 → cpu2017 →
tinymlperf → dcperf → …).  This lets you see how each prefetcher's
effectiveness changes as workloads evolve over time.

Multiple CSV files in the post_proc/ directory are treated as separate runs
of the same experiment.  Any (benchmark, prefetcher) pair that appears in
more than one CSV is averaged across those runs before plotting.

Usage
-----
    python plot_results.py                          # post_proc/ -> figures/
    python plot_results.py --post-proc post_proc/ --out figures/
    python plot_results.py --suite cpu2017          # single suite only

Chart catalogue
---------------
figures/
  01_speedup/           line+bar — speedup over none baseline, one subplot per prefetcher
  02_ipc/               bar      — raw IPC across benchmarks, one subplot per prefetcher
  03_miss_reduction/    line     — miss reduction per cache level, one subplot per prefetcher
  04_accuracy_coverage/ scatter  — accuracy vs coverage bubble, one subplot per active cache level
  05_useful_useless/    stacked bar — useful vs useless counts, one subplot per prefetcher
  06_bw_overhead/       bar      — bandwidth overhead, one subplot per prefetcher
"""

import argparse
import sys
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import matplotlib.patches as mpatches
import matplotlib.ticker as mticker
import numpy as np
import pandas as pd


# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------

# Chronological era ordering for suites.  Suites not listed here sort last
# alphabetically so future suites appear at the right of the x-axis.
SUITE_ERA_ORDER = ["cpu2006", "cpu2017", "tinymlperf", "dcperf"]

# Suite -> background band colour for x-axis shading
SUITE_BAND_COLORS = {
    "cpu2006":    "#FFF9C4",   # pale yellow
    "cpu2017":    "#FFECB3",   # pale amber
    "tinymlperf": "#E8F5E9",   # pale green
    "dcperf":     "#E3F2FD",   # pale blue
}
DEFAULT_BAND = "#F5F5F5"

# One colour per prefetcher — consistent across every chart
PREFETCHER_COLORS = {
    "berti":    "#2196F3",   # blue
    "ipstride": "#FF9800",   # orange
    "spp":      "#4CAF50",   # green
    "isb":      "#9C27B0",   # purple
    "triangel": "#F44336",   # red
    "bingo":    "#00BCD4",   # cyan
    "mlop":     "#795548",   # brown
}
DEFAULT_PF_COLOR = "#607D8B"

CACHE_LEVELS = ["l1d", "l2c", "llc"]
CACHE_LABELS = {"l1d": "L1D", "l2c": "L2C", "llc": "LLC"}
# Line style per cache level so they're distinguishable even in greyscale
CACHE_LINE  = {"l1d": "-",  "l2c": "--", "llc": ":"}
CACHE_MARKER = {"l1d": "o", "l2c": "s",  "llc": "^"}

FIG_DPI   = 150
NONE_PF   = "none"           # name of the no-prefetch baseline


def pf_color(pf: str) -> str:
    return PREFETCHER_COLORS.get(pf.lower(), DEFAULT_PF_COLOR)


# ---------------------------------------------------------------------------
# Data loading & merging
# ---------------------------------------------------------------------------

def load_and_merge(post_proc_dir: Path, suite_filter: str | None) -> pd.DataFrame:
    """
    Load every CSV in post_proc_dir, keep only 'weighted' simpoint rows,
    and average any (suite, benchmark, prefetcher) combinations that appear
    in more than one file.
    """
    csvs = sorted(post_proc_dir.glob("*.csv"))
    if not csvs:
        print(f"ERROR: No CSV files found in {post_proc_dir}", file=sys.stderr)
        sys.exit(1)

    frames = []
    for path in csvs:
        try:
            df = pd.read_csv(path)
            df["_source"] = path.stem
            frames.append(df)
            print(f"  Loaded {path.name}  ({len(df)} rows)")
        except Exception as e:
            print(f"  [WARN] Could not read {path.name}: {e}", file=sys.stderr)

    raw = pd.concat(frames, ignore_index=True)
    raw = raw[raw["simpoint"] == "weighted"].copy()

    if suite_filter:
        raw = raw[raw["suite"] == suite_filter]
        if raw.empty:
            print(f"ERROR: No data for suite '{suite_filter}'", file=sys.stderr)
            sys.exit(1)

    # Coerce all numeric columns
    num_cols = raw.select_dtypes(include="number").columns
    raw[num_cols] = raw[num_cols].apply(pd.to_numeric, errors="coerce")

    # Average across runs for any duplicated (suite, benchmark, prefetcher)
    key_cols  = ["suite", "benchmark", "prefetcher"]
    meta_cols = ["date", "run", "simpoint", "trace_start_M", "weight", "_source"]
    agg_cols  = [c for c in raw.columns if c not in key_cols + meta_cols]

    n_before = len(raw)
    df = raw.groupby(key_cols, as_index=False)[agg_cols].mean(numeric_only=True)
    n_after  = len(df)
    if n_before != n_after:
        print(f"  Averaged {n_before} raw rows -> {n_after} unique (bench, prefetcher) pairs")
    else:
        print(f"  No duplicate (bench, prefetcher) pairs across CSVs")

    # Build a stable x-axis order: sort by era then benchmark name
    suite_rank = {s: i for i, s in enumerate(SUITE_ERA_ORDER)}
    df["_suite_rank"] = df["suite"].map(suite_rank).fillna(len(SUITE_ERA_ORDER))
    df = df.sort_values(["_suite_rank", "benchmark"]).reset_index(drop=True)

    # Short label for x-axis ticks: just the benchmark name; suite shown via band
    df["bench_label"] = df["benchmark"]

    print(f"  Benchmarks  : {list(df['bench_label'].unique())}")
    print(f"  Suites      : {list(df['suite'].unique())}")
    print(f"  Prefetchers : {sorted(df['prefetcher'].unique())}")
    return df


# ---------------------------------------------------------------------------
# Shared drawing helpers
# ---------------------------------------------------------------------------

def add_suite_bands(ax, df, benchmarks):
    """
    Shade the background in suite colours.  The suite name is placed at
    the top of the band using axes-fraction coordinates so it never
    triggers a layout recalculation loop.
    """
    suite_of = dict(zip(df["bench_label"], df["suite"]))
    current_suite = None
    band_start    = -0.5
    n             = len(benchmarks)

    def _draw_band(suite, x_start, x_end):
        color = SUITE_BAND_COLORS.get(suite, DEFAULT_BAND)
        ax.axvspan(x_start, x_end, color=color, alpha=0.35, zorder=0)
        # Use data-x + axes-y transform: x in data coords, y as fraction of axes
        mid_data = (x_start + x_end) / 2
        # Clamp to visible range
        x_frac = (mid_data + 0.5) / n if n > 0 else 0.5
        x_frac = max(0.01, min(0.99, x_frac))
        ax.text(x_frac, 1.01, suite,
                ha="center", va="bottom", fontsize=7,
                color="#555555", style="italic",
                transform=ax.transAxes,
                clip_on=False)

    for i, b in enumerate(benchmarks):
        suite = suite_of.get(b, "")
        if suite != current_suite:
            if current_suite is not None:
                _draw_band(current_suite, band_start, i - 0.5)
            current_suite = suite
            band_start    = i - 0.5
    if current_suite is not None:
        _draw_band(current_suite, band_start, n - 0.5)


def style_ax(ax, benchmarks, ylabel, hline=None):
    """Apply common axis styling."""
    ax.set_xticks(range(len(benchmarks)))
    ax.set_xticklabels(benchmarks, rotation=35, ha="right", fontsize=8)
    ax.set_ylabel(ylabel, fontsize=9)
    ax.grid(axis="y", ls=":", lw=0.5, zorder=1)
    ax.set_axisbelow(True)
    ax.spines[["top", "right"]].set_visible(False)
    if hline is not None:
        ax.axhline(hline, color="black", lw=0.8, ls="--", zorder=2)
    ax.set_xlim(-0.6, len(benchmarks) - 0.4)


def save(fig, out_dir: Path, filename: str):
    out_dir.mkdir(parents=True, exist_ok=True)
    path = out_dir / filename
    fig.savefig(path, dpi=FIG_DPI, bbox_inches="tight")
    plt.close(fig)
    print(f"    -> {path}")


def prefetcher_subplots(prefetchers, figsize_per=(6, 3.5)):
    """Create a column of subplots, one per prefetcher."""
    n   = len(prefetchers)
    fig, axes = plt.subplots(n, 1,
                              figsize=(figsize_per[0], figsize_per[1] * n),
                              squeeze=False)
    return fig, [axes[i][0] for i in range(n)]


def lookup(df, bench, prefetcher, col):
    sub = df[(df["bench_label"] == bench) & (df["prefetcher"] == prefetcher)]
    if len(sub) == 0 or col not in sub.columns:
        return np.nan
    v = sub[col].iloc[0]
    return float(v) if pd.notna(v) else np.nan


# ---------------------------------------------------------------------------
# Chart 1 — Speedup
# ---------------------------------------------------------------------------

def plot_speedup(df: pd.DataFrame, out: Path):
    """
    One subplot per prefetcher.
    Bar chart showing speedup over the none baseline across all benchmarks.
    Benchmarks where the none baseline is missing show as hatched/NaN bars.
    """
    prefetchers = [p for p in df["prefetcher"].unique() if p != NONE_PF]
    if not prefetchers:
        print("    [SKIP] no non-baseline prefetchers found")
        return

    benchmarks = list(df["bench_label"].unique())
    x          = np.arange(len(benchmarks))

    fig, axes = prefetcher_subplots(prefetchers)
    fig.suptitle("Speedup vs No-Prefetch Baseline\nAcross Benchmark Eras",
                 fontsize=12, fontweight="bold")

    for ax, pf in zip(axes, prefetchers):
        vals = [lookup(df, b, pf, "speedup") for b in benchmarks]
        colors_bar = [pf_color(pf) if not np.isnan(v) else "#DDDDDD" for v in vals]
        bars = ax.bar(x, [v if not np.isnan(v) else 0 for v in vals],
                      color=colors_bar, zorder=3, edgecolor="white", linewidth=0.5)

        # Hatch bars where speedup is NaN (no none baseline for that bench)
        for bar, v in zip(bars, vals):
            if np.isnan(v):
                bar.set_hatch("///")
                bar.set_edgecolor("#AAAAAA")

        style_ax(ax, benchmarks, "Speedup", hline=1.0)
        add_suite_bands(ax, df, benchmarks)
        ax.set_title(pf, fontsize=10, fontweight="bold", color=pf_color(pf))

        # Value labels on bars
        for xi, v in zip(x, vals):
            if not np.isnan(v):
                ax.text(xi, v + 0.005, f"{v:.3f}", ha="center", va="bottom",
                        fontsize=7, color="#333333")

    # Legend for missing data
    patch = mpatches.Patch(facecolor="#DDDDDD", hatch="///",
                            edgecolor="#AAAAAA", label="No baseline available")
    fig.legend(handles=[patch], fontsize=8, loc="lower center",
               bbox_to_anchor=(0.5, -0.01), ncol=1)

    fig.tight_layout(rect=[0, 0.02, 1, 1])
    save(fig, out / "01_speedup", "speedup.png")


# ---------------------------------------------------------------------------
# Chart 2 — Raw IPC
# ---------------------------------------------------------------------------

def plot_ipc(df: pd.DataFrame, out: Path):
    """
    One subplot per prefetcher.
    Grouped bars showing raw IPC.  The none baseline is shown as a grey bar
    for reference within each benchmark group.
    """
    prefetchers = [p for p in df["prefetcher"].unique() if p != NONE_PF]
    if not prefetchers:
        return

    benchmarks = list(df["bench_label"].unique())
    x          = np.arange(len(benchmarks))

    fig, axes = prefetcher_subplots(prefetchers, figsize_per=(6, 4.2))
    fig.suptitle("Raw IPC Across Benchmark Eras",
                 fontsize=12, fontweight="bold")

    for ax, pf in zip(axes, prefetchers):
        none_vals = [lookup(df, b, NONE_PF, "ipc") for b in benchmarks]
        pf_vals   = [lookup(df, b, pf,      "ipc") for b in benchmarks]

        bw = 0.35
        ax.bar(x - bw/2, none_vals, width=bw, color="#AAAAAA",
               label="none (baseline)", zorder=3, edgecolor="white")
        ax.bar(x + bw/2, pf_vals,   width=bw, color=pf_color(pf),
               label=pf, zorder=3, edgecolor="white")

        style_ax(ax, benchmarks, "IPC")
        add_suite_bands(ax, df, benchmarks)
        ax.set_title(pf, fontsize=10, fontweight="bold", color=pf_color(pf))
        ax.legend(fontsize=8, framealpha=0.7, loc="upper left")

    fig.tight_layout()
    save(fig, out / "02_ipc", "ipc.png")


# ---------------------------------------------------------------------------
# Chart 3 — Miss reduction per cache level
# ---------------------------------------------------------------------------

def plot_miss_reduction(df: pd.DataFrame, out: Path):
    """
    One subplot per prefetcher.
    One line per cache level, showing miss reduction across benchmark eras.
    Makes it easy to see at which level each prefetcher contributes.
    """
    prefetchers = [p for p in df["prefetcher"].unique() if p != NONE_PF]
    benchmarks  = list(df["bench_label"].unique())
    x           = np.arange(len(benchmarks))

    # Only include cache levels that have any non-zero data
    active_caches = [
        c for c in CACHE_LEVELS
        if f"{c}_miss_reduction" in df.columns
        and df[df.prefetcher != NONE_PF][f"{c}_miss_reduction"].fillna(0).abs().sum() > 0
    ]
    if not active_caches:
        print("    [SKIP] no miss_reduction data")
        return

    fig, axes = prefetcher_subplots(prefetchers)
    fig.suptitle("Cache Miss Reduction Across Benchmark Eras\n(by cache level)",
                 fontsize=12, fontweight="bold")

    for ax, pf in zip(axes, prefetchers):
        for cache in active_caches:
            col  = f"{cache}_miss_reduction"
            vals = [lookup(df, b, pf, col) for b in benchmarks]
            ax.plot(x, vals, linestyle=CACHE_LINE[cache], marker=CACHE_MARKER[cache],
                    color=pf_color(pf), alpha=0.5 + 0.5 * (active_caches.index(cache) / max(len(active_caches)-1, 1)),
                    label=CACHE_LABELS[cache], linewidth=1.6, markersize=6, zorder=4)
            # Annotate non-NaN points
            for xi, v in zip(x, vals):
                if not np.isnan(v) and v > 0.01:
                    ax.text(xi, v + 0.01, f"{v:.2f}", ha="center",
                            va="bottom", fontsize=6.5, color="#444444")

        style_ax(ax, benchmarks, "Miss Reduction  (1 − miss_pf / miss_none)", hline=0.0)
        add_suite_bands(ax, df, benchmarks)
        ax.set_title(pf, fontsize=10, fontweight="bold", color=pf_color(pf))
        ax.legend(fontsize=8, framealpha=0.7, title="Cache level")

    fig.tight_layout()
    save(fig, out / "03_miss_reduction", "miss_reduction.png")


# ---------------------------------------------------------------------------
# Chart 4 — Accuracy vs Coverage scatter (one subplot per cache level)
# ---------------------------------------------------------------------------

def plot_accuracy_vs_coverage(df: pd.DataFrame, out: Path):
    """
    One subplot per active cache level.
    Each point = (prefetcher, benchmark).  Points are coloured by prefetcher
    and annotated with the benchmark name.
    The 'ideal' prefetcher sits in the top-right corner.
    """
    prefetchers = [p for p in df["prefetcher"].unique() if p != NONE_PF]

    active = []
    for cache in CACHE_LEVELS:
        acc = f"{cache}_pf_accuracy"
        cov = f"{cache}_pf_coverage"
        if acc in df.columns and cov in df.columns:
            sub = df[df.prefetcher.isin(prefetchers)]
            if sub[acc].notna().any() and (sub[acc].fillna(0) > 0).any():
                active.append(cache)

    if not active:
        print("    [SKIP] no accuracy/coverage data")
        return

    fig, axes = plt.subplots(1, len(active),
                              figsize=(6 * len(active), 5.5), squeeze=False)
    fig.suptitle("Prefetch Accuracy vs Coverage by Cache Level\n"
                 "(ideal = top-right; each point = one benchmark)",
                 fontsize=11, fontweight="bold")

    for ax, cache in zip(axes[0], active):
        acc_col = f"{cache}_pf_accuracy"
        cov_col = f"{cache}_pf_coverage"

        for pf in prefetchers:
            sub = df[df["prefetcher"] == pf].dropna(subset=[acc_col, cov_col])
            sub = sub[sub[acc_col] > 0]
            if sub.empty:
                continue
            ax.scatter(sub[cov_col], sub[acc_col],
                       color=pf_color(pf), label=pf,
                       s=90, zorder=4, edgecolors="white", linewidths=0.6)
            for _, row in sub.iterrows():
                ax.annotate(
                    f"{row['bench_label']}",
                    (row[cov_col], row[acc_col]),
                    fontsize=6.5, xytext=(5, 3), textcoords="offset points",
                    color=pf_color(pf),
                )

        ax.set_xlabel("Coverage  (useful / (none_miss + useful))", fontsize=9)
        ax.set_ylabel("Accuracy  (useful / total prefetched)", fontsize=9)
        ax.set_title(f"{CACHE_LABELS[cache]}", fontsize=10, fontweight="bold")
        ax.set_xlim(-0.02, 1.05)
        ax.set_ylim(-0.02, 1.05)
        ax.axhline(1.0, color="grey", lw=0.5, ls=":")
        ax.axvline(1.0, color="grey", lw=0.5, ls=":")
        # Annotate quadrants
        for tx, ty, label in [(0.25, 0.25, "Low cov\nLow acc"),
                               (0.75, 0.25, "High cov\nLow acc"),
                               (0.25, 0.75, "Low cov\nHigh acc"),
                               (0.72, 0.72, "Ideal")]:
            ax.text(tx, ty, label, fontsize=7, color="#AAAAAA",
                    ha="center", va="center", style="italic")
        ax.grid(ls=":", lw=0.4, zorder=0)
        ax.spines[["top", "right"]].set_visible(False)
        ax.legend(fontsize=8, framealpha=0.7, title="Prefetcher")

    fig.tight_layout()
    save(fig, out / "04_accuracy_coverage", "accuracy_vs_coverage.png")


# ---------------------------------------------------------------------------
# Chart 5 — Useful vs Useless stacked bar
# ---------------------------------------------------------------------------

def plot_useful_useless(df: pd.DataFrame, out: Path):
    """
    One subplot per prefetcher (per cache level that has data).
    Stacked bars: green = useful, red = useless.
    Shows how 'clean' each prefetcher is across benchmark eras.
    """
    prefetchers = [p for p in df["prefetcher"].unique() if p != NONE_PF]
    benchmarks  = list(df["bench_label"].unique())
    x           = np.arange(len(benchmarks))

    for cache in CACHE_LEVELS:
        ucol = f"{cache}_pf_useful"
        xcol = f"{cache}_pf_useless"
        if ucol not in df.columns:
            continue

        active_pfs = [pf for pf in prefetchers
                      if df[df.prefetcher == pf][ucol].fillna(0).sum() > 0]
        if not active_pfs:
            continue

        fig, axes = prefetcher_subplots(active_pfs)
        fig.suptitle(f"{CACHE_LABELS[cache]} — Useful vs Useless Prefetches\nAcross Benchmark Eras",
                     fontsize=12, fontweight="bold")

        for ax, pf in zip(axes, active_pfs):
            useful  = [max(lookup(df, b, pf, ucol) or 0, 0) for b in benchmarks]
            useless = [max(lookup(df, b, pf, xcol) or 0, 0) for b in benchmarks]

            ax.bar(x, useful,  color="#4CAF50", label="Useful",  zorder=3)
            ax.bar(x, useless, bottom=useful, color="#F44336", label="Useless", zorder=3)

            # Accuracy annotation above each bar
            for xi, u, ux in zip(x, useful, useless):
                total = u + ux
                if total > 0:
                    acc = u / total
                    ax.text(xi, total * 1.02, f"{acc:.0%}",
                            ha="center", va="bottom", fontsize=7, color="#333333")

            style_ax(ax, benchmarks, "Prefetch Count")
            add_suite_bands(ax, df, benchmarks)
            ax.set_title(pf, fontsize=10, fontweight="bold", color=pf_color(pf))
            ax.yaxis.set_major_formatter(mticker.FuncFormatter(
                lambda v, _: f"{v/1e6:.1f}M" if v >= 1e6 else f"{v/1e3:.0f}K"))
            ax.legend(fontsize=8, framealpha=0.7)

        fig.tight_layout()
        save(fig, out / "05_useful_useless", f"useful_useless_{cache}.png")


# ---------------------------------------------------------------------------
# Chart 6 — Bandwidth overhead
# ---------------------------------------------------------------------------

def plot_bw_overhead(df: pd.DataFrame, out: Path):
    """
    One subplot per prefetcher.
    Bar chart of issued_prefetches / demand_loads at each active cache level,
    grouped by benchmark era.
    """
    prefetchers = [p for p in df["prefetcher"].unique() if p != NONE_PF]
    benchmarks  = list(df["bench_label"].unique())
    x           = np.arange(len(benchmarks))

    active_caches = [
        c for c in CACHE_LEVELS
        if f"{c}_pf_bw_overhead" in df.columns
        and df[df.prefetcher.isin(prefetchers)][f"{c}_pf_bw_overhead"].fillna(0).sum() > 0
    ]
    if not active_caches:
        print("    [SKIP] no bw_overhead data")
        return

    bw_per_cache = 0.25
    offsets = np.linspace(
        -(len(active_caches) - 1) * bw_per_cache / 2,
         (len(active_caches) - 1) * bw_per_cache / 2,
         len(active_caches)
    )

    fig, axes = prefetcher_subplots(prefetchers)
    fig.suptitle("Prefetch Bandwidth Overhead Across Benchmark Eras\n"
                 "(issued prefetches / demand loads at active cache level)",
                 fontsize=12, fontweight="bold")

    cache_colors = {"l1d": "#1565C0", "l2c": "#E65100", "llc": "#2E7D32"}

    for ax, pf in zip(axes, prefetchers):
        for i, cache in enumerate(active_caches):
            col  = f"{cache}_pf_bw_overhead"
            vals = [lookup(df, b, pf, col) for b in benchmarks]
            ax.bar(x + offsets[i],
                   [v if not np.isnan(v) else 0 for v in vals],
                   width=bw_per_cache,
                   color=cache_colors.get(cache, "#607D8B"),
                   label=CACHE_LABELS[cache], zorder=3, edgecolor="white")

        style_ax(ax, benchmarks, "Issued PF / Demand Loads", hline=0.0)
        add_suite_bands(ax, df, benchmarks)
        ax.set_title(pf, fontsize=10, fontweight="bold", color=pf_color(pf))
        ax.legend(fontsize=8, framealpha=0.7, title="Cache level")

    fig.tight_layout()
    save(fig, out / "06_bw_overhead", "bw_overhead.png")


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------

def main():
    parser = argparse.ArgumentParser(
        description="Plot prefetcher performance across benchmark eras."
    )
    parser.add_argument("--post-proc", default="post_proc", metavar="DIR",
                        help="Directory containing result CSVs (default: post_proc/)")
    parser.add_argument("--out", default="figures", metavar="DIR",
                        help="Output directory for PNG figures (default: figures/)")
    parser.add_argument("--suite", default=None, metavar="NAME",
                        help="Filter to one suite, e.g. cpu2017 or tinymlperf")
    args = parser.parse_args()

    post_proc = Path(args.post_proc)
    out       = Path(args.out)

    if not post_proc.exists():
        print(f"ERROR: directory not found: {post_proc}", file=sys.stderr)
        sys.exit(1)

    print(f"Loading CSVs from : {post_proc}")
    df = load_and_merge(post_proc, args.suite)
    print(f"Output directory  : {out}\n")

    steps = [
        ("Speedup",               lambda: plot_speedup(df, out)),
        ("IPC",                   lambda: plot_ipc(df, out)),
        ("Miss reduction",        lambda: plot_miss_reduction(df, out)),
        ("Accuracy vs Coverage",  lambda: plot_accuracy_vs_coverage(df, out)),
        ("Useful vs Useless",     lambda: plot_useful_useless(df, out)),
        ("Bandwidth overhead",    lambda: plot_bw_overhead(df, out)),
    ]

    for i, (label, fn) in enumerate(steps, 1):
        print(f"  [{i}/{len(steps)}] {label}")
        fn()

    print(f"\nDone. Figures in {out}/")


if __name__ == "__main__":
    main()
