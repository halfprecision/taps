# Taps Sandbox

Portable on-demand browser sandbox for Docker and Podman on Linux and macOS. The container runs stock Chromium on a virtual X11 display with AT-SPI2 accessibility enabled, exposes loopback-only VNC/noVNC for a future gated proxy, and exits itself after an idle timeout so idle RAM drops to roughly zero.

The image and compose file use only public defaults, require no host kernel tuning, and never publish VNC, noVNC, or control ports.

## Quick start

Run these commands from `sandbox/`.

### Docker (Linux rootless and macOS)

Rootless Docker on Linux and Docker Desktop, Colima, or OrbStack on macOS all use the same commands:

```bash
docker compose -f docker-compose.sandbox.yml build
docker compose -f docker-compose.sandbox.yml up
```

Optional environment overrides:

```bash
TAPS_IDLE_TIMEOUT_SECONDS=120 TAPS_DISPLAY_WIDTH=1440 TAPS_DISPLAY_HEIGHT=900 \
  docker compose -f docker-compose.sandbox.yml up
```

### Podman (Linux rootless and macOS Podman Machine)

Rootless Podman on Linux works directly. On macOS, start a Podman Machine first:

```bash
podman machine init
podman machine start
```

Then build and run:

```bash
podman compose -f docker-compose.sandbox.yml build
podman compose -f docker-compose.sandbox.yml up
```

If `podman compose` is not configured, use `podman-compose` with the same file. The compose file intentionally has no `ports:` section, so VNC (`127.0.0.1:5900`), noVNC/websockify (`127.0.0.1:6080`), the control API (`127.0.0.1:8910`), and the egress proxy (`127.0.0.1:8911`) stay loopback-only inside the container network namespace.

### macOS container VM specifics

Containers on macOS always run inside a Linux virtual machine (Docker Desktop, Colima, OrbStack, or Podman Machine). That gives a separate Linux kernel boundary from macOS. The seccomp profile, user namespace, and Chromium's own OS sandbox operate inside that VM kernel; the compose CPU, memory, and PID limits apply to the container inside the VM. Ports remain unpublished, so reach the local control or VNC endpoints through the container runtime (for example `docker exec` or a future authenticated proxy), never by exposing them on the LAN.

## Security model and egress enforcement

### Enforced by default

- Non-root runtime user `taps` (`10001:10001`), `cap_drop: ALL`, `no-new-privileges:true`.
- Read-only root filesystem with `tmpfs` mounts for `/tmp` (`mode=1777`), `/dev/shm` (`mode=1777`), and `/home/taps` (`uid=10001,gid=10001,mode=0700`) so the non-root user can write cleanly on both Docker and Podman.
- Default-deny seccomp profile (`SCMP_ACT_ERRNO`) that allows standard container syscalls plus the minimal namespace and sandbox syscalls Chromium needs, without privileged capabilities.
- Stock Chromium with its built-in sandbox enabled, `--force-renderer-accessibility` (to expose web page content over AT-SPI2), and no remote-debugging, WebDriver, or automation flags.
- VNC, noVNC/websockify, the control server, and the egress proxy all bind strictly to `127.0.0.1` inside the container. Compose publishes no ports.
- Fail-closed in-container HTTP/CONNECT egress proxy on `127.0.0.1:8911`. Chromium routes HTTP and HTTPS traffic through it with proxy and host-resolver flags, so web requests and DNS lookups are validated by the egress policy before a connection opens. The proxy rejects localhost, RFC 1918 private networks, link-local and metadata addresses, RFC 6598 shared address space (CGNAT, first octet 100, second octet 64–127, `/10`), IPv6 loopback/ULA/link-local/multicast, IPv4-mapped and NAT64 representations of blocked addresses, obfuscated numeric IPv4 forms, `.local`/`.internal` names, and non-HTTP(S) URLs. It resolves the host once, checks every returned address, and connects to the validated IP to prevent DNS rebinding.
- Idle auto-shutdown after 300 seconds by default, with a local-only control API for activity pings and policy checks.

### Not enforced by the default container alone

The default egress controls live inside the container and are enforced for processes that obey the configured proxy path. A compromised Chromium renderer or another process in the container that opens a raw socket directly would bypass a userspace proxy. The default compose file therefore does not claim L3/L4 isolation. Choose one of these additional layers when that threat matters:

