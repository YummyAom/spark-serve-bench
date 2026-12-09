# llm-bench

Benchmark harness for the self-hosted vLLM cluster (2× MSI EdgeXpert / GB10, TP=2) that serves
Nemotron-3.5-Super-VL and Qwen3.8 behind LiteLLM. It runs the serving-performance experiments
(E1–E5) of the research plan and writes results that can go straight into the report.

All experiments send real load to the models. **Run them only when nobody is using the system**,
because Nemotron and Qwen share both GPUs and every run slows the other model down.

## Layout

| Path | What it does |
|---|---|
| `config.env` | Endpoints, SLO, safety thresholds, defaults. Edit this file only. |
| `lib.sh` | `run_bench` wrapper: runs `vllm bench serve` in the client container with the memory monitor alongside, and stops the run if memory gets unsafe. |
| `bench/monitor.py` | Samples vLLM `/metrics` and memory/swap on both nodes every 5 s; writes a CSV next to each result. |
| `experiments/e1_knee.sh` | E1: concurrency sweep for the `max-num-seqs` setting currently running. |
| `experiments/e2_rate.sh` | E2: Poisson rate sweep (chat via ShareGPT, agent via shared-prefix prompts), goodput against the SLO. |
| `experiments/e3_interference.sh` | E3: each model alone vs both at once. |
| `experiments/e4_thinking.sh` | E4 latency part: thinking on vs off. |
| `experiments/e5_capacity.sh` | E5: N users converted to request rate with Little's law, chat + agent at the same time. |
| `analysis/summarize.py` | Collects all result JSONs into `summary_runs.csv` and `summary_groups.csv` (mean ± 95% CI over repeats). |
| `analysis/plot.py` | Figures for the report (knee, goodput, slowdown, thinking). |

## Setup (on node 1)

```bash
git clone <this repo> ~/llm-bench && cd ~/llm-bench
chmod +x setup.sh experiments/*.sh
./setup.sh          # creates folders, downloads ShareGPT, checks endpoints, container mount and SSH to node 2
```

Requirements: passwordless SSH from node 1 to node 2 (already used by launch-cluster.sh), the client
container (`vllm_qwen` by default) running with `~/.cache/vllm` mounted. Results are stored in
`~/.cache/vllm/llm-bench/results` and linked as `./results`.

## Running the experiments

Restarting a model with new settings is done by hand with `launch-cluster.sh` (with `-d`), then
`drop_caches` on both nodes, then wait until the endpoint answers. Each script measures whatever
configuration is running and tags the results with the label you give it.

```bash
# E1 - repeat for each setting: restart Qwen with --max-num-seqs 4, 8, 12, 16
experiments/e1_knee.sh qwen seqs8

# E2 - compare the high setting with the knee found in E1
experiments/e2_rate.sh qwen seqs16
experiments/e2_rate.sh qwen seqs8

# E3 - both models must be up
experiments/e3_interference.sh baseline

# E4 - repeat for each MTP setting (restart needed)
experiments/e4_thinking.sh qwen mtp1

# E5 - final configuration
USERS="50 100 150" THINK_S=60 experiments/e5_capacity.sh final
```

### E1 without manual restarts

`experiments/e1_auto.sh <qwen|nemo>` restarts the model with each `max-num-seqs` value, waits until
it serves, runs the sweep, and restores the normal configuration at the end. The benchmark client
runs in the other model's container, so that model must stay up.

- **qwen**: launch arguments come from `QWEN_SERVE_ARGS` in `config.env`; restores `QWEN_DEFAULT_SEQS`.
- **nemo**: writes a copy of `examples/nemotron.sh` with `--max-num-seqs` replaced, and relaunches the
  original file at the end. Nemotron is the main system and each restart takes 8–10 minutes, so run
  it on a separate night.

```bash
tmux new -s bench
experiments/e1_auto.sh qwen
SEQS_LIST="4 8 12 16" experiments/e1_auto.sh nemo
```

### Recommended plan (3 nights)

