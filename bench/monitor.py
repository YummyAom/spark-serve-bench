#!/usr/bin/env python3
"""Sample vLLM /metrics and node memory every few seconds; trip a stop file when memory is unsafe.

Standard library only, so it runs on the host without extra packages.

Usage:
  monitor.py --out run.csv --stop-file run.stop --urls http://10.20.0.11:8001,http://10.20.0.11:8000 \
             --node2 10.20.0.12 --min-avail-gb 8 --swap-growth-mb 256
"""
import argparse
import csv
import re
import signal
import subprocess
import sys
import time
import urllib.request

# Prometheus series we keep (prefix match; names differ slightly between vLLM versions)
WANTED = (
    "vllm:num_requests_running",
    "vllm:num_requests_waiting",
    "vllm:kv_cache_usage_perc",
    "vllm:gpu_cache_usage_perc",
    "vllm:num_preemptions_total",
    "vllm:prefix_cache_hits_total",
    "vllm:prefix_cache_queries_total",
    "vllm:generation_tokens_total",
    "vllm:prompt_tokens_total",
    "vllm:spec_decode_num_drafts_total",
    "vllm:spec_decode_num_draft_tokens_total",
    "vllm:spec_decode_num_accepted_tokens_total",
)
LINE = re.compile(r"^([a-zA-Z_:][a-zA-Z0-9_:]*)(\{[^}]*\})?\s+([-+0-9.eE]+|NaN)$")

running = True


def stop(*_):
    global running
    running = False


def scrape(url):
    """Sum each wanted metric across label sets (e.g. per-position spec-decode counters)."""
    out = {}
    try:
        with urllib.request.urlopen(url.rstrip("/") + "/metrics", timeout=3) as r:
            text = r.read().decode()
    except Exception:
        return None
    for line in text.splitlines():
        m = LINE.match(line)
        if not m:
            continue
        name, _, value = m.groups()
        if name.startswith(WANTED) and "_per_pos" not in name and not name.endswith("_created"):
            try:
                out[name] = out.get(name, 0.0) + float(value)
            except ValueError:
                pass
    return out


def meminfo(host=None):
    """Return (MemAvailable GiB, SwapUsed MiB) for the local node or a host over SSH."""
    try:
        if host:
            text = subprocess.run(
                ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=3", host, "cat /proc/meminfo"],
                capture_output=True, text=True, timeout=6,
            ).stdout
        else:
            text = open("/proc/meminfo").read()
        kv = {l.split(":")[0]: int(l.split()[1]) for l in text.splitlines() if l.split()[1:2]}
        avail_gb = kv["MemAvailable"] / 1024 / 1024
        swap_mb = (kv["SwapTotal"] - kv["SwapFree"]) / 1024
        return avail_gb, swap_mb
    except Exception:
        return None, None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True)
    ap.add_argument("--stop-file", required=True)
    ap.add_argument("--urls", required=True, help="comma-separated vLLM base URLs")
    ap.add_argument("--node2", default="")
    ap.add_argument("--interval", type=float, default=5.0)
    ap.add_argument("--min-avail-gb", type=float, default=8.0)
    ap.add_argument("--swap-growth-mb", type=float, default=256.0)
    a = ap.parse_args()

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    urls = [u for u in a.urls.split(",") if u]

    base_swap = {}
    header_written = False
    with open(a.out, "w", newline="") as f:
        w = None
        while running:
            row = {"ts": round(time.time(), 1)}
            for label, host in (("node1", None), ("node2", a.node2 or None)):
                if label == "node2" and not host:
                    continue
                avail, swap = meminfo(host)
                row[f"{label}_avail_gb"] = None if avail is None else round(avail, 2)
                row[f"{label}_swap_mb"] = None if swap is None else round(swap, 1)
                if swap is not None:
                    base_swap.setdefault(label, swap)
                reason = None
                if avail is not None and avail < a.min_avail_gb:
                    reason = f"{label} available memory {avail:.1f} GiB < {a.min_avail_gb} GiB"
                elif swap is not None and swap - base_swap[label] > a.swap_growth_mb:
                    reason = f"{label} swap grew {swap - base_swap[label]:.0f} MiB"
                if reason:
                    with open(a.stop_file, "w") as sf:
                        sf.write(reason + "\n")
                    print(f"[monitor] STOP: {reason}", file=sys.stderr)
            for i, url in enumerate(urls):
                m = scrape(url) or {}
                port = url.rsplit(":", 1)[-1].strip("/")
                for k in WANTED:
                    row[f"p{port}_{k.split(':', 1)[1]}"] = m.get(k)
            if not header_written:
                w = csv.DictWriter(f, fieldnames=list(row.keys()), extrasaction="ignore")
                w.writeheader()
                header_written = True
            w.writerow(row)
            f.flush()
            for _ in range(int(a.interval * 10)):
                if not running:
                    break
                time.sleep(0.1)


if __name__ == "__main__":
    main()
