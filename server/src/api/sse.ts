import type { TurnEvent } from "../turns/events.ts";

export interface EventStreamOptions<E extends { type: string }> {
  readonly pingIntervalMs?: number | undefined;
  readonly onCancel?: (() => void) | undefined;
  readonly isLast: (event: E) => boolean;
  readonly onClose?: (() => void) | undefined;
  readonly openComment?: string | undefined;
}

export interface EventStream<E extends { type: string }> {
  readonly response: Response;
  emit(event: E): void;
  dispose(): void;
}

export interface TurnStreamOptions {
  readonly pingIntervalMs?: number | undefined;
  readonly onCancel?: (() => void) | undefined;
  readonly onClose?: (() => void) | undefined;
}

export type TurnStream = EventStream<TurnEvent>;

const DEFAULT_PING_INTERVAL_MS = 15_000;

/**
 * A Server-Sent Events response. Each event carries an incrementing id, its
 * type as the event name and a one-line JSON payload that repeats the type.
 * A `: ping` comment keeps proxies awake. `onClose` runs once however the
 * stream ends.
 */
export function createEventStream<E extends { type: string }>(options: EventStreamOptions<E>): EventStream<E> {
  const encoder = new TextEncoder();
  const pingIntervalMs = options.pingIntervalMs ?? DEFAULT_PING_INTERVAL_MS;
  let controller: ReadableStreamDefaultController<Uint8Array> | null = null;
  let closed = false;
  let closeNotified = false;
  let nextId = 1;
  let pingTimer: ReturnType<typeof setInterval> | undefined;

  const clearPing = (): void => {
    if (pingTimer !== undefined) {
      clearInterval(pingTimer);
      pingTimer = undefined;
    }
  };

  const notifyClose = (): void => {
    if (closeNotified) return;
    closeNotified = true;
    try {
      options.onClose?.();
    } catch {
      // A broken callback must not break the stream.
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
    notifyClose();
  };

  const stream = new ReadableStream<Uint8Array>({
    start(c) {
      controller = c;
      if (options.openComment !== undefined) {
        try {
          c.enqueue(encoder.encode(`: ${options.openComment}\n\n`));
        } catch {
          close();
        }
      }
    },
    cancel() {
      const wasClosed = closed;
      closed = true;
      clearPing();
      try {
        options.onCancel?.();
      } catch {
        // A broken callback must not break the stream.
      }
      if (!wasClosed) notifyClose();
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
  if (closed) clearPing();

  const emit = (event: E): void => {
    if (closed) return;
    const line = `id: ${nextId}\nevent: ${event.type}\ndata: ${JSON.stringify(event)}\n\n`;
    nextId += 1;
    try {
      controller?.enqueue(encoder.encode(line));
    } catch {
      close();
      return;
    }
    if (options.isLast(event)) close();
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

/** A Server-Sent Events response for one turn, closed after turn.completed or turn.failed. */
export function createTurnStream(options: TurnStreamOptions = {}): TurnStream {
  return createEventStream<TurnEvent>({
    pingIntervalMs: options.pingIntervalMs,
    onCancel: options.onCancel,
    onClose: options.onClose,
    isLast: (event) => event.type === "turn.completed" || event.type === "turn.failed",
  });
}
