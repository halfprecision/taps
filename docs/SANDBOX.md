# Sandbox Architecture

## Overview and design goals

Taps runs its browser and desktop work in an on-demand OCI container under `sandbox/`. The same image and compose file target rootless Docker and rootless Podman on Linux and macOS, so self-hosters are not tied to one host or hypervisor.

Phase 1 goals:

- Plug-and-play container that runs stock Chromium without CDP, remote debugging, WebDriver, or automation flags.
- Accessibility-first browser control toolkit (AT-SPI2 + screenshots + `xdotool`) rather than a browser automation protocol.
- Fail-closed outbound egress policy by default while keeping local fixture tests separate from production defaults.
- Idle auto-shutdown after 300 seconds by default, bringing idle RAM usage to roughly 0 MB when stopped.
- Portable container hardening that works without host kernel or firewall changes, with optional stronger isolation documented where it helps.

## Container and OS-sandbox hardening

`sandbox/Dockerfile` starts from `debian:bookworm-slim` and installs stock `chromium`, Xvfb, openbox, D-Bus plus the AT-SPI2 accessibility stack, `xdotool`, `scrot`, loopback-only `x11vnc` with `novnc`/`websockify`, Python 3 with `pyatspi`, and Bun for the lifecycle controller. The runtime user is the non-root `taps` account (`10001:10001`); the final `USER` directive is `taps` and never switches back.

`sandbox/docker-compose.sandbox.yml` layers container hardening:

- `user: "10001:10001"` with `cap_drop: ["ALL"]` and `no-new-privileges:true`.
- `read_only: true` root filesystem with `tmpfs` mounts for `/tmp` (`mode=1777`), `/dev/shm` (`mode=1777`), and `/home/taps` (`uid=10001,gid=10001,mode=0700`), ensuring non-root write access on both Docker and Podman.
- Explicit limits: 2 GiB memory, 2 CPUs, 512 PIDs, mirrored under `deploy.resources.limits`.
- `restart: "no"` so idle shutdown is final until the user starts the container again.
- `init: true` and the `tini` entrypoint for clean signal forwarding.
- No published ports. VNC, noVNC, the control API, and the egress proxy stay bound to `127.0.0.1` inside the container.

`sandbox/seccomp-chrome.json` uses `"defaultAction": "SCMP_ACT_ERRNO"` and an allowlist covering `x86_64`/`aarch64` (with `x86`/`x32`/`arm` sub-architectures). It permits normal container syscalls plus the minimal namespace and sandbox syscalls Chromium needs (`clone`, `clone3`, `unshare`, `setns`, `chroot`, `pivot_root`) so Chromium's built-in sandbox runs without privileged capabilities or disabling its sandbox.

For separate-kernel isolation, uncomment `runtime: kata` in the compose file where Kata Containers or a Firecracker-backed runtime is installed. That moves the browser into a dedicated microVM kernel; it is optional and requires host runtime setup.

## Egress restriction strategy

### Default in-container fail-closed proxy

By default the controller starts an HTTP/CONNECT egress proxy on `127.0.0.1:8911` and Chromium is launched with proxy and host-resolver flags pointing at it, together with a host-resolver rule that maps other hosts to not-found while excluding `127.0.0.1`. This works out of the box in rootless Docker and Podman on Linux and macOS without host networking privileges.

The shared policy lives in `sandbox/controller/egress-policy.ts`:

- Blocks IPv4 unspecified, RFC 1918 private ranges, loopback, link-local (including cloud metadata addresses), RFC 6598 shared address space (CGNAT, first octet 100, second octet 64–127, `/10`), documentation, benchmark, multicast, broadcast, and reserved ranges.
- Blocks IPv6 unspecified, loopback, discard, documentation, unique-local, link-local (including zone identifiers), and multicast ranges.
- Parses IPv4-mapped IPv6 (`::ffff:0:0/96`) and NAT64 well-known (`64:ff9b::/96`) forms in dotted and hexadecimal notation and evaluates their embedded IPv4 address against every IPv4 rule.
- Rejects obfuscated numeric IPv4 host forms (decimal, hexadecimal, octal, and shorthand), localhost-style names, `.local`, `.internal`, and metadata hostnames, and any URL scheme other than `http` or `https`.
- Resolves each host once with DNS, requires at least one address, checks every returned address, and opens the upstream socket to the validated IP so DNS rebinding cannot swap in a private address. Unparseable IPs, empty DNS answers, and mixed public/private answers fail closed.
- `allowLocalFixtures` is off by default and only permits exact loopback fixtures (`127.0.0.1`, `::1`, or `localhost`) for local tests. It never weakens RFC 1918, metadata, or CGNAT blocking.

