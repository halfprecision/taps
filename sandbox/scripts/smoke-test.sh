#!/usr/bin/env bash
set -euo pipefail

IMAGE="${1:-taps-sandbox:ci}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SANDBOX_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
SECCOMP_PROFILE="${SANDBOX_DIR}/seccomp-chrome.json"
CONTAINER_NAME="taps-sandbox-smoke-$$"
SMOKE_OK=0

fail() {
  echo "smoke-test: $*" >&2
  exit 1
}

cleanup() {
  local status=$?
  set +e
  if [[ "${SMOKE_OK}" -ne 1 ]]; then
    echo "smoke-test: FAILED (exit ${status})" >&2
    if docker inspect "$CONTAINER_NAME" >/dev/null 2>&1; then
      echo "smoke-test: container state:" >&2
      docker inspect \
        -f 'Status={{.State.Status}} ExitCode={{.State.ExitCode}} OOMKilled={{.State.OOMKilled}} Error={{.State.Error}}' \
        "$CONTAINER_NAME" >&2
      echo "smoke-test: docker logs:" >&2
      docker logs "$CONTAINER_NAME" 2>&1 | tail -n 200 >&2
      local running
      running="$(docker inspect -f '{{.State.Running}}' "$CONTAINER_NAME" 2>/dev/null)"
      if [[ "$running" == "true" ]]; then
        echo "smoke-test: /tmp/taps-*.log:" >&2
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

echo "smoke-test: starting ${IMAGE}"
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
  -e TAPS_START_URL=file:///opt/taps-sandbox/bench/fixtures/01-form.html \
  -e TAPS_IDLE_TIMEOUT_SECONDS=300 \
  -e TAPS_ENABLE_VNC=1 \
  -e TAPS_EGRESS_PROXY_ENABLED=1 \
  "$IMAGE" >/dev/null

# 1. Non-root user taps and read-only root filesystem.
UID_OUT=""
DEADLINE=$((SECONDS + 15))
while (( SECONDS < DEADLINE )); do
  if [[ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER_NAME" 2>/dev/null || echo false)" == "true" ]]; then
    if UID_OUT="$(docker exec "$CONTAINER_NAME" id -u 2>/dev/null)"; then
      break
    fi
  fi
  sleep 0.25
done
if [[ -z "$UID_OUT" ]]; then
  fail "container did not accept docker exec within 15s"
fi
[[ "$UID_OUT" == "10001" ]] || fail "expected uid 10001, got ${UID_OUT}"

GID_OUT="$(docker exec "$CONTAINER_NAME" id -g)"
[[ "$GID_OUT" == "10001" ]] || fail "expected gid 10001, got ${GID_OUT}"

USER_OUT="$(docker exec "$CONTAINER_NAME" id -un)"
[[ "$USER_OUT" == "taps" ]] || fail "expected user taps, got ${USER_OUT}"

if docker exec "$CONTAINER_NAME" sh -c 'touch /opt/taps-sandbox/.ro-check 2>/dev/null'; then
  fail "rootfs is writable"
fi
echo "smoke-test: [1/7] non-root user and read-only rootfs ok"

# 2. Controller health.
HEALTH_OK=0
DEADLINE=$((SECONDS + 20))
while (( SECONDS < DEADLINE )); do
  if HEALTH_BODY="$(docker exec "$CONTAINER_NAME" curl -fsS http://127.0.0.1:8910/health 2>/dev/null)"; then
    if printf '%s' "$HEALTH_BODY" | grep -Eq '"ok"[[:space:]]*:[[:space:]]*true'; then
      HEALTH_OK=1
      break
    fi
  fi
  sleep 0.25
done
[[ "$HEALTH_OK" -eq 1 ]] || fail "controller /health did not return ok within 20s"
echo "smoke-test: [2/7] controller health ok"

# 3. Core processes and loopback-only bindings.
docker exec -i "$CONTAINER_NAME" python3 - <<'PY'
import glob
import ipaddress
import sys
import time

REQUIRED = (
    ("Xvfb", ("Xvfb",)),
    ("dbus-daemon", ("dbus-daemon",)),
    ("AT-SPI2 daemon", ("at-spi-bus-launcher", "at-spi2-registryd")),
    ("x11vnc", ("x11vnc",)),
    ("websockify", ("websockify",)),
    ("chromium", ("chromium",)),
)
FORBIDDEN_FLAGS = (
    "--remote-debugging-port",
    "--remote-debugging-pipe",
    "--remote-debugging-address",
    "--enable-automation",
    "--no-sandbox",
    "--disable-setuid-sandbox",
)
LOOPBACK_PORTS = (5900, 6080, 8910, 8911)


def read_cmdlines():
    cmdlines = []
    for path in sorted(glob.glob("/proc/[0-9]*/cmdline")):
        try:
            with open(path, "rb") as handle:
                raw = handle.read()
        except OSError:
            continue
        if not raw:
            continue
        parts = [part.decode("utf-8", "replace") for part in raw.split(b"\0") if part]
        if parts:
            cmdlines.append(" ".join(parts))
    return cmdlines


def decode_address(value, is_v6):
    hex_ip, hex_port = value.split(":")
    port = int(hex_port, 16)
    raw = bytes.fromhex(hex_ip)
    if is_v6:
        if len(raw) != 16:
            raise ValueError("bad IPv6 address")
        host_order = b"".join(raw[i : i + 4][::-1] for i in range(0, 16, 4))
        return ipaddress.IPv6Address(host_order), port
    if len(raw) != 4:
        raise ValueError("bad IPv4 address")
    return ipaddress.IPv4Address(raw[::-1]), port


def read_listeners():
    listeners = []
    for path, is_v6 in (("/proc/net/tcp", False), ("/proc/net/tcp6", True)):
        try:
            with open(path, "r", encoding="utf-8") as handle:
                lines = handle.readlines()[1:]
        except OSError:
            continue
        for line in lines:
            fields = line.split()
            if len(fields) < 4 or fields[3] != "0A":
                continue
            try:
                addr, port = decode_address(fields[1], is_v6)
            except ValueError:
                continue
            listeners.append((addr, port))
    return listeners


deadline = time.monotonic() + 20.0
missing = []
forbidden_hits = []
socket_problems = []
while True:
    cmdlines = read_cmdlines()
    missing = [
        label
        for label, needles in REQUIRED
        if not any(any(needle in cmd for needle in needles) for cmd in cmdlines)
    ]
    forbidden_hits = []
    for cmd in cmdlines:
        for flag in FORBIDDEN_FLAGS:
            if flag in cmd:
                forbidden_hits.append(f"{flag} in: {cmd[:200]}")
    listeners = read_listeners()
    socket_problems = []
    for port in LOOPBACK_PORTS:
        on_port = [addr for addr, bound_port in listeners if bound_port == port]
        if port == 6080:
            if ipaddress.IPv4Address("127.0.0.1") not in on_port:
                socket_problems.append("port 6080 is not listening on 127.0.0.1")
        elif not any(addr.is_loopback for addr in on_port):
            socket_problems.append(f"port {port} is not listening on loopback")
        for addr in on_port:
            if not (addr == ipaddress.IPv4Address("127.0.0.1") or addr.is_loopback):
                socket_problems.append(f"port {port} is listening on non-loopback {addr}")
    if not missing and not forbidden_hits and not socket_problems:
        print("smoke-test: [3/7] processes and loopback-only sockets ok")
        sys.exit(0)
    if time.monotonic() >= deadline:
        break
    time.sleep(0.25)

print("smoke-test: process/socket check failed", file=sys.stderr)
for item in missing:
    print(f"  missing process: {item}", file=sys.stderr)
for item in forbidden_hits:
    print(f"  forbidden flag: {item}", file=sys.stderr)
for item in socket_problems:
    print(f"  socket: {item}", file=sys.stderr)
sys.exit(1)
PY

NOVNC_OK=0
DEADLINE=$((SECONDS + 10))
while (( SECONDS < DEADLINE )); do
  if docker exec "$CONTAINER_NAME" sh -c 'curl -fsS http://127.0.0.1:6080/vnc.html >/dev/null 2>&1 || curl -fsS http://127.0.0.1:6080/ >/dev/null 2>&1'; then
    NOVNC_OK=1
    break
  fi
  sleep 0.25
done
[[ "$NOVNC_OK" -eq 1 ]] || fail "noVNC did not respond on loopback 127.0.0.1:6080"

# 4. AT-SPI2 extraction of real fixture nodes from rendered Chromium.
ATSPI_OK=0
ATSPI_LAST=""
DEADLINE=$((SECONDS + 30))
while (( SECONDS < DEADLINE )); do
  if ATSPI_OUT="$(docker exec \
    -e DISPLAY=:99 \
    -e DBUS_SESSION_BUS_ADDRESS=unix:path=/tmp/taps-runtime/bus \
    "$CONTAINER_NAME" \
    python3 /opt/taps-sandbox/bench/atspi-dump.py --app chromium 2>&1)"; then
    ATSPI_LAST="$ATSPI_OUT"
    if printf '%s' "$ATSPI_OUT" | python3 -c '
import json
import sys

EXPECTED = (
    ("textbox", "Full name"),
    ("textbox", "Email address"),
    ("checkbox", "I accept the terms"),
    ("button", "Submit registration"),
)


def is_number(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool)


try:
    data = json.load(sys.stdin)
except Exception:
    raise SystemExit(1)
if not isinstance(data, dict) or data.get("version") != 1:
    raise SystemExit(1)
nodes = data.get("nodes")
if not isinstance(nodes, list) or not nodes:
    raise SystemExit(1)
for role, name in EXPECTED:
    found = False
    for node in nodes:
        if not isinstance(node, dict):
            continue
        if node.get("role") != role or node.get("name") != name:
            continue
        bounds = node.get("bounds")
        center = node.get("center")
        if not isinstance(bounds, dict) or not isinstance(center, dict):
            continue
        if not (is_number(bounds.get("width")) and bounds.get("width") > 0):
            continue
        if not (is_number(bounds.get("height")) and bounds.get("height") > 0):
            continue
        if not (is_number(center.get("x")) and is_number(center.get("y"))):
            continue
        found = True
        break
    if not found:
        raise SystemExit(1)
'; then
      ATSPI_OK=1
      break
    fi
  else
    ATSPI_LAST="$ATSPI_OUT"
  fi
  sleep 1
done
if [[ "$ATSPI_OK" -ne 1 ]]; then
  echo "smoke-test: last AT-SPI2 snapshot/error:" >&2
  printf '%s\n' "$ATSPI_LAST" >&2
  echo "smoke-test: raw AT-SPI2 diagnostic:" >&2
  docker exec -i \
    -e DISPLAY=:99 \
    -e DBUS_SESSION_BUS_ADDRESS=unix:path=/tmp/taps-runtime/bus \
    "$CONTAINER_NAME" python3 - <<'PY' >&2 || true
import pyatspi
desktop = pyatspi.Registry.getDesktop(0)
print(f"desktop children={desktop.childCount}")
def dump(node, depth=0, count=[0]):
    if count[0] >= 40 or depth > 12:
        return
    count[0] += 1
    try:
        role = node.getRoleName()
    except Exception:
        role = "?"
    try:
        name = node.name
    except Exception:
        name = ""
    try:
        states = [getattr(s, "value_nick", str(s)) for s in node.getState().getStates()]
    except Exception:
        states = []
    try:
        ext = node.queryComponent().getExtents(pyatspi.DESKTOP_COORDS)
        bounds = f"{ext.x},{ext.y},{ext.width}x{ext.height}"
    except Exception:
        bounds = "none"
    print(f"{'  '*depth}{role} name={name!r} bounds={bounds} states={states[:6]}")
    try:
        n = node.childCount
    except Exception:
        n = 0
    for i in range(min(n, 20)):
        try:
            c = node.getChildAtIndex(i)
        except Exception:
            continue
        if c is not None:
            dump(c, depth + 1, count)
for i in range(desktop.childCount):
    dump(desktop.getChildAtIndex(i))
PY
  fail "AT-SPI2 did not expose all expected fixture nodes within 30s"
fi
echo "smoke-test: [4/7] AT-SPI2 fixture nodes ok"

# 5. Non-empty PNG screenshot of rendered Chromium window.
docker exec -e DISPLAY=:99 "$CONTAINER_NAME" scrot -o /tmp/smoke-screenshot.png
docker exec -i "$CONTAINER_NAME" python3 - <<'PY'
import os
import sys

path = "/tmp/smoke-screenshot.png"
if not os.path.isfile(path):
    print("smoke-test: screenshot missing", file=sys.stderr)
    sys.exit(1)
size = os.path.getsize(path)
if size <= 1024:
    print(f"smoke-test: screenshot too small ({size} bytes)", file=sys.stderr)
    sys.exit(1)
with open(path, "rb") as handle:
    signature = handle.read(8)
if signature != b"\x89PNG\r\n\x1a\n":
    print("smoke-test: screenshot is not a PNG", file=sys.stderr)
    sys.exit(1)
print(f"smoke-test: [5/7] screenshot ok ({size} bytes)")
PY

# 6. Egress proxy blocks private and loopback targets.
assert_proxy_blocked() {
  local url="$1"
  local status
  status="$(docker exec "$CONTAINER_NAME" curl -sS --max-time 15 --noproxy "" \
    -o /dev/null -w '%{http_code}' -x http://127.0.0.1:8911 "$url" || true)"
  [[ "$status" == "403" ]] || fail "egress proxy expected HTTP 403 for ${url}, got '${status}'"
}

assert_proxy_blocked "http://127.0.0.1:8910/health"
assert_proxy_blocked "http://10.0.0.1/"
assert_proxy_blocked "http://169.254.169.254/latest/meta-data/"

assert_egress_denied() {
  local url="$1"
  local body
  body="$(docker exec "$CONTAINER_NAME" curl -fsS --max-time 10 \
    -X POST -H 'Content-Type: application/json' \
    -d "{\"url\":\"${url}\"}" \
    http://127.0.0.1:8910/egress/check || true)"
  printf '%s' "$body" | python3 -c '
import json
import sys
try:
    data = json.load(sys.stdin)
except Exception:
    raise SystemExit(1)
decision = data.get("decision") if isinstance(data, dict) else None
if not isinstance(decision, dict) or decision.get("allowed") is not False:
    raise SystemExit(1)
' || fail "control API /egress/check expected allowed=false for ${url}, got '${body}'"
}

assert_egress_denied "http://127.0.0.1:8910/health"
assert_egress_denied "http://169.254.169.254/latest/meta-data/"
echo "smoke-test: [6/7] egress policy blocked private and loopback targets"

# 7. Clean SIGTERM shutdown.
SHUTDOWN_START="$(date +%s)"
docker kill --signal=TERM "$CONTAINER_NAME" >/dev/null
RUNNING="true"
DEADLINE=$((SECONDS + 15))
while (( SECONDS <= DEADLINE )); do
  RUNNING="$(docker inspect -f '{{.State.Running}}' "$CONTAINER_NAME" 2>/dev/null || echo true)"
  if [[ "$RUNNING" == "false" ]]; then
    break
  fi
  sleep 0.25
done
[[ "$RUNNING" == "false" ]] || fail "container still running 15s after SIGTERM"

EXIT_CODE="$(docker inspect -f '{{.State.ExitCode}}' "$CONTAINER_NAME")"
[[ "$EXIT_CODE" == "0" ]] || fail "expected exit code 0 after SIGTERM, got ${EXIT_CODE}"
SHUTDOWN_SECONDS=$(( $(date +%s) - SHUTDOWN_START ))
echo "smoke-test: [7/7] clean SIGTERM shutdown ok (exit 0 in ${SHUTDOWN_SECONDS}s)"

SMOKE_OK=1
echo "smoke-test: all checks passed for ${IMAGE}"
