#!/usr/bin/env python3
"""Draw the report figures from results/summary_groups.csv (run summarize.py first).

Needs matplotlib:  python3 -m venv .venv && .venv/bin/pip install matplotlib
  .venv/bin/python analysis/plot.py results/
"""
import csv
import sys
from collections import defaultdict
from pathlib import Path

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402


def f(r, k):
    v = r.get(k, "")
    return float(v) if v not in ("", None) else None


def err(r, k):
    return f(r, k + "_ci95") or 0.0


def e1_knee(rows, out):
    """Total throughput rises then flattens; per-user speed keeps falling."""
    by = defaultdict(list)
    for r in rows:
        if r.get("experiment") == "e1":
            by[(r["model"], r["setting"])].append(r)
    for (model, _), _ in sorted(by.items()):
        fig, ax1 = plt.subplots(figsize=(7, 4.2))
        ax2 = ax1.twinx()
        for (m, setting), rs in sorted(by.items()):
            if m != model:
                continue
            rs.sort(key=lambda r: float(r["concurrency"]))
            x = [float(r["concurrency"]) for r in rs]
            ax1.errorbar(x, [f(r, "output_throughput_mean") for r in rs],
                         yerr=[err(r, "output_throughput") for r in rs], marker="o", label=f"{setting} total")
            ax2.plot(x, [f(r, "user_tok_s_median_mean") for r in rs], ls="--", marker="x", label=f"{setting} per user")
        ax2.axhline(10, color="grey", lw=0.8, ls=":")
        ax1.set_xlabel("concurrent requests")
        ax1.set_ylabel("total output throughput (tok/s)")
        ax2.set_ylabel("per-user speed, median (tok/s)")
        ax1.set_title(f"E1 knee point - {model}")
        h1, l1 = ax1.get_legend_handles_labels()
        h2, l2 = ax2.get_legend_handles_labels()
        ax1.legend(h1 + h2, l1 + l2, fontsize=8, loc="center right")
        fig.tight_layout()
        fig.savefig(out / f"e1_knee_{model}.png", dpi=150)
        plt.close(fig)


def e2_goodput(rows, out):
    by = defaultdict(list)
    for r in rows:
        if r.get("experiment") == "e2" and r.get("burstiness", "1") in ("1", "1.0", ""):
            by[(r["model"], r.get("workload", ""), r["setting"])].append(r)
    for model in sorted({k[0] for k in by}):
        fig, ax = plt.subplots(figsize=(7, 4.2))
        for (m, wl, setting), rs in sorted(by.items()):
            if m != model:
                continue
            rs.sort(key=lambda r: float(r["rate"]))
            ax.errorbar([float(r["rate"]) for r in rs], [f(r, "slo_attainment_mean") for r in rs],
                        yerr=[err(r, "slo_attainment") for r in rs], marker="o", label=f"{setting} / {wl}")
        ax.axhline(0.9, color="grey", lw=0.8, ls=":")
        ax.set_xlabel("arrival rate (req/s, Poisson)")
        ax.set_ylabel("SLO attainment")
        ax.set_ylim(0, 1.05)
        ax.set_title(f"E2 goodput - {model}")
        ax.legend(fontsize=8)
        fig.tight_layout()
        fig.savefig(out / f"e2_goodput_{model}.png", dpi=150)
        plt.close(fig)


def e3_slowdown(rows, out):
    vals = {r["run"].rsplit("_r", 1)[0]: r for r in rows if r.get("experiment") == "e3" and r.get("run")}
    pairs = [(m, vals.get(f"solo_{m}"), vals.get(f"both_{m}")) for m in ("qwen", "nemo")]
    pairs = [(m, s, b) for m, s, b in pairs if s and b]
    if not pairs:
        return
    fig, ax = plt.subplots(figsize=(5, 4))
    names = [m for m, _, _ in pairs]
    slow = [f(b, "median_tpot_ms_mean") / f(s, "median_tpot_ms_mean") for _, s, b in pairs]
    ax.bar(names, slow)
    ax.axhline(1, color="grey", lw=0.8)
    for i, v in enumerate(slow):
        ax.text(i, v, f"{v:.2f}x", ha="center", va="bottom")
    ax.set_ylabel("slowdown (TPOT both / TPOT solo)")
    ax.set_title("E3 interference")
    fig.tight_layout()
    fig.savefig(out / "e3_slowdown.png", dpi=150)
    plt.close(fig)


def e4_thinking(rows, out):
    rs = [r for r in rows if r.get("experiment") == "e4"]
    if not rs:
        return
    rs.sort(key=lambda r: (r["model"], r["setting"], r["thinking"]))
    labels = [f'{r["model"]}\n{r["setting"]}\nthink {r["thinking"]}' for r in rs]
    fig, ax = plt.subplots(figsize=(max(5, len(rs) * 1.1), 4.2))
    ax.bar(labels, [f(r, "p95_e2el_ms_mean") / 1000 for r in rs],
           yerr=[err(r, "p95_e2el_ms") / 1000 for r in rs])
    ax.set_ylabel("P95 end-to-end latency (s)")
    ax.set_title("E4 thinking on vs off")
    fig.tight_layout()
    fig.savefig(out / "e4_thinking.png", dpi=150)
    plt.close(fig)


if __name__ == "__main__":
    root = Path(sys.argv[1] if len(sys.argv) > 1 else "results")
    rows = list(csv.DictReader(open(root / "summary_groups.csv")))
    out = root / "figures"
    out.mkdir(exist_ok=True)
    for fn in (e1_knee, e2_goodput, e3_slowdown, e4_thinking):
        fn(rows, out)
    print(f"figures in {out}")
