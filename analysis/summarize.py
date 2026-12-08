#!/usr/bin/env python3
"""Collect vllm-bench result JSONs (+ monitor CSVs) into per-run and per-condition CSV tables.

Standard library only.
  python3 analysis/summarize.py results/            -> results/summary_runs.csv, results/summary_groups.csv
"""
import csv
import json
import math
import re
import statistics as st
import sys
from pathlib import Path

# Two-sided 95% t critical values for small samples (df = n-1)
T95 = {1: 12.706, 2: 4.303, 3: 3.182, 4: 2.776, 5: 2.571, 6: 2.447, 7: 2.365, 8: 2.306, 9: 2.262}

METRICS = [
    "completed", "failed", "duration", "request_throughput", "output_throughput", "request_goodput",
    "mean_ttft_ms", "median_ttft_ms", "p90_ttft_ms", "p95_ttft_ms", "p99_ttft_ms",
    "mean_tpot_ms", "median_tpot_ms", "p90_tpot_ms", "p95_tpot_ms", "p99_tpot_ms",
    "mean_itl_ms", "p95_itl_ms", "p99_itl_ms",
    "mean_e2el_ms", "median_e2el_ms", "p95_e2el_ms", "p99_e2el_ms",
    "total_output_tokens", "total_input",
]
META = ["experiment", "model", "setting", "workload", "stream", "run", "thinking",
        "concurrency", "rate", "burstiness", "users", "think_s", "repeat"]


def monitor_stats(csv_path):
    """Peak memory pressure and counter deltas over the run."""
    out = {}
    if not csv_path.exists():
        return out
    rows = list(csv.DictReader(open(csv_path)))
    if not rows:
        return out

    def col(name):
        return [float(r[name]) for r in rows if r.get(name) not in (None, "", "None")]

    for node in ("node1", "node2"):
        a, s = col(f"{node}_avail_gb"), col(f"{node}_swap_mb")
        if a:
            out[f"{node}_min_avail_gb"] = min(a)
        if s:
            out[f"{node}_swap_growth_mb"] = max(s) - s[0]
    for key in rows[0]:
        if key.endswith(("num_preemptions_total", "spec_decode_num_accepted_tokens_total",
                         "spec_decode_num_draft_tokens_total", "spec_decode_num_drafts_total",
                         "prefix_cache_hits_total", "prefix_cache_queries_total")):
            v = col(key)
            if v:
                out[f"d_{key}"] = v[-1] - v[0]
        if key.endswith(("num_requests_waiting", "kv_cache_usage_perc", "gpu_cache_usage_perc")):
            v = col(key)
            if v:
                out[f"max_{key}"] = max(v)
    # Derived ratios per port
    for key in list(out):
        if key.endswith("spec_decode_num_accepted_tokens_total"):
            port = key[2:].split("_", 1)[0]
            drafts = out.get(f"d_{port}_spec_decode_num_drafts_total")
            if drafts:
                out[f"{port}_acceptance_length"] = 1 + out[key] / drafts
        if key.endswith("prefix_cache_hits_total"):
            port = key[2:].split("_", 1)[0]
            q = out.get(f"d_{port}_prefix_cache_queries_total")
            if q:
                out[f"{port}_prefix_hit_rate"] = out[key] / q
    return out


def load_runs(root):
    runs = []
    for p in sorted(root.rglob("*.json")):
        if p.name.endswith(".invalid.json") or p.name.startswith("summary"):
            continue
        try:
            d = json.load(open(p))
        except Exception:
            continue
        if "request_throughput" not in d:
            continue
        row = {"path": str(p.relative_to(root)), "exp_dir": str(p.parent.relative_to(root))}
        for k in META:
            if k in d:
                row[k] = d[k]
        if "run" in row:  # "solo_qwen_r3" -> "solo_qwen" so repeats group together
            row["run"] = re.sub(r"_r\d+$", "", str(row["run"]))
        for k in METRICS:
            if k in d:
                row[k] = d[k]
        if d.get("median_tpot_ms"):
            row["user_tok_s_median"] = 1000 / d["median_tpot_ms"]
        if d.get("p95_tpot_ms"):
            row["user_tok_s_p5"] = 1000 / d["p95_tpot_ms"]
        if d.get("completed") and d.get("request_goodput") is not None and d.get("request_throughput"):
            row["slo_attainment"] = d["request_goodput"] / d["request_throughput"]
        row.update(monitor_stats(p.parent / (p.stem + ".metrics.csv")))
        runs.append(row)
    return runs


def group_key(r):
    return tuple((k, str(r.get(k, ""))) for k in ["exp_dir"] + META if k != "repeat")


def summarize(runs):
    groups = {}
    for r in runs:
        groups.setdefault(group_key(r), []).append(r)
    out = []
    for key, rs in groups.items():
        row = dict(key)
        row["n_repeats"] = len(rs)
        numeric = sorted({k for r in rs for k, v in r.items() if isinstance(v, (int, float))})
        for k in numeric:
            vals = [r[k] for r in rs if isinstance(r.get(k), (int, float))]
            if not vals:
                continue
            m = st.mean(vals)
            row[f"{k}_mean"] = m
            if len(vals) > 1:
                sd = st.stdev(vals)
                row[f"{k}_ci95"] = T95.get(len(vals) - 1, 1.96) * sd / math.sqrt(len(vals))
        out.append(row)
    return out


def write_csv(path, rows):
    if not rows:
        return
    keys = []
    for r in rows:
        for k in r:
            if k not in keys:
                keys.append(k)
    with open(path, "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=keys)
        w.writeheader()
        w.writerows(rows)
    print(f"wrote {path} ({len(rows)} rows)")


if __name__ == "__main__":
    root = Path(sys.argv[1] if len(sys.argv) > 1 else "results").resolve()
    runs = load_runs(root)
    if not runs:
        sys.exit(f"no result JSON under {root}")
    write_csv(root / "summary_runs.csv", runs)
    write_csv(root / "summary_groups.csv", summarize(runs))
