import type { ProviderDriver, ProviderInfo } from "./types.ts";

export class ProviderRegistry {
  private readonly drivers = new Map<string, ProviderDriver>();
  private readonly configIds = new Set<string>();

  constructor(drivers: readonly ProviderDriver[]) {
    for (const driver of drivers) {
      if (this.drivers.has(driver.id)) {
        throw new Error(`Duplicate provider id "${driver.id}".`);
      }
      this.drivers.set(driver.id, driver);
      this.configIds.add(driver.id);
    }
  }

  setManaged(driver: ProviderDriver): void {
    if (this.configIds.has(driver.id)) {
      throw new Error(`Provider "${driver.id}" is set in the server's configuration.`);
    }
    this.drivers.set(driver.id, driver);
  }

  removeManaged(id: string): void {
    if (this.configIds.has(id)) return;
    this.drivers.delete(id);
  }

  isConfig(id: string): boolean {
    return this.configIds.has(id);
  }

  get(id: string): ProviderDriver | undefined {
    return this.drivers.get(id);
  }

  ids(): string[] {
    return [...this.drivers.keys()];
  }

  describe(): Array<{ id: string } & Partial<ProviderInfo>> {
    const out: Array<{ id: string } & Partial<ProviderInfo>> = [];
    for (const [id, driver] of this.drivers) {
      if (driver.describe === undefined) {
        out.push({ id });
      } else {
        out.push({ id, ...driver.describe() });
      }
    }
    return out;
  }

  isAvailable(id: string): boolean {
    const driver = this.drivers.get(id);
    if (driver === undefined) return false;
    if (driver.describe === undefined) return true;
    return driver.describe().available;
  }
}