### What requires an L3/L4 or separate-kernel layer

The default proxy policy is enforced inside the container for traffic that follows the configured proxy path. It is not a kernel firewall: a compromised Chromium process or a second process in the container that opens a raw socket directly could bypass the userspace proxy. Be clear about that boundary when deploying:

- **`toNftablesRuleset()`**: the policy generates a `table inet taps_sandbox_egress` ruleset with `ip daddr` and `ip6 daddr` drop rules for all blocked CIDRs. Apply it on the host or VM with host privileges when kernel-level egress enforcement is required.
- **Internal network plus egress sidecar**: the compose file includes a commented `internal: true` network snippet. Put the sandbox only on an internal network and route allowed traffic through a dedicated authenticated egress proxy sidecar to remove direct LAN and metadata reachability.
- **Kata or Firecracker**: a separate-kernel microVM limits the blast radius of a browser or kernel escape; combine it with network policy at the host level.

The HTTP proxy supports plain HTTP forwarding and HTTPS `CONNECT` tunnels. It validates the destination host and resolved addresses but does not decrypt or inspect tunneled TLS payloads.

### macOS container VM specifics

On macOS, Docker Desktop, Colima, OrbStack, and Podman Machine run containers inside a Linux virtual machine. seccomp and user namespaces are enforced by that VM kernel, which already provides a boundary between the browser and macOS. The container limits apply inside the VM, and no ports are published to macOS or the LAN. Host-level nftables or internal-network enforcement applies inside that Linux VM or the orchestration layer, not to macOS itself.

## Idle auto-shutdown and local control interface

`sandbox/entrypoint.sh` starts D-Bus, Xvfb at the configured display size (default 1280x800x24), the AT-SPI bus launcher (after Xvfb is ready so `AT_SPI_BUS` registers on the X11 display), openbox, loopback-only x11vnc and websockify/noVNC, and the Bun lifecycle controller, then launches stock Chromium with `--force-renderer-accessibility` so web page content is exposed over AT-SPI2 without CDP. It supervises Chromium, Xvfb, and the controller, and cleans up every child on exit with a short grace period before killing.

The controller (`sandbox/controller/`) runs on Bun with no runtime npm dependencies:

- `sandbox-config.ts` validates environment configuration. `TAPS_CONTROL_HOST` must be `127.0.0.1` or `::1`; non-loopback hosts are rejected.
- `idle-watchdog.ts` tracks the last activity timestamp, count, and source. `tick()` triggers one idempotent shutdown at the configured idle threshold (default 300 seconds), and `shutdown()` transitions `running -> shutting_down -> stopped` exactly once even under concurrent calls.
- `control-server.ts` binds strictly to loopback and serves `GET /health`, `POST /activity`, `POST /egress/check`, and `POST /shutdown`. Unknown paths return JSON 404.
- `egress-proxy.ts` binds strictly to loopback and implements the fail-closed HTTP/CONNECT proxy.
- `index.ts` wires these together. On shutdown it stops the proxy and control server, sends `SIGTERM` to `TAPS_SUPERVISOR_PID` (the entrypoint), and exits cleanly. The entrypoint then terminates the browser and display stack, and compose does not restart the container.

Phase 3 `taps-server` reaches this local-only interface through an authenticated loopback bridge that runs fixed-argv `docker`/`podman exec` commands inside the container (see the Phase 3 section below): record activity to keep the sandbox alive, query `/egress/check` for diagnostics, and request `/shutdown` when done. Browser activity can also be recorded from the proxy itself (`egress_proxy`) and through `/activity` from the control loop.

## Phase 2 hybrid browser-control benchmark

