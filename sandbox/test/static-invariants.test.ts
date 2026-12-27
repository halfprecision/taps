import { describe, expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";

const sandboxDir = join(import.meta.dir, "..");
const readSandboxFile = (name: string): string => readFileSync(join(sandboxDir, name), "utf8");

const FORBIDDEN_FLAGS = [
  "--" + "no-sandbox",
  "--" + "disable-setuid-sandbox",
  "--" + "remote-debugging-port",
  "--" + "remote-debugging-pipe",
  "--" + "remote-debugging-address",
  "--" + "enable-automation",
];

describe("sandbox static invariants", () => {
  const dockerfile = readSandboxFile("Dockerfile");
  const entrypoint = readSandboxFile("entrypoint.sh");
  const compose = readSandboxFile("docker-compose.sandbox.yml");
  const seccompText = readSandboxFile("seccomp-chrome.json");

  test("no forbidden browser or automation flags appear in container files", () => {
    for (const file of [
      ["Dockerfile", dockerfile],
      ["entrypoint.sh", entrypoint],
      ["docker-compose.sandbox.yml", compose],
      ["seccomp-chrome.json", seccompText],
    ] as const) {
      for (const flag of FORBIDDEN_FLAGS) {
        expect(file[1]).not.toContain(flag);
      }
    }
  });

  test("live driver and host scripts contain no forbidden flags or action APIs", () => {
    const actionApis = ["do" + "Action", "query" + "Action"];
    const files = [
      ["bench/live-driver.ts", readSandboxFile("bench/live-driver.ts")],
      ["scripts/live-benchmark.sh", readSandboxFile("scripts/live-benchmark.sh")],
      ["scripts/idle-shutdown-test.sh", readSandboxFile("scripts/idle-shutdown-test.sh")],
    ] as const;
    for (const file of files) {
      for (const flag of FORBIDDEN_FLAGS) {
        expect(file[1]).not.toContain(flag);
      }
      for (const api of actionApis) {
        expect(file[1]).not.toContain(api);
      }
    }
  });

  test("live benchmark and idle scripts keep every smoke-test hardening flag", () => {
    const smoke = readSandboxFile("scripts/smoke-test.sh");
    const hardeningFlags = [
      "--user 10001:10001",
      "--read-only",
      "--cap-drop=ALL",
      "--security-opt=no-new-privileges:true",
      '--security-opt="seccomp=${SECCOMP_PROFILE}"',
      "--shm-size=512m",
      "--tmpfs /tmp:rw,noexec,nosuid,nodev,size=512m,mode=1777",
      "--tmpfs /home/taps:rw,noexec,nosuid,nodev,size=256m,uid=10001,gid=10001,mode=0700",
      "--memory=2g",
      "--cpus=2",
      "--pids-limit=512",
    ];
    for (const flag of hardeningFlags) {
      expect(smoke).toContain(flag);
      expect(readSandboxFile("scripts/live-benchmark.sh")).toContain(flag);
      expect(readSandboxFile("scripts/idle-shutdown-test.sh")).toContain(flag);
    }
  });

  test("Dockerfile uses Debian slim, drops to non-root taps, and uses tini entrypoint", () => {
    expect(dockerfile).toContain("FROM debian:bookworm-slim");
    expect(dockerfile).toContain("chromium");
    expect(dockerfile).toContain("xvfb");
    expect(dockerfile).toContain("at-spi2-core");
    expect(dockerfile).toContain("USER taps");
    const userDirectives = dockerfile
      .split("\n")
      .map((line) => line.trim())
      .filter((line) => line.startsWith("USER "));
    expect(userDirectives.length).toBeGreaterThan(0);
    expect(userDirectives[userDirectives.length - 1]).toBe("USER taps");
    expect(dockerfile).toContain('ENTRYPOINT ["/usr/bin/tini", "--", "/opt/taps-sandbox/entrypoint.sh"]');
    expect(dockerfile).toContain("TARGETARCH");
    expect(dockerfile).toContain("dpkg --print-architecture");
    expect(dockerfile).toContain("GTK_MODULES=gail:atk-bridge");
    expect(dockerfile).toContain("XDG_RUNTIME_DIR=/tmp/taps-runtime");
  });

  test("entrypoint binds x11vnc and websockify strictly to loopback", () => {
    expect(entrypoint.startsWith("#!/usr/bin/env bash")).toBe(true);
    expect(entrypoint).toContain("set -euo pipefail");
    expect(entrypoint).toContain("trap 'shutdown_all 0' SIGTERM SIGINT SIGHUP");
    expect(entrypoint).not.toContain("0.0.0.0");

    const x11vncLine = entrypoint
      .split("\n")
      .find((line) => line.trim().startsWith("x11vnc "));
    expect(x11vncLine).toBeDefined();
    expect(x11vncLine ?? "").toContain("-listen 127.0.0.1");
    expect(x11vncLine ?? "").toContain("-localhost");

    const websockifyLine = entrypoint
      .split("\n")
      .find((line) => line.trim().startsWith("websockify "));
    expect(websockifyLine).toBeDefined();
    expect(websockifyLine ?? "").toContain("127.0.0.1:${NOVNC_PORT}");
    expect(websockifyLine ?? "").toContain("127.0.0.1:${VNC_PORT}");

    expect(entrypoint).toContain("--force-renderer-accessibility");
    const xvfbIndex = entrypoint.indexOf('Xvfb "$DISPLAY"');
    const atspiIndex = entrypoint.indexOf("at-spi-bus-launcher");
    expect(xvfbIndex).toBeGreaterThan(-1);
    expect(atspiIndex).toBeGreaterThan(xvfbIndex);
  });

  test("compose applies hardened defaults, resource limits, and no published ports", () => {
    expect(compose).toMatch(/cap_drop:\s*\n\s*-\s*ALL/);
    expect(compose).toContain("no-new-privileges:true");
    expect(compose).toContain("read_only: true");
    expect(compose).toContain('restart: "no"');
    expect(compose).toContain('user: "10001:10001"');
    expect(compose).toContain("/tmp:rw,noexec,nosuid,nodev,size=512m,mode=1777");
    expect(compose).toContain("/dev/shm:rw,noexec,nosuid,nodev,size=1g,mode=1777");
    expect(compose).toContain("/home/taps:rw,noexec,nosuid,nodev,size=256m,uid=10001,gid=10001,mode=0700");
    expect(compose).toContain("mem_limit: 2g");
    expect(compose).toContain("cpus: 2.0");
    expect(compose).toContain("pids_limit: 512");
    expect(compose).not.toMatch(/^\s*ports\s*:/m);
    for (const variable of [
      "TAPS_IDLE_TIMEOUT_SECONDS",
      "TAPS_DISPLAY_WIDTH",
      "TAPS_DISPLAY_HEIGHT",
      "TAPS_ENABLE_VNC",
      "TAPS_EGRESS_PROXY_ENABLED",
      "TAPS_START_URL",
    ]) {
      expect(compose).toContain(variable);
    }
    expect(compose).toContain("runtime: kata");
    expect(compose).toContain("internal: true");
  });

  test("seccomp profile defaults to errno and allows Chromium sandbox syscalls", () => {
    const parsed = JSON.parse(seccompText) as {
      defaultAction?: unknown;
      architectures?: unknown;
      archMap?: Array<{ architecture?: string }>;
      syscalls?: Array<{ names?: string[]; action?: string }>;
    };
    expect(parsed.defaultAction).toBe("SCMP_ACT_ERRNO");
    expect(parsed.defaultAction).not.toBe("SCMP_ACT_ALLOW");
    expect(parsed.architectures).toBeUndefined();
    expect(seccompText).toContain("SCMP_ARCH_X86_64");
    expect(seccompText).toContain("SCMP_ARCH_AARCH64");
    const allowedNames = new Set<string>();
    for (const entry of parsed.syscalls ?? []) {
      if (entry.action === "SCMP_ACT_ALLOW" && Array.isArray(entry.names)) {
        for (const name of entry.names) allowedNames.add(name);
      }
    }
    for (const required of ["clone", "clone3", "unshare", "setns", "chroot", "pivot_root"]) {
      expect(allowedNames.has(required)).toBe(true);
    }
    const architectures = (parsed.archMap ?? []).map((entry) => entry.architecture ?? "");
    expect(architectures).toContain("SCMP_ARCH_X86_64");
    expect(architectures).toContain("SCMP_ARCH_AARCH64");
  });
});
