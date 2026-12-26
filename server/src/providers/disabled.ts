import { ProviderError, type ProviderDriver, type ProviderEvent, type ProviderInfo, type ProviderRequest } from "./types.ts";

export type DescribedDriver = ProviderDriver & { describe(): ProviderInfo };

export class DisabledDriver implements DescribedDriver {
  readonly id: string;
  readonly preset?: string | null;
  private readonly inner: DescribedDriver;

  constructor(inner: DescribedDriver) {
    this.id = inner.id;
    this.inner = inner;
    if (inner.preset !== undefined) this.preset = inner.preset;
  }

  describe(): ProviderInfo {
    return { ...this.inner.describe(), available: false };
  }

  stream(_request: ProviderRequest, _signal: AbortSignal): AsyncIterable<ProviderEvent> {
    const error = new ProviderError("provider_rejected", "This provider is turned off.");
    return {
      [Symbol.asyncIterator](): AsyncIterator<ProviderEvent> {
        let done = false;
        return {
          next(): Promise<IteratorResult<ProviderEvent>> {
            if (done) return Promise.resolve({ value: undefined, done: true });
            done = true;
            return Promise.reject(error);
          },
          return(): Promise<IteratorResult<ProviderEvent>> {
            done = true;
            return Promise.resolve({ value: undefined, done: true });
          },
        };
      },
    };
  }
}