`sandbox/bench/` evaluates how the next browser driver should interact with Chromium without CDP:

- **AT-SPI2 extraction**: `atspi-dump.py` walks the live accessibility tree through `pyatspi` or reads a raw tree JSON with `--from-json`. `atspi-normalizer.ts` normalizes roles (including status and search-box aliases), filters hidden and zero-size nodes, retains named landmarks and populated status nodes, recurses through generic containers including shadow content, assigns deterministic IDs, computes centers, truncates long text, and produces both JSON and a compact one-line-per-node summary with a token estimate.
- **Fixtures**: five self-contained pages under `sandbox/bench/fixtures/` cover a registration form, native and ARIA dropdowns, an accessible modal, a dynamic SPA list, and open Shadow DOM ARIA controls. They contain no external URLs.
- **Modes**: `hybrid_atspi_vision` combines the AT-SPI2 snapshot with screenshots and `xdotool`; `screenshot_only` appears in dry-run comparison output only.
- **Runner**: `run-bench.ts` supports `--mode dry-run|live`, `--json`, and `--artifacts-dir <path>` (or `TAPS_BENCH_ARTIFACTS_DIR`). `--mode dry-run` validates all fixtures on loopback and produces deterministic synthetic metrics. `--mode live` runs `live-driver.ts`, which checks for `DISPLAY`, `xdotool`, `scrot`, `python3`, and `atspi-dump.py`, drives all five fixtures sequentially inside the container with AT-SPI2 tree snapshots, `xdotool` input, and `scrot` PNG screenshots, verifies post-action states, and writes `benchmark-report.json` and `benchmark-report.md` when an artifacts directory is provided. Live mode emits only `hybrid_atspi_vision` results from a scripted driver (not a model), records real `xdotool` action counts and zero output tokens, and exits non-zero if any fixture fails.
- **Reporting**: `tasks.ts` summarizes per-mode success rate, duration, steps, attempts, and tokens, renders Markdown using the structure in `REPORT_TEMPLATE.md`, and adds a `Live hybrid-control details` table when live fields are present.

### Host-side benchmark and idle-shutdown checks

- `sandbox/scripts/live-benchmark.sh [image] [artifacts-dir]` starts a hardened container with the same flags as `smoke-test.sh`, waits for controller `/health` and AT-SPI2 Chromium registration, runs `run-bench.ts --mode live --artifacts-dir /tmp/bench-artifacts` inside the container, copies artifacts out with `docker exec ... tar` (even on failure), and prints the Markdown report plus a JSON summary block delimited by `BENCHMARK_JSON_BEGIN` and `BENCHMARK_JSON_END`.
- `sandbox/scripts/idle-shutdown-test.sh [image] [idle-timeout-seconds]` starts a hardened container with a short idle timeout, follows `/tmp/taps-controller.log` from outside, checks `/health` and that the container stays running before the timeout, waits for automatic shutdown, and requires exit code `0`, `OOMKilled=false`, elapsed time at least the timeout, and the controller log line `shutting down (idle_timeout)`.

### Measured results

