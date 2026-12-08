#!/usr/bin/env bash
# E3: interference between the two TP=2 models sharing both GPUs.
# Measures each model alone, then both at the same time with the same per-model load.
#   experiments/e3_interference.sh [label]
source "$(dirname "$0")/../lib.sh"

label=${1:-default}
C=${CONCURRENCY:-8}
PROMPTS=${PROMPTS:-120}
REPEATS=${E3_REPEATS:-5}
exp="e3_interference/$label"

require_up "$QWEN_URL"; require_up "$NEMO_URL"
write_manifest "$CLIENT_ROOT_HOST/results/$exp"

load() {  # load <run_name> <qwen|nemo> <repeat>
  run_bench "$exp" "$1" "$2" \
    --dataset-name random --random-input-len 2048 --random-output-len 256 --ignore-eos \
    --num-prompts "$PROMPTS" --max-concurrency "$C" --request-rate inf \
    --extra-body "$THINKING_OFF" \
    --metadata experiment=e3 run="$1" model="$2" concurrency="$C" repeat="$3"
}

for r in $(seq 1 "$REPEATS"); do
  # Randomise order of the solo runs to spread drift (thermal, cache) across conditions.
  for which in $(printf "qwen\nnemo\n" | shuf); do
    rc=0; load "solo_${which}_r${r}" "$which" "$r" || rc=$?; guard $rc
  done
  # Both at once: the two clients start together.
  rc1=0; rc2=0
  load "both_qwen_r${r}" qwen "$r" & p1=$!
  load "both_nemo_r${r}" nemo "$r" & p2=$!
  wait $p1 || rc1=$?; wait $p2 || rc2=$?
  guard $rc1; guard $rc2
done
echo "E3 done: $CLIENT_ROOT_HOST/results/$exp"
