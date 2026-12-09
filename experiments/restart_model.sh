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

# Memory state of both nodes: "<available GiB> <swap used MiB>"
mem_state() {  # mem_state [host]
  local cmd="awk '/MemAvailable/{a=\$2} /SwapTotal/{t=\$2} /SwapFree/{f=\$2} END{printf \"%.1f %.0f\", a/1048576, (t-f)/1024}' /proc/meminfo"
  if [[ -n ${1:-} ]]; then ssh -o BatchMode=yes -o ConnectTimeout=3 "$1" "$cmd" 2>/dev/null || echo "nan nan"
  else bash -c "$cmd"; fi
}
read -r a1_0 s1_0 <<< "$(mem_state)"
read -r a2_0 s2_0 <<< "$(mem_state "$NODE2_HOST")"
min_a1=$a1_0; min_a2=$a2_0; max_s1=$s1_0; max_s2=$s2_0
track() {  # update minima/maxima during the restart
  local a1 s1 a2 s2
  read -r a1 s1 <<< "$(mem_state)"; read -r a2 s2 <<< "$(mem_state "$NODE2_HOST")"
  min_a1=$(awk -v x="$min_a1" -v y="$a1" 'BEGIN{print (y<x)?y:x}'); max_s1=$(awk -v x="$max_s1" -v y="$s1" 'BEGIN{print (y>x)?y:x}')
  min_a2=$(awk -v x="$min_a2" -v y="$a2" 'BEGIN{print (y<x)?y:x}'); max_s2=$(awk -v x="$max_s2" -v y="$s2" 'BEGIN{print (y>x)?y:x}')
}

echo "=== restarting $which with max-num-seqs=$seqs ($(date '+%H:%M'))  node1 avail ${a1_0}G swap ${s1_0}M | node2 avail ${a2_0}G swap ${s2_0}M"
(cd "$SPARK_VLLM_DIR" && ./launch-cluster.sh --name "$name" stop) || true
sleep 10

# Flush page cache on both nodes (needs ops/install.sh for passwordless sudo)
sudo -n /usr/local/sbin/drop-caches 2>/dev/null \
  || echo "warning: drop-caches on node 1 needs a password, skipped (run: sudo ops/install.sh)"
ssh -o BatchMode=yes "$NODE2_HOST" "sudo -n /usr/local/sbin/drop-caches" 2>/dev/null \
  || echo "warning: drop-caches on node 2 needs a password, skipped (run ops/install.sh there)"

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

waited=0; ready=1
until curl -sf -m 5 "$URL/v1/models" >/dev/null; do
  sleep 15; waited=$((waited + 15)); track
  (( waited >= TIMEOUT )) && { echo "$which did not come up within ${TIMEOUT}s"; ready=0; break; }
done
if (( ready )); then
  echo "$which ready after ${waited}s"
  sleep 30; track  # let memory settle after CUDA graph capture
fi

# Record what the restart did to memory, and refuse to continue a sweep if it pushed data to swap.
g1=$(awk -v a="$max_s1" -v b="$s1_0" 'BEGIN{printf "%.0f", a-b}')
g2=$(awk -v a="$max_s2" -v b="$s2_0" 'BEGIN{printf "%.0f", a-b}')
log="$CLIENT_ROOT_HOST/results/restart_log.csv"
mkdir -p "$(dirname "$log")"
[[ -f $log ]] || echo "time,model,max_num_seqs,ready,wait_s,node1_min_avail_gb,node1_swap_growth_mb,node2_min_avail_gb,node2_swap_growth_mb" > "$log"
echo "$(date -Iseconds),$which,$seqs,$ready,$waited,$min_a1,$g1,$min_a2,$g2" >> "$log"
echo "restart memory: node1 min avail ${min_a1}G swap +${g1}M | node2 min avail ${min_a2}G swap +${g2}M"

(( ready )) || exit 1
if (( g1 > RESTART_SWAP_GROWTH_MB || g2 > RESTART_SWAP_GROWTH_MB )); then
  echo "!!! restart pushed more than ${RESTART_SWAP_GROWTH_MB} MiB to swap; stop and reclaim it (swapoff -a && swapon -a) before continuing"
  exit 4
fi
