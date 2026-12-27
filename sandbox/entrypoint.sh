#!/usr/bin/env bash
set -euo pipefail

CHILD_PIDS=()
SHUTTING_DOWN=0

shutdown_all() {
  local exit_code="${1:-0}"
  if [[ "${SHUTTING_DOWN:-0}" -eq 1 ]]; then
    return
  fi
  SHUTTING_DOWN=1
  trap '' SIGTERM SIGINT SIGHUP

  local pid
  if (( ${#CHILD_PIDS[@]} > 0 )); then
    for pid in "${CHILD_PIDS[@]}"; do
      if kill -0 "$pid" 2>/dev/null; then
        kill -TERM "$pid" 2>/dev/null || true
      fi
    done
  fi

  sleep 1

  if (( ${#CHILD_PIDS[@]} > 0 )); then
    for pid in "${CHILD_PIDS[@]}"; do
      if kill -0 "$pid" 2>/dev/null; then
        kill -KILL "$pid" 2>/dev/null || true
      fi
    done
  fi

  wait 2>/dev/null || true
  exit "$exit_code"
}

fail() {
  echo "taps-sandbox entrypoint: $*" >&2
  shutdown_all 1
}

trap 'shutdown_all 0' SIGTERM SIGINT SIGHUP

export DISPLAY="${DISPLAY:-:99}"
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp/taps-runtime}"
export HOME="${HOME:-/home/taps}"
export GTK_MODULES="${GTK_MODULES:-gail:atk-bridge}"
export GNOME_ACCESSIBILITY="${GNOME_ACCESSIBILITY:-1}"
export ACCESSIBILITY_ENABLED="${ACCESSIBILITY_ENABLED:-1}"
export QT_ACCESSIBILITY="${QT_ACCESSIBILITY:-1}"

WIDTH="${TAPS_DISPLAY_WIDTH:-1280}"
HEIGHT="${TAPS_DISPLAY_HEIGHT:-800}"
VNC_PORT="${TAPS_VNC_PORT:-5900}"
NOVNC_PORT="${TAPS_NOVNC_PORT:-6080}"
CONTROL_PORT="${TAPS_CONTROL_PORT:-8910}"
EGRESS_PROXY_PORT="${TAPS_EGRESS_PROXY_PORT:-8911}"
export TAPS_CONTROL_PORT="$CONTROL_PORT"
export TAPS_EGRESS_PROXY_PORT="$EGRESS_PROXY_PORT"

mkdir -p "$XDG_RUNTIME_DIR" /tmp/taps-chrome-profile /tmp/.X11-unix
chmod 0700 "$XDG_RUNTIME_DIR" /tmp/taps-chrome-profile
chmod 1777 /tmp/.X11-unix 2>/dev/null || true

export DBUS_SESSION_BUS_ADDRESS="unix:path=${XDG_RUNTIME_DIR}/bus"
if DBUS_PID="$(dbus-daemon --session --fork --address="${DBUS_SESSION_BUS_ADDRESS}" --print-pid --nopidfile 2>/tmp/taps-dbus.log)"; then
  if [[ -n "$DBUS_PID" ]]; then
    CHILD_PIDS+=("$DBUS_PID")
  fi
elif command -v dbus-launch >/dev/null 2>&1 && DBUS_SYNTAX="$(dbus-launch --sh-syntax 2>/dev/null)"; then
  eval "$DBUS_SYNTAX"
  export DBUS_SESSION_BUS_ADDRESS
  if [[ -n "${DBUS_SESSION_BUS_PID:-}" ]]; then
    CHILD_PIDS+=("$DBUS_SESSION_BUS_PID")
  fi
else
  fail "failed to start session D-Bus"
fi

Xvfb "$DISPLAY" -screen 0 "${WIDTH}x${HEIGHT}x24" -nolisten tcp >/tmp/taps-xvfb.log 2>&1 &
XVFB_PID=$!
CHILD_PIDS+=("$XVFB_PID")

DISPLAY_NUMBER="${DISPLAY#:}"
DISPLAY_NUMBER="${DISPLAY_NUMBER%%.*}"
X11_SOCKET="/tmp/.X11-unix/X${DISPLAY_NUMBER}"
XVFB_READY=0
for ((i = 0; i < 100; i += 1)); do
  if [[ -S "$X11_SOCKET" ]]; then
    XVFB_READY=1
    break
  fi
  if ! kill -0 "$XVFB_PID" 2>/dev/null; then
    break
  fi
  sleep 0.1
done
if [[ "$XVFB_READY" -ne 1 ]]; then
  fail "Xvfb did not create ${X11_SOCKET} within 10s"
fi

AT_SPI_LAUNCHER=""
for candidate in /usr/libexec/at-spi-bus-launcher /usr/lib/at-spi2-core/at-spi-bus-launcher; do
  if [[ -x "$candidate" ]]; then
    AT_SPI_LAUNCHER="$candidate"
    break
  fi
done
if [[ -z "$AT_SPI_LAUNCHER" ]] && command -v at-spi-bus-launcher >/dev/null 2>&1; then
  AT_SPI_LAUNCHER="$(command -v at-spi-bus-launcher)"
fi
if [[ -n "$AT_SPI_LAUNCHER" ]]; then
  "$AT_SPI_LAUNCHER" --launch-immediately >/tmp/taps-atspi.log 2>&1 &
  CHILD_PIDS+=("$!")
fi

openbox >/tmp/taps-openbox.log 2>&1 &
CHILD_PIDS+=("$!")

if [[ "${TAPS_ENABLE_VNC:-1}" == "1" ]]; then
  x11vnc -display "$DISPLAY" -listen 127.0.0.1 -localhost -rfbport "$VNC_PORT" \
    -forever -shared -noxdamage >/tmp/taps-x11vnc.log 2>&1 &
  CHILD_PIDS+=("$!")

  websockify --web=/usr/share/novnc "127.0.0.1:${NOVNC_PORT}" "127.0.0.1:${VNC_PORT}" \
    >/tmp/taps-websockify.log 2>&1 &
  CHILD_PIDS+=("$!")
fi

export TAPS_SUPERVISOR_PID="$$"
bun run /opt/taps-sandbox/controller/index.ts >/tmp/taps-controller.log 2>&1 &
CONTROLLER_PID=$!
CHILD_PIDS+=("$CONTROLLER_PID")

CONTROLLER_READY=0
for ((i = 0; i < 50; i += 1)); do
  if ! kill -0 "$CONTROLLER_PID" 2>/dev/null; then
    break
  fi
  if curl -fsS "http://127.0.0.1:${CONTROL_PORT}/health" >/dev/null 2>&1; then
    CONTROLLER_READY=1
    break
  fi
  sleep 0.1
done
if [[ "$CONTROLLER_READY" -ne 1 ]]; then
  if kill -0 "$CONTROLLER_PID" 2>/dev/null; then
    echo "taps-sandbox entrypoint: controller health check timed out; continuing" >&2
  else
    fail "controller exited during startup"
  fi
fi

CHROME_BIN="${CHROME_BIN:-}"
if [[ -z "$CHROME_BIN" ]]; then
  CHROME_BIN="$(command -v chromium || command -v chromium-browser || true)"
fi
if [[ -z "$CHROME_BIN" ]]; then
  fail "chromium binary not found"
fi

CHROME_ARGS=(
  --no-first-run
  --no-default-browser-check
  --force-renderer-accessibility
  "--window-size=${WIDTH},${HEIGHT}"
  --window-position=0,0
  "--user-data-dir=/tmp/taps-chrome-profile"
)
if [[ "${TAPS_EGRESS_PROXY_ENABLED:-1}" == "1" ]]; then
  CHROME_ARGS+=("--proxy-server=http://127.0.0.1:${EGRESS_PROXY_PORT}")
  CHROME_ARGS+=("--host-resolver-rules=MAP * ~NOTFOUND , EXCLUDE 127.0.0.1")
fi
CHROME_ARGS+=("${TAPS_START_URL:-about:blank}")

"$CHROME_BIN" "${CHROME_ARGS[@]}" >/tmp/taps-chromium.log 2>&1 &
CHROME_PID=$!
CHILD_PIDS+=("$CHROME_PID")

set +e
wait -n "$CHROME_PID" "$XVFB_PID" "$CONTROLLER_PID"
FINAL_STATUS=$?
set -e

if [[ "$FINAL_STATUS" -eq 0 ]]; then
  shutdown_all 0
else
  shutdown_all "$FINAL_STATUS"
fi
