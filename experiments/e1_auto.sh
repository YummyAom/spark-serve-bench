#!/usr/bin/env bash
# E1, fully automated: for each max-num-seqs value, restart Qwen, wait until it serves,
# run the concurrency sweep, then move on. Restores QWEN_DEFAULT_SEQS at the end.
#   experiments/e1_auto.sh                 # SEQS_LIST="4 8 12 16"
#   SEQS_LIST="8 12" experiments/e1_auto.sh
# Run inside tmux. Nemotron must stay up: it hosts the benchmark client while Qwen restarts.
source "$(dirname "$0")/../lib.sh"

SEQS_LIST=${SEQS_LIST:-"4 8 12 16"}
export CLIENT_CONTAINER=$AUTO_CLIENT_CONTAINER

docker ps --format '{{.Names}}' | grep -qx "$CLIENT_CONTAINER" \
  || { echo "client container $CLIENT_CONTAINER is not running"; exit 1; }
[[ -x "$SPARK_VLLM_DIR/launch-cluster.sh" ]] || { echo "launch-cluster.sh not found in $SPARK_VLLM_DIR"; exit 1; }

drop_caches() {
  # Try the exact command, so a sudoers rule limited to drop_caches is enough.
  sync
  sudo -n sh -c 'echo 3 > /proc/sys/vm/drop_caches' 2>/dev/null \
    || echo "warning: drop_caches on node 1 needs a password, skipped (see README)"
  ssh -o BatchMode=yes "$NODE2_HOST" "sync; sudo -n sh -c 'echo 3 > /proc/sys/vm/drop_caches'" 2>/dev/null \
    || echo "warning: drop_caches on node 2 needs a password, skipped (see README)"
}

restart_qwen() {  # restart_qwen <max-num-seqs>
  local seqs=$1
  echo "=== restarting Qwen with --max-num-seqs $seqs ($(date '+%H:%M'))"
  (cd "$SPARK_VLLM_DIR" && ./launch-cluster.sh --name vllm_qwen stop) || true
  sleep 10
  drop_caches
  # shellcheck disable=SC2086  # word splitting of the argument string is intended
  (cd "$SPARK_VLLM_DIR" && ./launch-cluster.sh -d --name vllm_qwen --master-port 29600 \
      -e HF_HUB_OFFLINE=1 exec vllm serve ${QWEN_SERVE_ARGS//\{SEQS\}/$seqs})
  local waited=0
  until curl -sf -m 5 "$QWEN_URL/v1/models" >/dev/null; do
    sleep 15; waited=$((waited + 15))
    if (( waited >= READY_TIMEOUT_S )); then
      echo "Qwen did not come up within ${READY_TIMEOUT_S}s with --max-num-seqs $seqs"; return 1
    fi
  done
  echo "Qwen ready after ${waited}s"
  sleep 30  # let memory settle after CUDA graph capture
}

for seqs in $SEQS_LIST; do
  restart_qwen "$seqs" || { echo "stopping the sweep"; break; }
  rc=0
  "$REPO_DIR/experiments/e1_knee.sh" qwen "seqs$seqs" || rc=$?
  if [[ $rc -eq 3 ]]; then echo "safety guard tripped at seqs$seqs, stopping the sweep"; break; fi
done

echo "=== restoring Qwen to --max-num-seqs $QWEN_DEFAULT_SEQS"
restart_qwen "$QWEN_DEFAULT_SEQS" || echo "WARNING: Qwen failed to restart, check it by hand"
echo "E1 sweep finished: $CLIENT_ROOT_HOST/results/e1_knee/qwen"
