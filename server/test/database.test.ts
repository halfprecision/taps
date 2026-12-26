import { describe, expect, test } from "bun:test";
import { chmodSync, existsSync, mkdtempSync, rmSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { SCHEMA_VERSION, openDatabase, schemaVersion } from "../src/db/database.ts";

function mode(path: string): number {
  return statSync(path).mode & 0o777;
}

describe("openDatabase", () => {
  test("creates the schema and records its version", () => {
    const db = openDatabase(":memory:");
    expect(schemaVersion(db)).toBe(SCHEMA_VERSION);
    db.close();
  });

  test("has FTS5 available", () => {
    const db = openDatabase(":memory:");
    db.run("CREATE VIRTUAL TABLE probe USING fts5(body)");
    db.run("INSERT INTO probe (body) VALUES ('hello taps')");
    const hits = db.query<{ body: string }, []>("SELECT body FROM probe WHERE probe MATCH 'taps'").all();
    expect(hits).toEqual([{ body: "hello taps" }]);
    db.close();
  });

  test("migrating an existing file twice is a no-op", () => {
    const dir = mkdtempSync(join(tmpdir(), "taps-db-"));
    try {
      const path = join(dir, "nested", "taps.sqlite");
      const first = openDatabase(path);
      first.close();
      const second = openDatabase(path);
      expect(schemaVersion(second)).toBe(SCHEMA_VERSION);
      const count = second.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM schema_migrations").get();
      expect(count?.n).toBe(1);
      second.close();
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  test("new and existing database files become private 0600", () => {
    const dir = mkdtempSync(join(tmpdir(), "taps-db-"));
    try {
      const path = join(dir, "taps.sqlite");
      const fresh = openDatabase(path);
      fresh.run("CREATE TABLE probe (id INTEGER)");
      fresh.close();
      expect(mode(path)).toBe(0o600);
      for (const sidecar of [`${path}-wal`, `${path}-shm`]) {
        if (existsSync(sidecar)) expect(mode(sidecar)).toBe(0o600);
      }

      chmodSync(path, 0o644);
      const reopened = openDatabase(path);
      reopened.close();
      expect(mode(path)).toBe(0o600);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });
});
