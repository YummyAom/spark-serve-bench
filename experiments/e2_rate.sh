#!/usr/bin/env bash
# E2: goodput under open-loop Poisson load, comparing server settings (e.g. seqs16 vs the knee).
# Run once per server setting:
#   experiments/e2_rate.sh <qwen|nemo> <label e.g. seqs16>
# Uses ShareGPT (real chat lengths) plus a shared-prefix workload that imitates agent prompts.
source "$(dirname "$0")/../lib.sh"

which=${1:?usage: e2_rate.sh <qwen|nemo> <label>}
label=${2:?usage: e2_rate.sh <qwen|nemo> <label>}
RATES=${RATES:-"0.5 1 1.5 2 3"}
BURSTINESS=${BURSTINESS:-"1 0.5"}
PROMPTS=${PROMPTS:-300}
SHAREGPT="$CLIENT_ROOT_IN/data/ShareGPT_V3_unfiltered_cleaned_split.json"

model_vars "$which"; require_up "$URL"
[[ -f "$CLIENT_ROOT_HOST/data/ShareGPT_V3_unfiltered_cleaned_split.json" ]] || { echo "run ./setup.sh first (ShareGPT missing)"; exit 1; }
exp="e2_rate/$which/$label"
write_manifest "$CLIENT_ROOT_HOST/results/$exp"

for rate in $RATES; do
  for b in $BURSTINESS; do
    for r in $(seq 1 "$REPEATS"); do
      rc=0
      run_bench "$exp" "chat_rate${rate}_b${b}_r${r}" "$which" \
        --dataset-name sharegpt --dataset-path "$SHAREGPT" --num-prompts "$PROMPTS" \
        --request-rate "$rate" --burstiness "$b" --extra-body "$THINKING_OFF" \
        --metadata experiment=e2 workload=chat model="$which" setting="$label" rate="$rate" burstiness="$b" repeat="$r" || rc=$?
      guard $rc
    done
  done
  for r in $(seq 1 "$REPEATS"); do
    rc=0
    run_bench "$exp" "agent_rate${rate}_r${r}" "$which" \
      --dataset-name prefix_repetition --prefix-repetition-prefix-len 3000 \
      --prefix-repetition-suffix-len 400 --prefix-repetition-num-prefixes 4 \
      --prefix-repetition-output-len 300 --num-prompts "$PROMPTS" \
      --request-rate "$rate" --extra-body "$THINKING_OFF" \
      --metadata experiment=e2 workload=agent_prefix model="$which" setting="$label" rate="$rate" repeat="$r" || rc=$?
    guard $rc
  done
done
echo "E2 done: $CLIENT_ROOT_HOST/results/$exp"
