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
  qwen) export CLIENT_CONTAINER=vllm_nemotron ;;
  nemo) export CLIENT_CONTAINER=vllm_qwen ;;
  *) echo "usage: e1_auto.sh <qwen|nemo>"; exit 1 ;;
esac
docker ps --format '{{.Names}}' | grep -qx "$CLIENT_CONTAINER" \
  || { echo "client container $CLIENT_CONTAINER is not running"; exit 1; }

restart="$REPO_DIR/experiments/restart_model.sh"
for seqs in $SEQS_LIST; do
  "$restart" "$which" "$seqs" || { echo "stopping the sweep"; break; }
  rc=0
  "$REPO_DIR/experiments/e1_knee.sh" "$which" "seqs$seqs" || rc=$?
  if [[ $rc -eq 3 ]]; then echo "safety guard tripped at seqs$seqs, stopping the sweep"; break; fi
done

echo "=== restoring $which to its normal configuration"
"$restart" "$which" orig || echo "WARNING: $which failed to restart, check it by hand"
echo "E1 sweep finished: $CLIENT_ROOT_HOST/results/e1_knee/$which"
