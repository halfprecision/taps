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

Phase 3 `taps-server` will reach this local-only interface through an authenticated proxy or internal tunnel: record activity to keep the sandbox alive, query `/egress/check` for diagnostics, and request `/shutdown` when done. Browser activity can also be recorded from the proxy itself (`egress_proxy`) and through `/activity` from the control loop.

## Phase 2 hybrid browser-control benchmark

`sandbox/bench/` evaluates how the next browser driver should interact with Chromium without CDP:

- **AT-SPI2 extraction**: `atspi-dump.py` walks the live accessibility tree through `pyatspi` or reads a raw tree JSON with `--from-json`. `atspi-normalizer.ts` normalizes roles, filters hidden and zero-size nodes, recurses through generic containers including shadow content, assigns deterministic IDs, computes centers, truncates long text, and produces both JSON and a compact one-line-per-node summary with a token estimate.
- **Fixtures**: five self-contained pages under `sandbox/bench/fixtures/` cover a registration form, native and ARIA dropdowns, an accessible modal, a dynamic SPA list, and open Shadow DOM ARIA controls. They contain no external URLs.
- **Modes**: `hybrid_atspi_vision` combines the AT-SPI2 snapshot with screenshots and `xdotool`, while `screenshot_only` uses screenshots alone for control.
- **Runner**: `run-bench.ts` serves fixtures strictly on `127.0.0.1` using an ephemeral port and never enables production policy exceptions. `--mode dry-run` validates all fixtures and produces deterministic synthetic metrics; `--mode live` checks for `DISPLAY`, `xdotool`, `scrot`, and the Python capture script, then runs a capture probe.
- **Reporting**: `tasks.ts` summarizes per-mode success rate, duration, steps, attempts, and tokens, and renders Markdown using the structure in `REPORT_TEMPLATE.md`.

## CI workflow and live smoke test

`.github/workflows/sandbox.yml` runs on `ubuntu-latest` for changes under `sandbox/` and the workflow file itself. The `check` job installs Bun dependencies and runs lint, typecheck, unit tests, shell syntax checks, and the Python syntax check for `atspi-dump.py`. The `smoke` job builds the hardened container image and runs `sandbox/scripts/smoke-test.sh` against it to verify the non-root user, read-only root filesystem, controller health, loopback-only bindings, AT-SPI2 fixture extraction, PNG screenshot capture, egress blocking, and clean SIGTERM shutdown.