| Night | Command | Restarts |
|---|---|---|
| 1 | `experiments/e1_auto.sh qwen; experiments/e3_interference.sh baseline` | Qwen ×5 |
| 2 | `experiments/e1_auto.sh nemo` | Nemotron ×5 (main system) |
| 3 | `KNEE=<from E1> experiments/night3.sh` (E2 high vs knee, E4 latency, E5) | Qwen ×2 |

`experiments/restart_model.sh <qwen|nemo> <max-num-seqs|orig>` restarts one model and waits until
it serves; the automated scripts use it, and it can be run on its own.

### Node setup for unattended runs (`ops/`, once per node)

Restarting a model is the riskiest moment for memory: loading weights through the page cache and
capturing CUDA graphs can briefly take 20–30 GB, and a new container starts with swap allowed.
`ops/install.sh` fixes both:

- `/usr/local/sbin/drop-caches` plus a sudoers rule, so the scripts can flush the page cache before
  each load without a password.
- `docker-noswap.service`, which sets `memory.swap.max=0` on every `vllm*`, `litellm*` and
  `open-webui*` container as soon as it starts.

```bash
# node 1
sudo ~/spark-serve-bench/ops/install.sh
# node 2 has no internet: copy the folder over first
scp -r ~/spark-serve-bench/ops 10.20.0.12:/tmp/ops && ssh -t 10.20.0.12 sudo /tmp/ops/install.sh
```

`restart_model.sh` also records memory during every restart in `results/restart_log.csv` (lowest
available memory and swap growth on both nodes) and exits with code 4 when swap grows by more than
`RESTART_SWAP_GROWTH_MB` (default 1024). The automated sweeps stop at that point instead of piling
more data into swap; reclaim it with `sudo swapoff -a && sudo swapon -a` before continuing.

Useful overrides (environment variables): `REPEATS`, `CONCURRENCY`, `RATES`, `BURSTINESS`,
`PROMPTS`, `INPUT_LEN`, `OUTPUT_LEN`, `DURATION_S`. A run whose result file already exists is
skipped, so an interrupted experiment can be restarted with the same command.

## Safety guard

`monitor.py` writes a `.stop` file when either node falls below `MIN_AVAIL_GB` (default 8 GiB) of
available memory or swap grows by more than `SWAP_GROWTH_MB` (default 256 MiB). `run_bench` then kills
the benchmark, renames the result to `*.invalid.json` and the experiment exits with code 3.
Invalid runs are excluded from the summary.

## Analysis

```bash
python3 analysis/summarize.py results/
python3 -m venv .venv && .venv/bin/pip install matplotlib
.venv/bin/python analysis/plot.py results/     # figures in results/figures/
```

`summary_groups.csv` has one row per condition with `<metric>_mean` and `<metric>_ci95`
(t-distribution over repeats), plus per-user speed (`1000 / TPOT`), SLO attainment
(`goodput / throughput`), minimum available memory, swap growth, preemptions, MTP acceptance
length and prefix-cache hit rate taken from the monitor CSV.

## Metric definitions (as computed by `vllm bench serve`)

- **TTFT**: request sent to first token received (queue + prefill + network).
- **TPOT**: `(E2E - TTFT) / (output_tokens - 1)`. Per-user speed = `1000 / TPOT` tok/s.
- **ITL**: gap between streamed chunks. With MTP one chunk can carry several tokens, so report TPOT first.
- **Goodput**: requests per second meeting every SLO in `config.env` (`--goodput`).
- **Thinking** is switched per request with `chat_template_kwargs.enable_thinking` sent in the request
  body (`--extra-body`). `--chat-template-kwargs` only affects prompts rendered on the client side.

## Not built yet

- Quality experiments (E4 quality part): AssetOpsBench, MaintIE and BFCL scoring, Thai subset.
- Closed-loop multi-turn sessions with think time (E5 uses open-loop rates from Little's law).
- Running through LiteLLM instead of directly against vLLM (gateway overhead test).
# spark-serve-bench
