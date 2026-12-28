import { describe, expect, test } from "bun:test";
import { existsSync } from "node:fs";
import {
  buildContainerRunArgs,
  defaultSeccompProfilePath,
  detectRuntime,
  SandboxRuntimeAdapter,
  type CommandResult,
  type CommandRunner,
} from "../src/sandbox/runtime.ts";
import { SandboxError } from "../src/sandbox/types.ts";

function commandResult(exitCode: number, stdout = "", stderr = ""): CommandResult {
  const encoder = new TextEncoder();
  return {
    exitCode,
    stdout: encoder.encode(stdout),
    stderr: encoder.encode(stderr),
  };
}

const baseOptions = {
  runtime: "docker" as const,
  containerName: "taps-sandbox-test",
  image: "taps-sandbox:local",
  seccompProfilePath: "/tmp/seccomp-chrome.json",
  idleTimeoutSeconds: 300,
};

describe("container argv hardening", () => {
  test("builds hardened argv with exact flags and no unsafe options", () => {
    const args = buildContainerRunArgs(baseOptions);
    expect(args.slice(0, 5)).toEqual(["docker", "run", "--detach", "--rm", "--init"]);
    expect(args).toContain("--name");
    expect(args[args.indexOf("--name") + 1]).toBe("taps-sandbox-test");
    expect(args[args.indexOf("--user") + 1]).toBe("10001:10001");
    expect(args).toContain("--read-only");
    expect(args).toContain("--cap-drop=ALL");
    expect(args).toContain("--security-opt=no-new-privileges:true");
    expect(args).toContain("seccomp=/tmp/seccomp-chrome.json");
    expect(args).toContain("/tmp:rw,noexec,nosuid,nodev,size=512m,mode=1777");
    expect(args).toContain("/dev/shm:rw,noexec,nosuid,nodev,size=1g,mode=1777");
    expect(args).toContain("/home/taps:rw,noexec,nosuid,nodev,size=256m,uid=10001,gid=10001,mode=0700");
    expect(args).toContain("--memory=2g");
    expect(args).toContain("--cpus=2");
    expect(args).toContain("--pids-limit=512");
    expect(args).toContain("TAPS_IDLE_TIMEOUT_SECONDS=300");
    expect(args).toContain("TAPS_DISPLAY_WIDTH=1280");
    expect(args).toContain("TAPS_DISPLAY_HEIGHT=800");
    expect(args).toContain("TAPS_ENABLE_VNC=1");
    expect(args).toContain("TAPS_EGRESS_PROXY_ENABLED=1");
    expect(args).toContain("TAPS_START_URL=about:blank");
    expect(args.at(-1)).toBe("taps-sandbox:local");
    const rendered = args.join(" ");
    for (const forbidden of [
      "--privileged",
      "--network=host",
      "--net=host",
      "--remote-debugging-port",
      "--remote-debugging-address",
      "--no-sandbox",
      "0.0.0.0",
    ]) {
      expect(rendered).not.toContain(forbidden);
    }
  });

  test("emits strictly loopback port bindings and rejects invalid ports", () => {
    const args = buildContainerRunArgs({
      ...baseOptions,
      loopbackPorts: [{ hostPort: 5900, containerPort: 5900 }, { hostPort: 16080, containerPort: 6080 }],
    });
    expect(args).toContain("127.0.0.1:5900:5900");
    expect(args).toContain("127.0.0.1:16080:6080");
    expect(args.filter((item) => item === "-p")).toHaveLength(2);
    for (const badPorts of [
      [{ hostPort: 0, containerPort: 5900 }],
      [{ hostPort: 5900, containerPort: 65536 }],
      [{ hostPort: 1.5, containerPort: 5900 }],
    ]) {
      expect(() => buildContainerRunArgs({ ...baseOptions, loopbackPorts: badPorts })).toThrow(
        SandboxError,
      );
    }
  });

  test("rejects invalid names and seccomp paths", () => {
    for (const name of ["", "-bad", "bad/name", "bad name", "a".repeat(129)]) {
      expect(() => buildContainerRunArgs({ ...baseOptions, containerName: name })).toThrow(
        SandboxError,
      );
    }
    for (const seccompProfilePath of ["", "bad\npath", "bad\0path"]) {
      expect(() => buildContainerRunArgs({ ...baseOptions, seccompProfilePath })).toThrow(
        SandboxError,
      );
    }
  });

  test("default seccomp profile path points at the repository profile", () => {
    const path = defaultSeccompProfilePath();
    expect(path.endsWith("/sandbox/seccomp-chrome.json")).toBe(true);
    expect(existsSync(path)).toBe(true);
  });
});

