import type { TurnEvent } from "../turns/events.ts";

export interface TurnStreamOptions {
  readonly pingIntervalMs?: number | undefined;
  readonly onCancel?: (() => void) | undefined;
}

export interface TurnStream {
  readonly response: Response;
  emit(event: TurnEvent): void;
  dispose(): void;
}

const DEFAULT_PING_INTERVAL_MS = 15_000;

/**
 * A Server-Sent Events response for one turn. Each event carries an incrementing
 * id, its type as the event name and a one-line JSON payload that repeats the
 * type. A `: ping` comment keeps proxies awake; the stream closes after
 * turn.completed or turn.failed.
 */
export function createTurnStream(options: TurnStreamOptions = {}): TurnStream {
  const encoder = new TextEncoder();
  const pingIntervalMs = options.pingIntervalMs ?? DEFAULT_PING_INTERVAL_MS;
  let controller: ReadableStreamDefaultController<Uint8Array> | null = null;
  let closed = false;
  let nextId = 1;
  let pingTimer: ReturnType<typeof setInterval> | undefined;

  const clearPing = (): void => {
    if (pingTimer !== undefined) {
      clearInterval(pingTimer);
      pingTimer = undefined;
    }
  };

  const close = (): void => {
    if (closed) return;
    closed = true;
    clearPing();
    try {
      controller?.close();
    } catch {
      // The stream was already closed or errored.
    }
  };

  const stream = new ReadableStream<Uint8Array>({
    start(c) {
      controller = c;
    },
    cancel() {
      closed = true;
      clearPing();
      options.onCancel?.();
    },
  });

  pingTimer = setInterval(() => {
    if (closed) return;
    try {
      controller?.enqueue(encoder.encode(": ping\n\n"));
    } catch {
      close();
    }
  }, pingIntervalMs);

  const emit = (event: TurnEvent): void => {
    if (closed) return;
    const line = `id: ${nextId}\nevent: ${event.type}\ndata: ${JSON.stringify(event)}\n\n`;
    nextId += 1;
    try {
      controller?.enqueue(encoder.encode(line));
    } catch {
      close();
      return;
    }
    if (event.type === "turn.completed" || event.type === "turn.failed") {
      close();
    }
  };

  const response = new Response(stream, {
    status: 200,
    headers: {
      "Content-Type": "text/event-stream; charset=utf-8",
      "Cache-Control": "no-store",
      "X-Accel-Buffering": "no",
    },
  });

  return { response, emit, dispose: close };
}
