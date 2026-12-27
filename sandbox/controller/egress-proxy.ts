import { lookup } from "node:dns/promises";
import type { EgressPolicy } from "./egress-policy.ts";
import { parseIp } from "./egress-policy.ts";
import type { SandboxConfig } from "./sandbox-config.ts";

export interface EgressProxyOptions {
  readonly host?: string;
  readonly port?: number;
  readonly config?: SandboxConfig;
  readonly policy: EgressPolicy;
  readonly onActivity?: (source: string) => void;
}

export interface EgressProxyInfo {
  readonly host: string;
  readonly port: number;
}

interface ClientState {
  buffer: Buffer;
  pending: Buffer[];
  connecting: boolean;
  established: boolean;
  closed: boolean;
  remote: Bun.Socket<undefined> | null;
}

interface HostPort {
  readonly host: string;
  readonly port: number;
}

function stripBrackets(host: string): string {
  if (host.startsWith("[") && host.endsWith("]")) return host.slice(1, -1);
  return host;
}

function parseHostPort(target: string): HostPort | null {
  let host: string;
  let portText: string;
  if (target.startsWith("[")) {
    const close = target.indexOf("]");
    if (close === -1) return null;
    host = target.slice(1, close);
    const remainder = target.slice(close + 1);
    if (!remainder.startsWith(":")) return null;
    portText = remainder.slice(1);
  } else {
    const colon = target.lastIndexOf(":");
    if (colon <= 0) return null;
    host = target.slice(0, colon);
    portText = target.slice(colon + 1);
  }
  if (host === "" || /\s/.test(host) || !/^\d+$/.test(portText)) return null;
  const port = Number(portText);
  if (!Number.isSafeInteger(port) || port < 1 || port > 65535) return null;
  return { host, port };
}

export class EgressProxy {
  private readonly host: string;
  private readonly port: number;
  private readonly policy: EgressPolicy;
  private readonly onActivity: (source: string) => void;
  private readonly states = new Map<Bun.Socket<undefined>, ClientState>();
  private listener: Bun.TCPSocketListener<undefined> | null = null;
  private boundPort: number;

  constructor(options: EgressProxyOptions) {
    const host = options.host ?? options.config?.controlHost;
    const port = options.port ?? options.config?.egressProxyPort;
    if (host === undefined || port === undefined) {
      throw new Error("EgressProxy requires host and port, or a SandboxConfig");
    }
    if (host !== "127.0.0.1" && host !== "::1") {
      throw new Error(`EgressProxy host must be loopback (127.0.0.1 or ::1), got ${host}`);
    }
    this.host = host;
    this.port = port;
    this.boundPort = port;
    this.policy = options.policy;
    this.onActivity = options.onActivity ?? (() => undefined);
  }

  async start(): Promise<EgressProxyInfo> {
    if (this.listener !== null) return this.info();
    const listener = Bun.listen<undefined>({
      hostname: this.host,
      port: this.port,
      socket: {
        open: (socket) => {
          this.states.set(socket, {
            buffer: Buffer.alloc(0),
            pending: [],
            connecting: false,
            established: false,
            closed: false,
            remote: null,
          });
        },
        data: (socket, data) => {
          this.handleClientData(socket, data);
        },
        close: (socket) => {
          this.handleClientClose(socket);
        },
        error: (socket) => {
          this.handleClientClose(socket);
        },
      },
    });
    this.listener = listener;
    this.boundPort = listener.port;
    return this.info();
  }

  async stop(): Promise<void> {
    const listener = this.listener;
    this.listener = null;
    for (const [socket, state] of this.states) {
      state.closed = true;
      const remote = state.remote;
      state.remote = null;
      if (remote !== null) {
        try {
          remote.end();
        } catch {
          // Socket already closed.
        }
      }
      try {
        socket.end();
      } catch {
        // Socket already closed.
      }
    }
    this.states.clear();
    if (listener !== null) listener.stop(true);
  }

  private info(): EgressProxyInfo {
    return { host: this.host, port: this.boundPort };
  }

  private handleClientClose(socket: Bun.Socket<undefined>): void {
    const state = this.states.get(socket);
    if (state === undefined) return;
    this.states.delete(socket);
    if (state.closed) return;
    state.closed = true;
    const remote = state.remote;
    state.remote = null;
    if (remote !== null) {
      try {
        remote.end();
      } catch {
        // Remote socket already closed.
      }
    }
  }

  private handleClientData(socket: Bun.Socket<undefined>, data: Buffer): void {
    const state = this.states.get(socket);
    if (state === undefined || state.closed) return;
    const chunk = Buffer.from(data);
    if (state.established) {
      const remote = state.remote;
      if (remote !== null) {
        remote.write(chunk);
      } else {
        state.pending.push(chunk);
      }
      return;
    }
    if (state.connecting) {
      state.pending.push(chunk);
      return;
    }
    state.buffer = state.buffer.length === 0 ? chunk : Buffer.concat([state.buffer, chunk]);
    const headerEnd = state.buffer.indexOf("\r\n\r\n");
    if (headerEnd === -1) {
      if (state.buffer.length > 65536) {
        this.reject(socket, state, 431, "Request Header Fields Too Large");
      }
      return;
    }
    const header = state.buffer.subarray(0, headerEnd + 4);
    const rest = state.buffer.subarray(headerEnd + 4);
    state.buffer = Buffer.alloc(0);
    state.connecting = true;
    if (rest.length > 0) state.pending.push(Buffer.from(rest));
    void this.forward(socket, state, header).catch(() => {
      this.reject(socket, state, 502, "Bad Gateway");
    });
  }

