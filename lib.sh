# Shared helpers for llm-bench experiments. Source this file; do not run it directly.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=config.env
source "$REPO_DIR/config.env"

# Resolve url/model/tokenizer for a short model name: qwen | nemo
model_vars() {
  case "$1" in
    qwen) URL=$QWEN_URL; MODEL=$QWEN_MODEL; TOK=$QWEN_TOKENIZER ;;
    nemo) URL=$NEMO_URL; MODEL=$NEMO_MODEL; TOK=$NEMO_TOKENIZER ;;
    *) echo "unknown model '$1' (use qwen or nemo)" >&2; exit 1 ;;
  esac
}

# Fail early if an endpoint is not serving.
require_up() {
  local url=$1
  curl -sf -m 5 "$url/v1/models" >/dev/null || { echo "endpoint $url is not ready" >&2; exit 1; }
}

# Save the serving configuration that produced a set of results.
write_manifest() {
  local dir=$1
  mkdir -p "$dir"
  {
    echo "date: $(date -Iseconds)"
    echo "git_commit: $(git -C "$REPO_DIR" rev-parse --short HEAD 2>/dev/null || echo none)"
    echo "client_container: $CLIENT_CONTAINER"
    echo "image: $(docker inspect -f '{{.Image}}' "$CLIENT_CONTAINER" 2>/dev/null || echo unknown)"
    echo "vllm_version: $(docker exec "$CLIENT_CONTAINER" python3 -c 'import vllm; print(vllm.__version__)' 2>/dev/null || echo unknown)"
    echo "driver: $(nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -1)"
    echo "swappiness_node1: $(cat /proc/sys/vm/swappiness)"
    echo "swappiness_node2: $(ssh -o BatchMode=yes "$NODE2_HOST" cat /proc/sys/vm/swappiness 2>/dev/null || echo unknown)"
    echo "serve_commands:"
    for c in vllm_nemotron vllm_qwen; do
      echo "  $c: $(docker exec "$c" sh -c 'tr "\0" " " < /proc/$(pgrep -f "vllm serve" | head -1)/cmdline' 2>/dev/null || echo not-running)"
    done
  } > "$dir/manifest.yaml"
}

# Run one `vllm bench serve` with the memory monitor alongside.
# Usage: run_bench <exp_dir> <run_name> <qwen|nemo> [extra vllm-bench args...]
# Returns 0 on success, 3 if the safety guard stopped the run.
run_bench() {
  local exp=$1 name=$2 which=$3; shift 3
  model_vars "$which"
  local out_host="$CLIENT_ROOT_HOST/results/$exp"
  local out_in="$CLIENT_ROOT_IN/results/$exp"
  mkdir -p "$out_host"
  if [[ -f "$out_host/$name.json" ]]; then
    echo "skip $exp/$name (result exists)"; return 0
  fi
  local stop="$out_host/$name.stop"; rm -f "$stop"

  python3 "$REPO_DIR/bench/monitor.py" --out "$out_host/$name.metrics.csv" --stop-file "$stop" \
    --urls "$QWEN_URL,$NEMO_URL" --node2 "$NODE2_HOST" \
    --min-avail-gb "$MIN_AVAIL_GB" --swap-growth-mb "$SWAP_GROWTH_MB" &
  local mon=$!

  echo ">>> $exp/$name  ($which)"
  docker exec -e HF_HUB_OFFLINE=1 "$CLIENT_CONTAINER" vllm bench serve \
    --backend openai-chat --endpoint /v1/chat/completions \
    --base-url "$URL" --model "$MODEL" --tokenizer "$TOK" \
    --seed "$SEED" --num-warmups "$WARMUPS" \
    --percentile-metrics ttft,tpot,itl,e2el --metric-percentiles 50,90,95,99 \
    --goodput "ttft:$SLO_TTFT_MS" "tpot:$SLO_TPOT_MS" \
    --save-result --save-detailed --result-dir "$out_in" --result-filename "$name.json" \
    --label "$name" --disable-tqdm \
    "$@" > "$out_host/$name.log" 2>&1 &
  local job=$!

  local rc=0
  while kill -0 "$job" 2>/dev/null; do
    if [[ -f "$stop" ]]; then
      echo "!!! safety stop: $(cat "$stop")"
      docker exec "$CLIENT_CONTAINER" pkill -f "vllm bench serve" || true
      rc=3; break
    fi
    sleep 2
  done
  wait "$job" || { [[ $rc -eq 0 ]] && rc=$?; }
  kill "$mon" 2>/dev/null || true; wait "$mon" 2>/dev/null || true

  if [[ $rc -eq 3 ]]; then
    mv -f "$out_host/$name.json" "$out_host/$name.invalid.json" 2>/dev/null || true
  elif [[ $rc -ne 0 ]]; then
    echo "!!! $exp/$name failed (exit $rc), see $out_host/$name.log"
  fi
  return $rc
}

# Abort the whole experiment when the guard tripped.
guard() { local rc=$1; [[ $rc -eq 3 ]] && { echo "Experiment stopped by the safety guard."; exit 3; }; return 0; }
