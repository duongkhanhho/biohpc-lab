#!/usr/bin/env bash
# bandwith test script from storage network node01 to node02
# usage: bench/net/iperf_mtu.sh <mtu> [how many times to run]

set -euo pipefail

MTU="$1"
RUNS="${2:-3}"
SSH="ssh -F ssh/config"
OUT="bench/results/net"
mkdir -p "$OUT"

echo "== Setting MTU $MTU on stor0 (node01, node02)"
for h in node01 node02; do
  $SSH "$h" sudo ip link set stor0 mtu "$MTU"
done

echo "== Starting iperf3 server on node02"
$SSH node02 "pkill iperf3 || true; iperf3 -s -D"
sleep 1

for i in $(seq 1 "$RUNS"); do
  f="$OUT/iperf_mtu${MTU}_run${i}.json"
  $SSH node01 iperf3 -c node02-stor -t 20 -P 4 -J > "$f"
  gbps=$(jq '.end.sum_received.bits_per_second / 1e9 | . * 100 | round / 100' "$f")
  cpu=$(jq '.end.cpu_utilization_percent.host_total | round' "$f")
  echo "MTU $MTU, run $i: ${gbps} Gbit/s, sender CPU ${cpu}%"
done

echo "== Cleaning up and restoring network config from netplan"
$SSH node02 "pkill iperf3 || true"
for h in node01 node02; do
  $SSH "$h" sudo netplan apply
done