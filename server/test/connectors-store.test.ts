import { describe, expect, test } from "bun:test";
import { openDatabase } from "../src/db/database.ts";
import {
  getConnector,
  insertConnector,
  listConnectors,
  removeConnector,
  storedConnector,
  updateConnector,
} from "../src/store/connectors.ts";

describe("connector store", () => {
  test("inserts, reads and lists both transports oldest first", () => {
    const db = openDatabase(":memory:");
    try {
      const http = insertConnector(db, {
        id: "notes",
        name: "Notes",
        transport: "streamable-http",
        url: "https://mcp.example.com/mcp",
        headers: Object.fromEntries([
          ["Authorization", "Bearer token"],
          ["__proto__", "safe"],
        ]),
        enabled: true,
      });
      const stdio = insertConnector(db, {
        id: "files",
        name: "Files",
        transport: "stdio",
        command: "/usr/bin/files-mcp",
        args: ["--read-only", ""],
        env: { FILES_TOKEN: "secret" },
        enabled: false,
      });
      expect(http.transport).toBe("streamable-http");
      expect(stdio.transport).toBe("stdio");
      expect(http.createdAt).toBe(http.updatedAt);
      expect(stdio.createdAt).toBe(stdio.updatedAt);
      expect(getConnector(db, "notes")).toEqual(http);
      expect(getConnector(db, "files")).toEqual(stdio);
      expect(getConnector(db, "missing")).toBeNull();
      expect(listConnectors(db).map((row) => row.id)).toEqual(["notes", "files"]);
      const storedHttp = getConnector(db, "notes");
      if (storedHttp?.transport !== "streamable-http") throw new Error("expected http");
      expect(Object.prototype.hasOwnProperty.call(storedHttp.headers, "__proto__")).toBe(true);
      expect(storedHttp.headers["__proto__"]).toBe("safe");
      expect(storedHttp.headers["Authorization"]).toBe("Bearer token");
      const storedStdio = getConnector(db, "files");
      if (storedStdio?.transport !== "stdio") throw new Error("expected stdio");
      expect(storedStdio.args).toEqual(["--read-only", ""]);
      expect(storedStdio.env).toEqual({ FILES_TOKEN: "secret" });
      expect("passEnv" in storedStdio).toBe(false);
      const columns = db.query<{ name: string }, []>("PRAGMA table_info(mcp_connectors)").all().map((row) => row.name);
      expect(columns).not.toContain("pass_env");
    } finally {
      db.close();
    }
  });

  test("updates fields per transport and removes rows", () => {
    const db = openDatabase(":memory:");
    try {
      insertConnector(db, {
        id: "web",
        name: "Web",
        transport: "streamable-http",
        url: "https://one.example.com/mcp",
        headers: { "X-One": "1" },
      });
      insertConnector(db, {
        id: "local",
        name: "Local",
        transport: "stdio",
        command: "mcp",
        args: [],
        env: {},
      });
      const updatedHttp = updateConnector(db, "web", {
        name: "Renamed",
        url: "https://two.example.com/mcp",
        headers: { "X-Two": "2" },
        enabled: false,
      });
      expect(updatedHttp).toMatchObject({
        id: "web",
        name: "Renamed",
        transport: "streamable-http",
        url: "https://two.example.com/mcp",
        headers: { "X-Two": "2" },
        enabled: false,
      });
      expect(getConnector(db, "web")).toEqual(updatedHttp);
      expect(updatedHttp?.updatedAt).toBeString();
      const updatedStdio = updateConnector(db, "local", {
        command: "/opt/mcp",
        args: ["a", "b"],
        env: { TOKEN: "value" },
      });
      expect(updatedStdio).toMatchObject({
        id: "local",
        transport: "stdio",
        command: "/opt/mcp",
        args: ["a", "b"],
        env: { TOKEN: "value" },
      });
      expect(updateConnector(db, "missing", { name: "Nope" })).toBeNull();
      expect(removeConnector(db, "web")).toBe(true);
      expect(removeConnector(db, "web")).toBe(false);
      expect(getConnector(db, "web")).toBeNull();
      expect(listConnectors(db).map((row) => row.id)).toEqual(["local"]);
      const row = getConnector(db, "local");
      if (row === null) throw new Error("missing row");
      const stripped = storedConnector(row);
      expect(stripped).toEqual({
        id: "local",
        name: "Local",
        enabled: true,
        transport: "stdio",
        command: "/opt/mcp",
        args: ["a", "b"],
        env: { TOKEN: "value" },
      });
      expect("createdAt" in stripped).toBe(false);
      expect("passEnv" in stripped).toBe(false);
    } finally {
      db.close();
    }
  });
});
