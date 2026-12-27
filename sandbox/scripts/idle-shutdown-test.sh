#!/usr/bin/env bash
set -euo pipefail

IMAGE="${1:-taps-sandbox:ci}"
IDLE_TIMEOUT="${2:-10}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SANDBOX_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
SECCOMP_PROFILE="${SANDBOX_DIR}/seccomp-chrome.json"
CONTAINER_NAME="taps-sandbox-idle-$$"
HOST_TMP=""
LOG_FOLLOWER_PID=""
LAST_HEALTH_BODY=""
IDLE_OK=0

fail() {
  echo "idle-shutdown-test: $*" >&2
  exit 1
}

cleanup() {
  local status=$?
  set +e
  if [[ -n "${LOG_FOLLOWER_PID}" ]]; then
    kill "$LOG_FOLLOWER_PID" 2>/dev/null || true
    wait "$LOG_FOLLOWER_PID" 2>/dev/null || true
    LOG_FOLLOWER_PID=""
  fi
  if [[ "${IDLE_OK}" -ne 1 ]]; then
    echo "idle-shutdown-test: FAILED (exit ${status})" >&2
    echo "idle-shutdown-test: last /health body: ${LAST_HEALTH_BODY:-<none>}" >&2
    if docker inspect "$CONTAINER_NAME" >/dev/null 2>&1; then
      echo "idle-shutdown-test: container state:" >&2
      docker inspect \
        -f 'Status={{.State.Status}} Running={{.State.Running}} ExitCode={{.State.ExitCode}} OOMKilled={{.State.OOMKilled}} Error={{.State.Error}}' \
        "$CONTAINER_NAME" >&2
      echo "idle-shutdown-test: docker logs:" >&2
      docker logs "$CONTAINER_NAME" 2>&1 | tail -n 200 >&2
      local running
      running="$(docker inspect -f '{{.State.Running}}' "$CONTAINER_NAME" 2>/dev/null)"
      if [[ "$running" == "true" ]]; then
        echo "idle-shutdown-test: /tmp/taps-*.log:" >&2
        docker exec "$CONTAINER_NAME" sh -c '
          for f in /tmp/taps-*.log; do
            [ -f "$f" ] || continue
            echo "=== $f ==="
            tail -n 120 "$f"
          done
        ' >&2
      fi
    fi
    if [[ -n "${HOST_TMP}" && -f "${HOST_TMP}" ]]; then
      echo "idle-shutdown-test: captured controller log:" >&2
      tail -n 80 "$HOST_TMP" >&2
    fi
  fi
  docker rm -f "$CONTAINER_NAME" >/dev/null 2>&1 || true
  if [[ -n "${HOST_TMP}" ]]; then
    rm -f "$HOST_TMP"
  fi
  exit "$status"
}
trap cleanup EXIT

HOST_TMP="$(mktemp "${TMPDIR:-/tmp}/taps-idle-controller.XXXXXX")"

echo "idle-shutdown-test: starting ${IMAGE} with ${IDLE_TIMEOUT}s idle timeout"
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
  -e TAPS_IDLE_TIMEOUT_SECONDS="${IDLE_TIMEOUT}" \
  -e TAPS_IDLE_CHECK_INTERVAL_MS=250 \
  -e TAPS_ENABLE_VNC=1 \
  -e TAPS_EGRESS_PROXY_ENABLED=1 \
  "$IMAGE" >/dev/null
START_EPOCH="$(date +%s)"

docker exec "$CONTAINER_NAME" tail -n +1 -F /tmp/taps-controller.log > "$HOST_TMP" 2>&1 &
LOG_FOLLOWER_PID=$!

HEALTH_OK=0
DEADLINE=$((SECONDS + 20))
while (( SECONDS < DEADLINE )); do
  if HEALTH_BODY="$(docker exec "$CONTAINER_NAME" curl -fsS http://127.0.0.1:8910/health 2>/dev/null)"; then
    LAST_HEALTH_BODY="$HEALTH_BODY"
    if printf '%s' "$HEALTH_BODY" | python3 -c '
