#!/usr/bin/env bash
# Run every job in jobs.fio on one host and save the JSON results in the repo.
# Usage (from the repo root):
#   bench/storage/run_fio.sh <host> <label> <target dir> [runs]
# Optional env vars:
#   RUNTIME        seconds per job (default 60)
#   RAMP           ramp-up seconds per job (default 5)
#   EXPECT_FSTYPE  refuse to run unless the target dir is on this filesystem
#                  type, e.g. EXPECT_FSTYPE=ceph for /shared
#   e.g. RUNTIME=10 RAMP=2 bench/storage/run_fio.sh node01 quick /var/tmp/fio 1
set -euo pipefail

# variables
HOST="${1:?usage: $0 <host> <label> <target dir> [runs]}"
LABEL="${2:?usage: $0 <host> <label> <target dir> [runs]}"
DIR="${3:?usage: $0 <host> <label> <target dir> [runs]}"
RUNS="${4:-3}"
RUNTIME="${RUNTIME:-60}"
RAMP="${RAMP:-5}"
EXPECT_FSTYPE="${EXPECT_FSTYPE:-}"
SSH="ssh -F ssh/config $HOST"
OUT="bench/results/storage"
mkdir -p "$OUT"

$SSH "cat > /tmp/jobs.fio" < bench/storage/jobs.fio
$SSH "sudo mkdir -p '$DIR'"

# Record which filesystem is really being measured. A CephFS automount is
# triggered by this access; a missing mount would silently hit the local disk.
FSTYPE=$($SSH "stat -f -c %T '$DIR/.'")
echo "== $LABEL: $HOST:$DIR is on filesystem type '$FSTYPE'"
if [ -n "$EXPECT_FSTYPE" ] && [ "$FSTYPE" != "$EXPECT_FSTYPE" ]; then
  echo "error: expected '$EXPECT_FSTYPE', refusing to run" >&2
  exit 1
fi

# Always remove the 2G test file (6G of raw space on CephFS with 3 replicas)
cleanup() { $SSH "sudo rm -f '$DIR/fio-testfile'"; }
trap cleanup EXIT

for i in $(seq 1 "$RUNS"); do
  echo "== $LABEL: run $i/$RUNS (4 jobs x $((RUNTIME + RAMP))s)"
  $SSH "sync && echo 3 | sudo tee /proc/sys/vm/drop_caches > /dev/null"
  $SSH "sudo env TARGET_DIR='$DIR' RUNTIME='$RUNTIME' RAMP='$RAMP' fio /tmp/jobs.fio --output-format=json" \
    > "$OUT/${LABEL}_run${i}.json"
done

echo "== Done. Results: $OUT/${LABEL}_run*.json"