describe("runtime detection", () => {
  test("auto prefers docker and falls back to podman", async () => {
    const calls: string[] = [];
    const result = await detectRuntime("auto", {
      which: (binary) => `/usr/bin/${binary}`,
      run: async (argv) => {
        calls.push(argv.join(" "));
        if (argv[0] === "docker") return commandResult(1, "", "daemon stopped");
        if (argv[0] === "podman") return commandResult(0, "4.9.0\n");
        return commandResult(1);
      },
    });
    expect(result).toEqual({ runtime: "podman", available: true, reason: null });
    expect(calls).toEqual([
      "docker info --format {{.ServerVersion}}",
      "podman info --format {{.ServerVersion}}",
    ]);
  });

  test("auto returns docker when its daemon answers", async () => {
    const result = await detectRuntime("auto", {
      which: () => "/usr/bin/docker",
      run: async (argv) => commandResult(argv[0] === "docker" ? 0 : 1, "27.0.0\n"),
    });
    expect(result).toEqual({ runtime: "docker", available: true, reason: null });
  });

  test("missing runtimes never throw and return unavailable", async () => {
    let runCalls = 0;
    const result = await detectRuntime("auto", {
      which: () => null,
      run: async () => {
        runCalls += 1;
        return commandResult(0);
      },
    });
    expect(result.runtime).toBeNull();
    expect(result.available).toBe(false);
    expect(typeof result.reason).toBe("string");
    expect(runCalls).toBe(0);
  });

  test("configured runtime only checks that runtime and handles throws", async () => {
    let whichCalls: string[] = [];
    const result = await detectRuntime("podman", {
      which: (binary) => {
        whichCalls.push(binary);
        return `/usr/bin/${binary}`;
      },
      run: async () => {
        throw new Error("boom");
      },
    });
    expect(whichCalls).toEqual(["podman"]);
    expect(result.runtime).toBeNull();
    expect(result.available).toBe(false);
    expect(result.reason).toContain("podman");
  });
});

describe("SandboxRuntimeAdapter", () => {
  test("startContainer fails closed when the seccomp profile is missing", async () => {
    const calls: string[][] = [];
    const adapter = new SandboxRuntimeAdapter({
      run: async (argv) => {
        calls.push([...argv]);
        return commandResult(0, "cid\n");
      },
    });
    await expect(
      adapter.startContainer({ ...baseOptions, seccompProfilePath: "/tmp/does-not-exist-seccomp.json" }),
    ).rejects.toMatchObject({ code: "seccomp_profile_missing" });
    expect(calls).toHaveLength(0);
  });

  test("startContainer passes the hardened argv and checks exit code", async () => {
    const calls: string[][] = [];
    const okAdapter = new SandboxRuntimeAdapter({
      run: async (argv) => {
        calls.push([...argv]);
        return commandResult(0, "container-id\n");
      },
    });
    const seccomp = defaultSeccompProfilePath();
    const id = await okAdapter.startContainer({
      ...baseOptions,
      seccompProfilePath: seccomp,
      idleTimeoutSeconds: 42,
      displayWidth: 1024,
      displayHeight: 768,
    });
    expect(id).toBe("container-id");
    expect(calls).toHaveLength(1);
    expect(calls[0]).toContain("seccomp=" + seccomp);
    expect(calls[0]).toContain("TAPS_IDLE_TIMEOUT_SECONDS=42");
    expect(calls[0]).toContain("TAPS_DISPLAY_WIDTH=1024");
    expect(calls[0]).toContain("TAPS_DISPLAY_HEIGHT=768");

    const failing = new SandboxRuntimeAdapter({
      run: async () => commandResult(125, "", "failed"),
    });
    await expect(
      failing.startContainer({ ...baseOptions, seccompProfilePath: seccomp }),
    ).rejects.toMatchObject({ code: "sandbox_start_failed" });
  });

  test("isContainerRunning and exec use fixed argv arrays", async () => {
    const calls: string[][] = [];
    const runner: CommandRunner = async (argv) => {
      calls.push([...argv]);
      if (argv[1] === "inspect") return commandResult(0, "true\n");
      return commandResult(0, "out");
    };
    const adapter = new SandboxRuntimeAdapter({ run: runner });
    await expect(adapter.isContainerRunning("docker", "taps-sandbox")).resolves.toBe(true);
    expect(calls[0]).toEqual([
      "docker",
      "inspect",
      "--format",
      "{{.State.Running}}",
      "taps-sandbox",
    ]);
    const result = await adapter.execInContainer(
      "docker",
      "taps-sandbox",
      ["python3", "-c", "print(1)"],
      { env: { DISPLAY: ":99" }, stdin: new Uint8Array([1, 2]), timeoutMs: 1000 },
    );
    expect(result.exitCode).toBe(0);
    expect(calls[1]).toEqual([
      "docker",
      "exec",
      "-i",
      "-e",
      "DISPLAY=:99",
      "taps-sandbox",
      "python3",
      "-c",
      "print(1)",
    ]);
    await adapter.stopContainer("docker", "taps-sandbox");
    await adapter.removeContainer("docker", "taps-sandbox");
    expect(calls[2]).toEqual(["docker", "stop", "--time", "5", "taps-sandbox"]);
    expect(calls[3]).toEqual(["docker", "rm", "-f", "taps-sandbox"]);
  });
});
