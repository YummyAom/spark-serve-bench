#!/usr/bin/env bash
# E4 (latency part): thinking on vs off at a fixed load. Run once per MTP setting:
#   experiments/e4_thinking.sh <qwen|nemo> <label e.g. mtp1>
# Quality on AssetOpsBench / MaintIE / BFCL is measured separately (see README, quality/ is not built yet).
source "$(dirname "$0")/../lib.sh"

which=${1:?usage: e4_thinking.sh <qwen|nemo> <label e.g. mtp1>}
label=${2:?usage: e4_thinking.sh <qwen|nemo> <label e.g. mtp1>}
C=${CONCURRENCY:-4}
PROMPTS=${PROMPTS:-60}
SHAREGPT="$CLIENT_ROOT_IN/data/ShareGPT_V3_unfiltered_cleaned_split.json"

model_vars "$which"; require_up "$URL"
exp="e4_thinking/$which/$label"
write_manifest "$CLIENT_ROOT_HOST/results/$exp"

for r in $(seq 1 "$REPEATS"); do
  for mode in $(printf "off\non\n" | shuf); do
    body=$THINKING_OFF; [[ $mode == on ]] && body=$THINKING_ON
    rc=0
    # Natural output length (no --ignore-eos): thinking changes how long answers get, which is the point.
    run_bench "$exp" "think_${mode}_r${r}" "$which" \
      --dataset-name sharegpt --dataset-path "$SHAREGPT" --num-prompts "$PROMPTS" \
      --max-concurrency "$C" --request-rate inf --extra-body "$body" \
      --metadata experiment=e4 model="$which" setting="$label" thinking="$mode" repeat="$r" || rc=$?
    guard $rc
  done
done
echo "E4 done: $CLIENT_ROOT_HOST/results/$exp"
