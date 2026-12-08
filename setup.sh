#!/usr/bin/env bash
# One-time setup on node 1: result/data folders, ShareGPT download, results symlink, sanity checks.
source "$(dirname "$0")/lib.sh"

mkdir -p "$CLIENT_ROOT_HOST/results" "$CLIENT_ROOT_HOST/data"
ln -sfn "$CLIENT_ROOT_HOST/results" "$REPO_DIR/results"

f="$CLIENT_ROOT_HOST/data/ShareGPT_V3_unfiltered_cleaned_split.json"
if [[ ! -s "$f" ]]; then
  echo "Downloading ShareGPT (~670 MB)..."
  curl -fL --retry 3 -o "$f.part" \
    "https://huggingface.co/datasets/anon8231489123/ShareGPT_Vicuna_unfiltered/resolve/main/ShareGPT_V3_unfiltered_cleaned_split.json"
  mv "$f.part" "$f"
fi

echo "Checks:"
docker ps --format '{{.Names}}' | grep -qx "$CLIENT_CONTAINER" && echo "  client container $CLIENT_CONTAINER: running" \
  || echo "  client container $CLIENT_CONTAINER: NOT running (edit CLIENT_CONTAINER in config.env)"
for u in "$QWEN_URL" "$NEMO_URL"; do
  curl -sf -m 5 "$u/v1/models" >/dev/null && echo "  $u: ready" || echo "  $u: not ready"
done
docker exec "$CLIENT_CONTAINER" test -d "$CLIENT_ROOT_IN" && echo "  container sees $CLIENT_ROOT_IN: yes" \
  || echo "  container sees $CLIENT_ROOT_IN: NO (check the ~/.cache/vllm mount)"
ssh -o BatchMode=yes -o ConnectTimeout=3 "$NODE2_HOST" true && echo "  ssh to node 2: ok" || echo "  ssh to node 2: FAILED (monitor needs it)"
echo "Setup done. Results go to $CLIENT_ROOT_HOST/results (linked as ./results)."