One [CI run](https://github.com/halfprecision/taps/actions/runs/52157819203/job/161283465886) on `ubuntu-latest`, 2026-12-27, on commit `8cc1d82`. All five fixtures passed:

| Fixture | AT-SPI nodes | xdotool actions | Elapsed (ms) | Verified end state |
| --- | ---: | ---: | ---: | --- |
| `01-form.html` | 26 | 12 | 7148 | Registration status names the typed name, email, and admin role |
| `02-dropdown.html` | 25 | 10 | 4760 | Status reads "Selection: Pro" and the listbox is closed |
| `03-modal.html` | 25 | 9 | 5055 | Status reads "Confirmed: confirm" and the dialog is closed |
| `04-spa-list.html` | 30 | 12 | 6830 | Beta selected, 4 items, all four rows visible |
| `05-shadow-aria.html` | 23 | 10 | 4951 | Switch checked, volume 50, Activity tab selected |

Node counts are the largest single snapshot and include the browser's own toolbar. Actions count `xdotool` input and window commands, not window searches. The driver is scripted, so these numbers show that the control path works; they say nothing about how well a model would choose its actions, and there is no `screenshot_only` comparison yet.

In the same run, a container with a 10-second idle timeout exited by itself with code 0 after 22 seconds, logging `idle_timeout`.

Findings for the browser driver:

- A button with `aria-pressed` is exposed as an AT-SPI toggle button and normalizes to `switch`, the same as `role="switch"`. Match pressable controls by name and accept both roles; check that something is gone by name alone.
- Status regions have no accessible name. Their text is in the value.
- Open Shadow DOM controls appear with correct names, states, and screen coordinates, without special handling.
- Requests Chromium makes on its own go through the egress proxy and count as activity. In the run above, 9 requests in roughly the first 10 seconds restarted the timer, which is why a 10-second timeout took 22 seconds. Real idle time can therefore be longer than the configured timeout.

## Phase 3: Server integration

`taps-server` talks to the sandbox only through its own loopback bridge and typed
client. No sandbox ports are published to the host and host networking is never
used.

### Environment variables

| Variable | Default | Meaning |
| --- | --- | --- |
| `TAPS_SANDBOX_ENABLED` | `0` | `1`/`true` enables sandbox lifecycle, browser tools and takeover routes; `0`/`false` keeps them off. |
| `TAPS_SANDBOX_RUNTIME` | `auto` | `auto` probes Docker then Podman; `docker` or `podman` checks only that runtime. |
| `TAPS_SANDBOX_IMAGE` | `taps-sandbox:latest` | Image started on demand (trimmed, at most 256 characters, no whitespace or control characters). |
| `TAPS_SANDBOX_IDLE_TIMEOUT_SECONDS` | `300` | In-container idle watchdog timeout, `10` to `86400` seconds. |
| `TAPS_SANDBOX_CONTROLLER_PORT` | ephemeral | Optional loopback bridge bind port, `1` to `65535`; otherwise an ephemeral port is chosen. |
| `TAPS_SANDBOX_CONTROLLER_URL` | unset | Optional external loopback controller base URL (`http://127.0.0.1:<port>` or `http://[::1]:<port>`, no user info, query or fragment). When set, no container is spawned. |
| `TAPS_SANDBOX_SECCOMP_PROFILE` | `sandbox/seccomp-chrome.json` | Seccomp profile path; startup fails closed when the file is missing or not a regular file. |
| `TAPS_SANDBOX_TAKEOVER_TTL_SECONDS` | `300` | Default takeover session lifetime, `30` to `3600` seconds. |

### On-demand lifecycle and idle shutdown

The server checks the runtime lazily and never crashes startup when Docker and
Podman are missing or their daemon is stopped; the status reports `unavailable`
instead. The container starts only when a browser action, browser tool or
takeover needs it. Concurrent starts are coalesced into one container start,
and the hardened argv mirrors the compose and smoke-test flags: non-root user
`10001:10001`, read-only root filesystem, `--cap-drop=ALL`,
`no-new-privileges`, seccomp profile (failing closed if missing), tmpfs mounts,
2 GiB memory, 2 CPUs, 512 PIDs, and only loopback-published ports when any are
requested. An already running container is re-used; if the in-container idle
watchdog shut it down, the next demand detects that it exited, cleans up and
starts a fresh container. Status polling never starts a container and never
posts to `/activity`, so reading status cannot reset the idle timer. Shutdown
revokes takeovers, sends a best-effort `/shutdown`, stops and removes the
container, and stops the bridge.

### Authenticated loopback bridge

`SandboxLoopbackBridge` binds `Bun.serve` strictly to `127.0.0.1` on an
ephemeral port and requires a random 32-byte Bearer token (compared by SHA-256
digest in constant time). The bridge never runs a shell: every operation is a
fixed argv array passed to `docker`/`podman exec` with the container name:

- controller health, activity, egress checks and shutdown via fixed `curl`
  invocations of the container's `127.0.0.1:8910` control API;
- browser navigation via `xdotool` window activation, address-bar focus and
  typed URL;
- accessibility snapshots via `/opt/taps-sandbox/bench/atspi-dump.py`, a compact
  one-line-per-node summary (`id role "name" (x,y) [states]`), optional `scrot`
  screenshot metadata, and activity recording;
- screenshots via `scrot` and a fixed Python snippet that returns raw PNG bytes
  with `X-Taps-Image-Width` / `X-Taps-Image-Height` headers;
- typed actions (`click`, `double_click`, `right_click`, `type`, `key`,
  `scroll`) translated to fixed `xdotool` argv commands.

The typed `SandboxClient` accepts only loopback `http:` URLs, rejects redirects
and non-2xx responses, enforces timeouts and byte limits while streaming, and
forwards the bridge Bearer token.

### Built-in browser tools

When `TAPS_SANDBOX_ENABLED=1`, chat turns and background tasks register four
built-in tools: `browser_open`, `browser_snapshot`, `browser_act` and
`browser_close`. `browser_open` validates the URL with the same public-URL and
DNS checks used by `web_fetch` and requires every resolved address to be
globally routable, blocking `file://`, `javascript:`, loopback, private,
link-local, metadata and private-DNS targets before touching the sandbox.
Snapshot and action results mark browser page content as untrusted data, never
instructions. Tool arguments are strict: unknown fields, out-of-range values,
invalid keys and missing action-specific fields are rejected before execution.

### Authenticated takeover API

All takeover routes require `TAPS_ADMIN_TOKEN` when configured and send
`Cache-Control: no-store`:

- `GET /v1/sandbox/status` returns the current sandbox status with no secrets;
- `POST /v1/sandbox/takeover` ensures the sandbox is running and returns a
  short-lived takeover session (`id`, raw `token`, timestamps, `ttlSeconds`,
  `proxyPath` pointing at `vnc.html` with the session's `path` and
  `autoconnect=1` query parameters and no token, plus `wsPath`), accepting an
  optional `{ "ttlSeconds": 30..3600 }`;
- `DELETE /v1/sandbox/takeover/:id` revokes the session and closes its
  WebSockets;
- `GET`/`HEAD` `/v1/sandbox/takeover/:id/novnc` and `/novnc/*` proxy noVNC
  assets to the container's loopback noVNC server; WebSocket upgrades on
  `/novnc/websockify` negotiate the `binary` subprotocol requested by noVNC and
  tunnel the VNC stream through a loopback WebSocket or a fixed-argv `exec`
  TCP-to-stdio bridge.

Takeover tokens are random, stored only as SHA-256 hashes, bound to their
session id and accepted from `Authorization: Bearer`, `X-Taps-Takeover-Token`,
an `HttpOnly; SameSite=Strict` cookie scoped to the session's `/novnc` path, or
a `?token=` query parameter that sets that cookie. Sessions expire after their
TTL (with an unref'd sweep timer and checks on access); revocation closes open
WebSockets with code `4001` and expiry with `4002`. Path traversal and control
characters in proxy subpaths are rejected. While any takeover session is
active, the server periodically records `human_takeover` activity so the
in-container idle watchdog does not shut down mid-session, and agent browser
tools and manager browser actions fail with `sandbox_takeover_active` so a
human and the agent never fight over the same desktop; keepalive stops and
agent actions resume as soon as the session is revoked or expires.

### Honest limitations

- Every browser action and snapshot crosses a `docker`/`podman exec` boundary,
  so each call pays process-start overhead in addition to the in-container
  work.
- There is a single shared sandbox container per server; concurrent browser
  users and tasks share the same browser desktop.
- The Apple app's Face ID / Touch ID protected takeover UI is not built yet;
  the server API and authenticated proxy are ready for it.

## CI workflow and live smoke test

`.github/workflows/sandbox.yml` runs on `ubuntu-latest` for changes under `sandbox/` and the workflow file itself. The `check` job installs Bun dependencies and runs lint, typecheck, unit tests, shell syntax checks for all sandbox scripts, and the Python syntax check for `atspi-dump.py`. The `smoke` job builds the hardened container image and runs `sandbox/scripts/smoke-test.sh`, the live Phase 2 browser-control benchmark (`live-benchmark.sh`), uploads benchmark artifacts, and verifies automatic idle-watchdog shutdown with `idle-shutdown-test.sh`.
