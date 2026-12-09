#!/bin/bash
# Set memory.swap.max=0 on matching containers when they start, and once for those already running.
# Installed to /usr/local/sbin and run by docker-noswap.service (as root).
PATTERN=${NOSWAP_PATTERN:-'^(vllm|litellm|open-webui)'}

apply() {
  local id=$1 name f i
  name=$(docker inspect -f '{{.Name}}' "$id" 2>/dev/null) || return 0
  name=${name#/}
  [[ $name =~ $PATTERN ]] || return 0
  f=/sys/fs/cgroup/system.slice/docker-$id.scope/memory.swap.max
  for i in 1 2 3 4 5 6 7 8 9 10; do
    if [[ -w $f ]]; then
      echo 0 > "$f" && logger -t docker-noswap "swap.max=0 for $name" && return 0
    fi
    sleep 1
  done
  logger -t docker-noswap "could not set swap.max for $name ($f missing)"
}

for id in $(docker ps -q --no-trunc); do apply "$id"; done
docker events --filter type=container --filter event=start --format '{{.Actor.ID}}' |
  while read -r id; do apply "$id"; done
