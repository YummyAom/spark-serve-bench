#!/usr/bin/env bash
# Restart one model with a given max-num-seqs and wait until it serves.
#   experiments/restart_model.sh qwen 8        # Qwen with QWEN_SERVE_ARGS, --max-num-seqs 8
#   experiments/restart_model.sh nemo 12       # Nemotron from a copy of examples/nemotron.sh
#   experiments/restart_model.sh nemo orig     # Nemotron from examples/nemotron.sh unchanged
# Exit code 0 when the endpoint answers, 1 on timeout.
source "$(dirname "$0")/../lib.sh"

which=${1:?usage: restart_model.sh <qwen|nemo> <max-num-seqs|orig>}
seqs=${2:?usage: restart_model.sh <qwen|nemo> <max-num-seqs|orig>}
case "$which" in
  qwen) name=vllm_qwen;     URL=$QWEN_URL; TIMEOUT=$READY_TIMEOUT_S
        [[ $seqs == orig ]] && seqs=$QWEN_DEFAULT_SEQS ;;
  nemo) name=vllm_nemotron; URL=$NEMO_URL; TIMEOUT=$NEMO_READY_TIMEOUT_S
        [[ -f "$NEMO_LAUNCH_SCRIPT" ]] || { echo "not found: $NEMO_LAUNCH_SCRIPT"; exit 1; }
        if [[ $seqs != orig ]] && ! grep -qE -- '--max-num-seqs [0-9]+' "$NEMO_LAUNCH_SCRIPT"; then
          echo "$NEMO_LAUNCH_SCRIPT has no '--max-num-seqs N' to replace"; exit 1
        fi ;;
  *) echo "usage: restart_model.sh <qwen|nemo> <max-num-seqs|orig>"; exit 1 ;;
esac
[[ -x "$SPARK_VLLM_DIR/launch-cluster.sh" ]] || { echo "launch-cluster.sh not found in $SPARK_VLLM_DIR"; exit 1; }

echo "=== restarting $which with max-num-seqs=$seqs ($(date '+%H:%M'))"
(cd "$SPARK_VLLM_DIR" && ./launch-cluster.sh --name "$name" stop) || true
sleep 10

# drop_caches: try the exact command, so a sudoers rule limited to it is enough
sync
sudo -n sh -c 'echo 3 > /proc/sys/vm/drop_caches' 2>/dev/null \
  || echo "warning: drop_caches on node 1 needs a password, skipped (see README)"
ssh -o BatchMode=yes "$NODE2_HOST" "sync; sudo -n sh -c 'echo 3 > /proc/sys/vm/drop_caches'" 2>/dev/null \
  || echo "warning: drop_caches on node 2 needs a password, skipped (see README)"

if [[ $which == qwen ]]; then
  # shellcheck disable=SC2086  # word splitting of the argument string is intended
  (cd "$SPARK_VLLM_DIR" && ./launch-cluster.sh -d --name vllm_qwen --master-port 29600 \
      -e HF_HUB_OFFLINE=1 exec vllm serve ${QWEN_SERVE_ARGS//\{SEQS\}/$seqs})
else
  script=$NEMO_LAUNCH_SCRIPT
  if [[ $seqs != orig ]]; then
    mkdir -p "$CLIENT_ROOT_HOST/tmp"
    script="$CLIENT_ROOT_HOST/tmp/nemotron_seqs$seqs.sh"
    sed -E "s/--max-num-seqs [0-9]+/--max-num-seqs $seqs/" "$NEMO_LAUNCH_SCRIPT" > "$script"
    chmod +x "$script"
  fi
  (cd "$SPARK_VLLM_DIR" && ./launch-cluster.sh -d --name vllm_nemotron -e HF_HUB_OFFLINE=1 \
      --launch-script "$script")
fi

waited=0
until curl -sf -m 5 "$URL/v1/models" >/dev/null; do
  sleep 15; waited=$((waited + 15))
  (( waited >= TIMEOUT )) && { echo "$which did not come up within ${TIMEOUT}s"; exit 1; }
done
echo "$which ready after ${waited}s"
sleep 30  # let memory settle after CUDA graph capture