  private reject(socket: Bun.Socket<undefined>, state: ClientState, status: number, text: string): void {
    if (state.closed) return;
    state.closed = true;
    this.states.delete(socket);
    const body = `${status} ${text}\n`;
    const response =
      `HTTP/1.1 ${status} ${text}\r\n` +
      "Connection: close\r\n" +
      "Content-Type: text/plain; charset=utf-8\r\n" +
      `Content-Length: ${Buffer.byteLength(body)}\r\n` +
      "\r\n" +
      body;
    try {
      socket.end(response);
    } catch {
      try {
        socket.terminate();
      } catch {
        // Socket already closed.
      }
    }
  }

  private async forward(
    socket: Bun.Socket<undefined>,
    state: ClientState,
    header: Buffer,
  ): Promise<void> {
    const headerText = header.toString("latin1");
    const firstLineEnd = headerText.indexOf("\r\n");
    const requestLine = firstLineEnd === -1 ? headerText : headerText.slice(0, firstLineEnd);
    const parts = requestLine.split(" ");
    const method = parts[0] ?? "";
    const target = parts[1] ?? "";
    const version = parts[2] ?? "HTTP/1.1";
    if (method === "" || target === "" || parts.length < 3) {
      this.reject(socket, state, 400, "Bad Request");
      return;
    }

    const isConnect = method.toUpperCase() === "CONNECT";
    let hostForPolicy: string;
    let dnsHost: string;
    let targetPort: number;
    let httpPath = "";
    let pathAndQuery = "";
    const rewriteRequest = !isConnect;

    if (isConnect) {
      const hostPort = parseHostPort(target);
      if (hostPort === null) {
        this.reject(socket, state, 400, "Bad Request");
        return;
      }
      hostForPolicy = hostPort.host;
      dnsHost = hostPort.host;
      targetPort = hostPort.port;
    } else {
      const urlDecision = this.policy.checkUrl(target);
      if (!urlDecision.allowed) {
        this.reject(socket, state, 403, "Forbidden");
        return;
      }
      let url: URL;
      try {
        url = new URL(target);
      } catch {
        this.reject(socket, state, 403, "Forbidden");
        return;
      }
      hostForPolicy = url.hostname;
      dnsHost = stripBrackets(url.hostname);
      targetPort =
        url.port !== "" ? Number(url.port) : url.protocol === "https:" ? 443 : 80;
      if (!Number.isSafeInteger(targetPort) || targetPort < 1 || targetPort > 65535) {
        this.reject(socket, state, 403, "Forbidden");
        return;
      }
      httpPath = url.pathname === "" ? "/" : url.pathname;
      pathAndQuery = `${httpPath}${url.search}`;
    }

    const hostDecision = this.policy.checkHost(hostForPolicy);
    if (!hostDecision.allowed) {
      this.reject(socket, state, 403, "Forbidden");
      return;
    }

    let resolvedIps: string[];
    const literal = parseIp(dnsHost);
    if (literal !== null) {
      resolvedIps = [literal.normalized];
    } else {
      try {
        const entries = await lookup(dnsHost, { all: true });
        resolvedIps = entries.map((entry) => entry.address);
      } catch {
        this.reject(socket, state, 403, "Forbidden");
        return;
      }
    }
    if (state.closed) return;

    const resolvedDecision = this.policy.checkResolvedHost(hostForPolicy, resolvedIps);
    const resolvedIp = resolvedIps[0];
    if (!resolvedDecision.allowed || resolvedIp === undefined) {
      this.reject(socket, state, 403, "Forbidden");
      return;
    }

    let remote: Bun.Socket<undefined>;
    try {
      remote = await Bun.connect<undefined>({
        hostname: resolvedIp,
        port: targetPort,
        socket: {
          open: (remoteSocket) => {
            state.remote = remoteSocket;
          },
          data: (_remoteSocket, chunk) => {
            if (state.closed) return;
            try {
              socket.write(chunk);
            } catch {
              // Client socket closed.
            }
          },
          close: () => {
            if (!state.closed) {
              state.closed = true;
              this.states.delete(socket);
              try {
                socket.end();
              } catch {
                // Client socket already closed.
              }
            }
          },
          error: () => {
            if (!state.closed) {
              state.closed = true;
              this.states.delete(socket);
              try {
                socket.terminate();
              } catch {
                // Client socket already closed.
              }
            }
          },
        },
      });
    } catch {
      this.reject(socket, state, 502, "Bad Gateway");
      return;
    }

    if (state.closed) {
      try {
        remote.end();
      } catch {
        // Remote socket already closed.
      }
      return;
    }
    state.remote = remote;
    state.established = true;
    this.onActivity("egress_proxy");

    if (isConnect) {
      socket.write("HTTP/1.1 200 Connection Established\r\n\r\n");
    } else if (rewriteRequest) {
      const requestHeaders = headerText
        .split("\r\n")
        .slice(1)
        .filter((line) => line !== "" && !/^(?:proxy-connection|connection):/i.test(line));
      const forwardedHead = requestHeaders.length > 0
        ? `${requestHeaders.join("\r\n")}\r\nConnection: close\r\n\r\n`
        : "Connection: close\r\n\r\n";
      remote.write(`${method} ${pathAndQuery} ${version}\r\n${forwardedHead}`);
    }
    for (const pending of state.pending) {
      if (pending.length > 0) remote.write(pending);
    }
    state.pending = [];
  }
}
