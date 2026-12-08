#!/usr/bin/env bash
# E5: capacity check with the final configuration.
# Converts N active users into an arrival rate with Little's law, lambda = N / (E2E + Z),
# then drives chat traffic to Qwen and agent-style traffic to Nemotron at the same time.
#   experiments/e5_capacity.sh <label>
# Env: USERS="50 100 150"  THINK_S=60  E2E_S=15  AGENT_SHARE=0.5  DURATION_S=600
source "$(dirname "$0")/../lib.sh"

label=${1:?usage: e5_capacity.sh <label>}
USERS=${USERS:-"50 100 150"}
THINK_S=${THINK_S:-60}
E2E_S=${E2E_S:-15}
AGENT_SHARE=${AGENT_SHARE:-0.5}
DURATION_S=${DURATION_S:-600}
SHAREGPT="$CLIENT_ROOT_IN/data/ShareGPT_V3_unfiltered_cleaned_split.json"
exp="e5_capacity/$label"

require_up "$QWEN_URL"; require_up "$NEMO_URL"
write_manifest "$CLIENT_ROOT_HOST/results/$exp"

for n in $USERS; do
  read -r total chat agent < <(awk -v n="$n" -v z="$THINK_S" -v e="$E2E_S" -v a="$AGENT_SHARE" \
    'BEGIN{t=n/(e+z); printf "%.3f %.3f %.3f\n", t, t*(1-a), t*a}')
  nchat=$(awk -v r="$chat" -v d="$DURATION_S" 'BEGIN{printf "%d", r*d+0.5}')
  nagent=$(awk -v r="$agent" -v d="$DURATION_S" 'BEGIN{printf "%d", r*d+0.5}')
  echo "== N=$n users, Z=${THINK_S}s: total ${total} req/s (chat ${chat}, agent ${agent})"
  rc1=0; rc2=0
  run_bench "$exp" "n${n}_chat" qwen \
    --dataset-name sharegpt --dataset-path "$SHAREGPT" --num-prompts "$nchat" \
    --request-rate "$chat" --extra-body "$THINKING_OFF" \
    --metadata experiment=e5 users="$n" think_s="$THINK_S" stream=chat rate="$chat" & p1=$!
  run_bench "$exp" "n${n}_agent" nemo \
    --dataset-name prefix_repetition --prefix-repetition-prefix-len 3000 \
    --prefix-repetition-suffix-len 400 --prefix-repetition-num-prefixes 4 \
    --prefix-repetition-output-len 300 --num-prompts "$nagent" \
    --request-rate "$agent" --extra-body "$THINKING_OFF" \
    --metadata experiment=e5 users="$n" think_s="$THINK_S" stream=agent rate="$agent" & p2=$!
  wait $p1 || rc1=$?; wait $p2 || rc2=$?
  guard $rc1; guard $rc2
done
echo "E5 done: $CLIENT_ROOT_HOST/results/$exp"
