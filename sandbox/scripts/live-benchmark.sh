#!/usr/bin/env bash
set -euo pipefail

IMAGE="${1:-taps-sandbox:ci}"
ARTIFACTS_DIR="${2:-/tmp/taps-bench-artifacts}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SANDBOX_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
SECCOMP_PROFILE="${SANDBOX_DIR}/seccomp-chrome.json"
CONTAINER_NAME="taps-sandbox-bench-$$"
BENCH_OK=0

fail() {
  echo "live-benchmark: $*" >&2
  exit 1
}

cleanup() {
  local status=$?
  set +e
  if [[ "${BENCH_OK}" -ne 1 ]]; then
    echo "live-benchmark: FAILED (exit ${status})" >&2
    if docker inspect "$CONTAINER_NAME" >/dev/null 2>&1; then
      echo "live-benchmark: container state:" >&2
      docker inspect \
        -f 'Status={{.State.Status}} ExitCode={{.State.ExitCode}} OOMKilled={{.State.OOMKilled}} Error={{.State.Error}}' \
        "$CONTAINER_NAME" >&2
      echo "live-benchmark: docker logs:" >&2
      docker logs "$CONTAINER_NAME" 2>&1 | tail -n 200 >&2
      local running
      running="$(docker inspect -f '{{.State.Running}}' "$CONTAINER_NAME" 2>/dev/null)"
      if [[ "$running" == "true" ]]; then
        echo "live-benchmark: /tmp/taps-*.log:" >&2
        docker exec "$CONTAINER_NAME" sh -c '
          for f in /tmp/taps-*.log; do
            [ -f "$f" ] || continue
            echo "=== $f ==="
            tail -n 120 "$f"
          done
        ' >&2
      fi
    fi
  fi
  docker rm -f "$CONTAINER_NAME" >/dev/null 2>&1 || true
  exit "$status"
}
trap cleanup EXIT

mkdir -p "$ARTIFACTS_DIR"
echo "live-benchmark: starting ${IMAGE}"
docker run --detach \
  --name "$CONTAINER_NAME" \
  --user 10001:10001 \
  --read-only \
  --cap-drop=ALL \
  --security-opt=no-new-privileges:true \
  --security-opt="seccomp=${SECCOMP_PROFILE}" \
  --shm-size=512m \
  --tmpfs /tmp:rw,noexec,nosuid,nodev,size=512m,mode=1777 \
  --tmpfs /home/taps:rw,noexec,nosuid,nodev,size=256m,uid=10001,gid=10001,mode=0700 \
  --memory=2g \
  --cpus=2 \
  --pids-limit=512 \
  -e TAPS_START_URL=about:blank \
  -e TAPS_IDLE_TIMEOUT_SECONDS=300 \
  -e TAPS_ENABLE_VNC=1 \
  -e TAPS_EGRESS_PROXY_ENABLED=1 \
  "$IMAGE" >/dev/null

HEALTH_OK=0
DEADLINE=$((SECONDS + 20))
while (( SECONDS < DEADLINE )); do
  if HEALTH_BODY="$(docker exec "$CONTAINER_NAME" curl -fsS http://127.0.0.1:8910/health 2>/dev/null)" &&
    printf '%s' "$HEALTH_BODY" | grep -Eq '"ok"[[:space:]]*:[[:space:]]*true'; then
    HEALTH_OK=1
    break
  fi
  RUNNING="$(docker inspect -f '{{.State.Running}}' "$CONTAINER_NAME" 2>/dev/null || echo false)"
  if [[ "$RUNNING" != "true" ]]; then
    break
  fi
  sleep 0.25
done
[[ "$HEALTH_OK" -eq 1 ]] || fail "controller /health did not return ok within 20s"

ATSPI_OK=0
DEADLINE=$((SECONDS + 30))
while (( SECONDS < DEADLINE )); do
  if docker exec \
    -e DISPLAY=:99 \
    -e DBUS_SESSION_BUS_ADDRESS=unix:path=/tmp/taps-runtime/bus \
    "$CONTAINER_NAME" \
    python3 /opt/taps-sandbox/bench/atspi-dump.py --app chromium >/dev/null 2>&1; then
    ATSPI_OK=1
    break
  fi
  RUNNING="$(docker inspect -f '{{.State.Running}}' "$CONTAINER_NAME" 2>/dev/null || echo false)"
  if [[ "$RUNNING" != "true" ]]; then
    break
  fi
  sleep 0.5
done
[[ "$ATSPI_OK" -eq 1 ]] || fail "AT-SPI2 Chromium registration did not become available within 30s"

BENCH_STATUS=0
docker exec \
  -e DISPLAY=:99 \
  -e DBUS_SESSION_BUS_ADDRESS=unix:path=/tmp/taps-runtime/bus \
  "$CONTAINER_NAME" \
  bun run /opt/taps-sandbox/bench/run-bench.ts --mode live --artifacts-dir /tmp/bench-artifacts ||
  BENCH_STATUS=$?

if docker exec "$CONTAINER_NAME" test -d /tmp/bench-artifacts 2>/dev/null; then
  mkdir -p "$ARTIFACTS_DIR"
  if ! docker exec "$CONTAINER_NAME" tar -C /tmp/bench-artifacts -cf - . |
    tar -C "$ARTIFACTS_DIR" -xf -; then
    echo "live-benchmark: warning: failed to copy benchmark artifacts" >&2
  fi
fi

if [[ "$BENCH_STATUS" -ne 0 ]]; then
  fail "live benchmark failed (exit ${BENCH_STATUS})"
fi

if [[ -f "${ARTIFACTS_DIR}/benchmark-report.json" ]]; then
  echo "live-benchmark: benchmark report written to ${ARTIFACTS_DIR}"
fi

BENCH_OK=1
echo "live-benchmark: all fixtures passed for ${IMAGE}"
