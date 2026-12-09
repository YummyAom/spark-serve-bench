#!/bin/bash
# One-time install on each node (run with sudo):
#   sudo ops/install.sh [user]           # user defaults to the account that called sudo
# Installs:
#   /usr/local/sbin/drop-caches          + sudoers rule so <user> can run it without a password
#   /usr/local/sbin/docker-noswap.sh     + docker-noswap.service (swap.max=0 on container start)
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "run with sudo"; exit 1; }
here="$(cd "$(dirname "$0")" && pwd)"
user=${1:-${SUDO_USER:?pass the user name}}

install -m 0755 -o root -g root "$here/drop-caches" /usr/local/sbin/drop-caches
rule="$user ALL=(root) NOPASSWD: /usr/local/sbin/drop-caches"
tmp=$(mktemp)
echo "$rule" > "$tmp"
visudo -cf "$tmp" >/dev/null || { echo "sudoers rule failed validation"; rm -f "$tmp"; exit 1; }
install -m 0440 -o root -g root "$tmp" /etc/sudoers.d/drop-caches
rm -f "$tmp"
echo "installed drop-caches (sudo -n /usr/local/sbin/drop-caches works for $user)"

install -m 0755 -o root -g root "$here/docker-noswap.sh" /usr/local/sbin/docker-noswap.sh
install -m 0644 -o root -g root "$here/docker-noswap.service" /etc/systemd/system/docker-noswap.service
systemctl daemon-reload
systemctl enable --now docker-noswap
systemctl restart docker-noswap
sleep 3
echo "docker-noswap: $(systemctl is-active docker-noswap)"
journalctl -t docker-noswap -n 10 --no-pager || true
