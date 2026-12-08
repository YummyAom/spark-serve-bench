#!/usr/bin/env bash
# Night 3 of the recommended plan: E2 (high setting vs knee), E4 latency, E5 capacity, all on Qwen.
#   KNEE=8 experiments/night3.sh           # KNEE = max-num-seqs chosen from the E1 results
# Env: HIGH=16 (the "admit everything" setting), plus the usual REPEATS, RATES, USERS, THINK_S.
source "$(dirname "$0")/../lib.sh"

KNEE=${KNEE:?set KNEE to the max-num-seqs picked from E1, e.g. KNEE=8}
HIGH=${HIGH:-16}
R="$REPO_DIR/experiments"
step() { echo; echo "##### $* ($(date '+%H:%M'))"; }

# E2 runs with the client inside vllm_qwen, which is not restarted while a benchmark is running.
step "E2 at max-num-seqs $HIGH"
"$R/restart_model.sh" qwen "$HIGH" && "$R/e2_rate.sh" qwen "seqs$HIGH" || echo "E2 seqs$HIGH incomplete"

step "E2 at max-num-seqs $KNEE (knee)"
"$R/restart_model.sh" qwen "$KNEE" || { echo "Qwen did not start at the knee setting, stopping"; exit 1; }
"$R/e2_rate.sh" qwen "seqs$KNEE" || echo "E2 seqs$KNEE incomplete"

step "E4 thinking on vs off (knee setting)"
"$R/e4_thinking.sh" qwen "seqs${KNEE}_mtp2" || echo "E4 incomplete"

step "E5 capacity (knee setting)"
"$R/e5_capacity.sh" "seqs$KNEE" || echo "E5 incomplete"

step "done; Qwen left at max-num-seqs $KNEE"
echo "If QWEN_DEFAULT_SEQS in config.env differs from $KNEE, set it to $KNEE so later restarts keep it."