import json
import sys

data = json.load(sys.stdin)
raise SystemExit(0 if isinstance(data, dict) and data.get("ok") is True else 1)
' 2>/dev/null; then
      HEALTH_OK=1
      break
    fi
  fi
  RUNNING="$(docker inspect -f '{{.State.Running}}' "$CONTAINER_NAME" 2>/dev/null || echo false)"
  if [[ "$RUNNING" != "true" ]]; then
    break
  fi
  sleep 0.25
done
[[ "$HEALTH_OK" -eq 1 ]] || fail "controller /health did not return ok within 20s"

REMAINING_MS="$(printf '%s' "$HEALTH_BODY" | python3 -c '
import json
import sys

data = json.load(sys.stdin)
watchdog = data.get("watchdog") if isinstance(data, dict) else None
remaining = watchdog.get("remainingMs") if isinstance(watchdog, dict) else None
if not isinstance(remaining, (int, float)) or isinstance(remaining, bool):
    raise SystemExit(1)
print(int(remaining))
' 2>/dev/null || true)"
[[ -n "$REMAINING_MS" ]] || fail "controller /health did not expose watchdog.remainingMs"

if (( REMAINING_MS > 3000 )); then
  sleep 2
  RUNNING="$(docker inspect -f '{{.State.Running}}' "$CONTAINER_NAME" 2>/dev/null || echo false)"
  [[ "$RUNNING" == "true" ]] || fail "container stopped before idle timeout expired"
fi

# Requests the browser makes through the egress proxy count as activity and restart the timer,
# so allow extra time after startup.
DEADLINE=$((SECONDS + IDLE_TIMEOUT + 45))
RUNNING="true"
while (( SECONDS < DEADLINE )); do
  if RUNNING="$(docker inspect -f '{{.State.Running}}' "$CONTAINER_NAME" 2>/dev/null)" &&
    [[ "$RUNNING" == "false" ]]; then
    break
  fi
  if HEALTH_BODY="$(docker exec "$CONTAINER_NAME" curl -fsS http://127.0.0.1:8910/health 2>/dev/null)"; then
    LAST_HEALTH_BODY="$HEALTH_BODY"
  fi
  sleep 0.5
done
[[ "$RUNNING" == "false" ]] || fail "container did not stop within $((IDLE_TIMEOUT + 45))s"

EXIT_CODE="$(docker inspect -f '{{.State.ExitCode}}' "$CONTAINER_NAME")"
OOM_KILLED="$(docker inspect -f '{{.State.OOMKilled}}' "$CONTAINER_NAME")"

if [[ -n "${LOG_FOLLOWER_PID}" ]]; then
  wait "$LOG_FOLLOWER_PID" 2>/dev/null || true
  LOG_FOLLOWER_PID=""
fi

ELAPSED=$(( $(date +%s) - START_EPOCH ))
[[ "$EXIT_CODE" == "0" ]] || fail "expected exit code 0 after idle shutdown, got ${EXIT_CODE}"
[[ "$OOM_KILLED" == "false" ]] || fail "container was OOMKilled"
(( ELAPSED >= IDLE_TIMEOUT )) || fail "container exited after ${ELAPSED}s, before the ${IDLE_TIMEOUT}s idle timeout"
grep -F 'shutting down (idle_timeout)' "$HOST_TMP" >/dev/null ||
  fail "controller log did not contain 'shutting down (idle_timeout)'"

echo "idle-shutdown-test: container exited after ${ELAPSED}s (timeout ${IDLE_TIMEOUT}s, exit ${EXIT_CODE}, OOMKilled ${OOM_KILLED})"
echo "idle-shutdown-test: last /health before exit: ${LAST_HEALTH_BODY}"
echo "idle-shutdown-test: controller log tail:"
tail -n 20 "$HOST_TMP" || true
echo "idle-shutdown-test: docker logs summary:"
docker logs "$CONTAINER_NAME" 2>&1 | tail -n 20 || true

IDLE_OK=1
echo "idle-shutdown-test: clean automatic idle shutdown verified for ${IMAGE}"
