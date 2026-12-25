import type { ProviderDriver } from "./types.ts";

export class ProviderRegistry {
  private readonly drivers = new Map<string, ProviderDriver>();

  constructor(drivers: readonly ProviderDriver[]) {
    for (const driver of drivers) {
      if (this.drivers.has(driver.id)) {
        throw new Error(`Duplicate provider id "${driver.id}".`);
      }
      this.drivers.set(driver.id, driver);
    }
  }

  get(id: string): ProviderDriver | undefined {
    return this.drivers.get(id);
  }

  ids(): string[] {
    return [...this.drivers.keys()];
  }
}
