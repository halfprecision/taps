import { describe, expect, test } from "bun:test";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { SCHEMA_VERSION, openDatabase, schemaVersion } from "../src/db/database.ts";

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
});