1. **Host nftables ruleset:** `createEgressPolicy().toNftablesRuleset()` returns a `table inet taps_sandbox_egress` ruleset that drops the blocked IPv4 and IPv6 destinations on output. Load it on the host or VM with host privileges outside the sandbox.
2. **Dedicated internal network plus egress sidecar:** set the compose network to `internal: true` and route only through an authenticated egress proxy sidecar, so the sandbox has no direct route to the host LAN or metadata endpoints.
3. **Separate-kernel isolation:** use the commented `runtime: kata` option or another microVM runtime such as Firecracker so a browser escape stays inside a dedicated kernel.

The HTTPS proxy path is a CONNECT tunnel and does not inspect encrypted payloads; it enforces destination policy rather than content filtering. Payload inspection, if ever needed, belongs in a separate authenticated proxy layer.

## Idle auto-shutdown and local control API

`sandbox/controller/` is a Bun/TypeScript lifecycle controller:

- `sandbox-config.ts` parses and validates `TAPS_IDLE_TIMEOUT_SECONDS` (default `300`), `TAPS_IDLE_CHECK_INTERVAL_MS` (default `1000`), `TAPS_CONTROL_HOST` (must be `127.0.0.1` or `::1`), `TAPS_CONTROL_PORT` (default `8910`), `TAPS_EGRESS_PROXY_ENABLED` (default `1`), `TAPS_EGRESS_PROXY_PORT` (default `8911`), `TAPS_EGRESS_ALLOW_LOCAL_FIXTURES` (default off), `TAPS_EGRESS_EXTRA_BLOCKED_CIDRS`, display size, and `TAPS_SUPERVISOR_PID`.
- `idle-watchdog.ts` tracks activity, triggers one idempotent graceful shutdown at the timeout, and reports status.
- `control-server.ts` binds only to loopback and exposes `GET /health`, `POST /activity`, `POST /egress/check`, and `POST /shutdown`.
- `egress-proxy.ts` provides the fail-closed HTTP/CONNECT proxy and binds only to loopback.
- `index.ts` wires everything together and signals the entrypoint supervisor when shutdown completes.

Phase 3 `taps-server` can drive the sandbox through this loopback API (with its own authenticated tunnel or proxy): ping `/activity` when a user interacts, inspect `/egress/check` decisions for diagnostics, and call `/shutdown` for an immediate stop. When the controller idles out, it sends `SIGTERM` to the entrypoint supervisor, which stops Chromium, Xvfb, VNC, and support processes; because compose uses `restart: "no"`, the container does not restart itself.

## Phase 2 hybrid browser-control benchmark

`sandbox/bench/` contains the evaluation harness for deciding how the next driver should control the browser:

- `atspi-dump.py` extracts and normalizes the AT-SPI2 accessibility tree into compact JSON (`version`, `capturedAt`, `app`, interactive `nodes` with role, name, bounds, center, and states). Use `--from-json` for deterministic offline testing without `pyatspi`.
- `atspi-normalizer.ts` normalizes roles, filters hidden or zero-size nodes, traverses containers and shadow content, assigns deterministic IDs, and estimates token counts.
- `fixtures/` holds five local HTML fixtures (form, dropdown/combobox, modal, dynamic SPA list, Shadow DOM ARIA controls) with no external URLs.
- `tasks.ts` and `run-bench.ts` serve fixtures strictly on `127.0.0.1` on an ephemeral port and compare `hybrid_atspi_vision` (AT-SPI2 + screenshot + `xdotool`) with `screenshot_only`. The runner never enables `allowLocalFixtures` on the production egress policy.
- `REPORT_TEMPLATE.md` is the report template for Phase 2 evaluations.

Run the deterministic dry-run:

```bash
cd sandbox
bun run bench -- --mode dry-run
bun run bench -- --mode dry-run --json
```

Live capture mode requires an active X11 `DISPLAY` plus `xdotool`, `scrot`, and `python3` with `pyatspi` in the container:

```bash
bun run bench -- --mode live
```

## Development checks

From `sandbox/`:

```bash
bun install
bun test
bun run lint
bun run typecheck
bash -n entrypoint.sh
python3 -m py_compile bench/atspi-dump.py
```

The container build and live browser launch require a local Docker or Podman runtime; static checks and unit tests run on any machine with Bun and Python 3.
