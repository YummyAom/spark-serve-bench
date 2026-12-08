#!/usr/bin/env bash
# E1, fully automated: for each max-num-seqs value, restart the model, wait until it serves,
# run the concurrency sweep, then move on. Restores the normal configuration at the end.
#   experiments/e1_auto.sh qwen              # SEQS_LIST="4 8 12 16"
#   experiments/e1_auto.sh nemo              # restarts Nemotron (the main system): run off-hours
#   SEQS_LIST="8 12" experiments/e1_auto.sh qwen
# Run inside tmux. The other model must stay up: it hosts the benchmark client during the sweep.
source "$(dirname "$0")/../lib.sh"

which=${1:-qwen}
SEQS_LIST=${SEQS_LIST:-"4 8 12 16"}
case "$which" in
  qwen) export CLIENT_CONTAINER=vllm_nemotron; URL=$QWEN_URL; TIMEOUT=$READY_TIMEOUT_S ;;
  nemo) export CLIENT_CONTAINER=vllm_qwen;     URL=$NEMO_URL; TIMEOUT=$NEMO_READY_TIMEOUT_S ;;
  *) echo "usage: e1_auto.sh <qwen|nemo>"; exit 1 ;;
esac

docker ps --format '{{.Names}}' | grep -qx "$CLIENT_CONTAINER" \
  || { echo "client container $CLIENT_CONTAINER is not running"; exit 1; }
[[ -x "$SPARK_VLLM_DIR/launch-cluster.sh" ]] || { echo "launch-cluster.sh not found in $SPARK_VLLM_DIR"; exit 1; }
if [[ $which == nemo ]]; then
  [[ -f "$NEMO_LAUNCH_SCRIPT" ]] || { echo "Nemotron launch script not found: $NEMO_LAUNCH_SCRIPT"; exit 1; }
  grep -qE -- '--max-num-seqs [0-9]+' "$NEMO_LAUNCH_SCRIPT" \
    || { echo "$NEMO_LAUNCH_SCRIPT has no '--max-num-seqs N' to replace"; exit 1; }
fi

drop_caches() {
  # Try the exact command, so a sudoers rule limited to drop_caches is enough.
  sync
  sudo -n sh -c 'echo 3 > /proc/sys/vm/drop_caches' 2>/dev/null \
    || echo "warning: drop_caches on node 1 needs a password, skipped (see README)"
  ssh -o BatchMode=yes "$NODE2_HOST" "sync; sudo -n sh -c 'echo 3 > /proc/sys/vm/drop_caches'" 2>/dev/null \
    || echo "warning: drop_caches on node 2 needs a password, skipped (see README)"
}

wait_ready() {
  local waited=0
  until curl -sf -m 5 "$URL/v1/models" >/dev/null; do
    sleep 15; waited=$((waited + 15))
    (( waited >= TIMEOUT )) && { echo "$which did not come up within ${TIMEOUT}s"; return 1; }
  done
  echo "$which ready after ${waited}s"
  sleep 30  # let memory settle after CUDA graph capture
}

launch_qwen() {  # launch_qwen <max-num-seqs>
  # shellcheck disable=SC2086  # word splitting of the argument string is intended
  (cd "$SPARK_VLLM_DIR" && ./launch-cluster.sh -d --name vllm_qwen --master-port 29600 \
      -e HF_HUB_OFFLINE=1 exec vllm serve ${QWEN_SERVE_ARGS//\{SEQS\}/$1})
}

launch_nemo() {  # launch_nemo <max-num-seqs|orig>
  local script=$NEMO_LAUNCH_SCRIPT
  if [[ $1 != orig ]]; then
    mkdir -p "$CLIENT_ROOT_HOST/tmp"
    script="$CLIENT_ROOT_HOST/tmp/nemotron_seqs$1.sh"
    sed -E "s/--max-num-seqs [0-9]+/--max-num-seqs $1/" "$NEMO_LAUNCH_SCRIPT" > "$script"
    chmod +x "$script"
  fi
  (cd "$SPARK_VLLM_DIR" && ./launch-cluster.sh -d --name vllm_nemotron -e HF_HUB_OFFLINE=1 \
      --launch-script "$script")
}

restart() {  # restart <max-num-seqs|orig>
  local name=vllm_qwen; [[ $which == nemo ]] && name=vllm_nemotron
  echo "=== restarting $which with max-num-seqs=$1 ($(date '+%H:%M'))"
  (cd "$SPARK_VLLM_DIR" && ./launch-cluster.sh --name "$name" stop) || true
  sleep 10
  drop_caches
  if [[ $which == qwen ]]; then launch_qwen "$1"; else launch_nemo "$1"; fi
  wait_ready
}

for seqs in $SEQS_LIST; do
  restart "$seqs" || { echo "stopping the sweep"; break; }
  rc=0
  "$REPO_DIR/experiments/e1_knee.sh" "$which" "seqs$seqs" || rc=$?
  if [[ $rc -eq 3 ]]; then echo "safety guard tripped at seqs$seqs, stopping the sweep"; break; fi
done

if [[ $which == qwen ]]; then
  echo "=== restoring Qwen to max-num-seqs $QWEN_DEFAULT_SEQS"
  restart "$QWEN_DEFAULT_SEQS" || echo "WARNING: Qwen failed to restart, check it by hand"
else
  echo "=== restoring Nemotron from $NEMO_LAUNCH_SCRIPT"
  restart orig || echo "WARNING: Nemotron failed to restart, check it by hand"
fi
echo "E1 sweep finished: $CLIENT_ROOT_HOST/results/e1_knee/$which"
