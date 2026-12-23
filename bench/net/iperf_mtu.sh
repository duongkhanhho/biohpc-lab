#!/usr/bin/env bash
# Bandwidth test on the storage network, node01 -> node02, at a given MTU.
# Usage (from the repo root): bench/net/iperf_mtu.sh <mtu> [runs]
# The MTU is changed only for the test and always restored on exit,
# even if a run fails or the script is interrupted.

set -euo pipefail

MTU="${1:?usage: $0 <mtu> [runs]}"
RUNS="${2:-3}"
HOSTS=(node01 node02)
SSH=(ssh -F ssh/config)
OUT="bench/results/net"
mkdir -p "$OUT"

cleanup() {
  echo "== Cleaning up: stopping iperf3 and restoring the netplan MTU on stor0"
  "${SSH[@]}" node02 "pkill iperf3 || true"
  for h in "${HOSTS[@]}"; do
    "${SSH[@]}" "$h" 'sudo ip link set stor0 mtu "$(sudo netplan get ethernets.stor0.mtu)" && echo "$(hostname): stor0 mtu $(cat /sys/class/net/stor0/mtu)"'
  done
}
trap cleanup EXIT

echo "== Setting MTU $MTU on stor0 (${HOSTS[*]})"
for h in "${HOSTS[@]}"; do
  "${SSH[@]}" "$h" sudo ip link set stor0 mtu "$MTU"
done

echo "== Starting iperf3 server on node02"
"${SSH[@]}" node02 "pkill iperf3 || true; iperf3 -s -D"
sleep 1

for i in $(seq 1 "$RUNS"); do
  f="$OUT/iperf_mtu${MTU}_run${i}.json"
  "${SSH[@]}" node01 iperf3 -c node02-stor -t 20 -P 4 -J > "$f"
  gbps=$(jq '.end.sum_received.bits_per_second / 1e9 | . * 100 | round / 100' "$f")
  cpu=$(jq '.end.cpu_utilization_percent.host_total | round' "$f")
  echo "MTU $MTU, run $i: ${gbps} Gbit/s, sender CPU ${cpu}%"
done
