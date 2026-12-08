#!/usr/bin/env bash
# E1: find the knee point of max-num-seqs.
# Run once per server setting: restart the model with --max-num-seqs N, then run
#   experiments/e1_knee.sh <qwen|nemo> seqs<N>
# The script sweeps client concurrency for the setting that is currently running.
source "$(dirname "$0")/../lib.sh"

which=${1:?usage: e1_knee.sh <qwen|nemo> <label e.g. seqs8>}
label=${2:?usage: e1_knee.sh <qwen|nemo> <label e.g. seqs8>}
CONCURRENCY=${CONCURRENCY:-"1 2 4 8 12 16 24 32"}
INPUT_LEN=${INPUT_LEN:-2048}
OUTPUT_LEN=${OUTPUT_LEN:-256}

model_vars "$which"; require_up "$URL"
exp="e1_knee/$which/$label"
write_manifest "$CLIENT_ROOT_HOST/results/$exp"

for c in $CONCURRENCY; do
  n=$(( c * 15 > 30 ? c * 15 : 30 ))   # enough requests for stable percentiles, short at low concurrency
  for r in $(seq 1 "$REPEATS"); do
    rc=0
    run_bench "$exp" "c${c}_r${r}" "$which" \
      --dataset-name random --random-input-len "$INPUT_LEN" --random-output-len "$OUTPUT_LEN" \
      --ignore-eos --num-prompts "$n" --max-concurrency "$c" --request-rate inf \
      --extra-body "$THINKING_OFF" \
      --metadata experiment=e1 model="$which" setting="$label" concurrency="$c" repeat="$r" || rc=$?
    guard $rc
  done
done
echo "E1 done: $CLIENT_ROOT_HOST/results/$exp"
