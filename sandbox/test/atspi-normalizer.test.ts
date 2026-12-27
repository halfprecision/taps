import { describe, expect, test } from "bun:test";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  estimateTokenCount,
  formatSnapshotCompact,
  normalizeAtSpiTree,
  normalizeRole,
  type RawAtSpiNode,
} from "../bench/atspi-normalizer.ts";

const FIXTURE_NAMES = [
  "01-form.html",
  "02-dropdown.html",
  "03-modal.html",
  "04-spa-list.html",
  "05-shadow-aria.html",
] as const;

describe("normalizeRole", () => {
  test("maps raw AT-SPI roles to normalized roles", () => {
    expect(normalizeRole("push button")).toBe("button");
    expect(normalizeRole("Push Button")).toBe("button");
    expect(normalizeRole("entry")).toBe("textbox");
    expect(normalizeRole("text")).toBe("textbox");
    expect(normalizeRole("password text")).toBe("password");
    expect(normalizeRole("combo box")).toBe("combobox");
    expect(normalizeRole("check box")).toBe("checkbox");
    expect(normalizeRole("radio button")).toBe("radio");
    expect(normalizeRole("menu item")).toBe("menuitem");
    expect(normalizeRole("page tab")).toBe("tab");
    expect(normalizeRole("list item")).toBe("listitem");
    expect(normalizeRole("toggle button")).toBe("switch");
    expect(normalizeRole("spin button")).toBe("spinbutton");
    expect(normalizeRole("slider")).toBe("slider");
    expect(normalizeRole("link")).toBe("link");
    expect(normalizeRole("dialog")).toBe("dialog");
    expect(normalizeRole("alert")).toBe("dialog");
    expect(normalizeRole("heading")).toBe("heading");
    expect(normalizeRole("status bar")).toBe("status");
    expect(normalizeRole("statusbar")).toBe("status");
    expect(normalizeRole("status")).toBe("status");
    expect(normalizeRole("search box")).toBe("textbox");
    expect(normalizeRole("searchbox")).toBe("textbox");
    expect(normalizeRole("panel")).toBe("panel");
  });
});

describe("normalizeAtSpiTree", () => {
  const rawTree: RawAtSpiNode = {
    role: "frame",
    name: "Root",
    bounds: { x: 0, y: 0, width: 0, height: 0 },
    states: ["visible"],
    children: [
      {
        role: "panel",
        name: "wrapper",
        bounds: { x: 0, y: 0, width: 200, height: 200 },
        states: ["visible"],
        children: [
          {
            role: "push button",
            name: "Submit",
            bounds: { x: 100, y: 200, width: 81, height: 33 },
            states: ["visible", "enabled", "focusable", "showing", "enabled"],
          },
          {
            role: "entry",
            name: "  Long field name here  ",
            value: " value text ",
            bounds: { x: 10, y: 20, width: 50, height: 10 },
            states: ["showing", "editable", "visible"],
          },
          {
            role: "label",
            name: "Visible label",
            bounds: { x: 0, y: 0, width: 50, height: 10 },
            states: ["visible"],
          },
          {
            role: "push button",
            name: "Hidden",
            bounds: { x: 0, y: 0, width: 10, height: 10 },
            states: ["enabled", "focusable"],
          },
          {
            role: "push button",
            name: "Zero width",
            bounds: { x: 0, y: 0, width: 0, height: 10 },
            states: ["visible"],
          },
          {
            role: "push button",
            name: "Negative",
            bounds: { x: 0, y: 0, width: 10, height: -2 },
            states: ["visible"],
          },
          {
            role: "heading",
            name: "   ",
            bounds: { x: 0, y: 0, width: 50, height: 10 },
            states: ["visible"],
          },
          {
            role: "alert",
            name: "Saved",
            bounds: { x: 0, y: 0, width: 30, height: 10 },
            states: ["visible"],
          },
          {
            role: "heading",
            name: "Title",
            bounds: { x: 0, y: 0, width: 30, height: 10 },
            states: ["visible"],
          },
          {
            role: "dialog",
            name: "Modal",
            bounds: { x: 0, y: 0, width: 30, height: 10 },
            states: ["visible", "hidden"],
          },
          {
            role: "document web",
            bounds: { x: 0, y: 0, width: 100, height: 100 },
            states: ["visible"],
            children: [
              {
                role: "link",
                name: "Deep link",
                bounds: { x: 1, y: 2, width: 3, height: 4 },
                states: ["visible"],
              },
            ],
          },
        ],
      },
    ],
  };

  test("extracts interactive nodes through wrappers with normalized fields", () => {
    const snapshot = normalizeAtSpiTree(rawTree, {
      app: "chromium",
      capturedAt: "2026-01-02T03:04:05.000Z",
      maxNameLength: 8,
      maxValueLength: 5,
    });
    expect(snapshot.version).toBe(1);
    expect(snapshot.app).toBe("chromium");
    expect(snapshot.capturedAt).toBe("2026-01-02T03:04:05.000Z");
    expect(snapshot.nodes.map((node) => node.id)).toEqual(["n1", "n2", "n3", "n4", "n5"]);
    expect(snapshot.nodes.map((node) => node.role)).toEqual([
      "button",
      "textbox",
      "dialog",
      "heading",
      "link",
    ]);

    const button = snapshot.nodes[0];
    expect(button).toBeDefined();
    if (button !== undefined) {
      expect(button.name).toBe("Submit");
      expect(button.bounds).toEqual({ x: 100, y: 200, width: 81, height: 33 });
      expect(button.center).toEqual({ x: 141, y: 217 });
      expect(button.states).toEqual(["enabled", "focusable", "showing", "visible"]);
    }

    const textbox = snapshot.nodes[1];
    expect(textbox).toBeDefined();
    if (textbox !== undefined) {
      expect(textbox.name).toBe("Long fie");
      expect(textbox.value).toBe("value");
    }

    const dialog = snapshot.nodes[2];
    expect(dialog?.name).toBe("Saved");
    expect(snapshot.nodes[3]?.name).toBe("Title");
    expect(snapshot.nodes[4]?.name).toBe("Deep lin");
  });

  test("requireVisible false keeps nodes missing visible/showing but still drops explicit hidden", () => {
    const tree: RawAtSpiNode = {
      role: "panel",
      bounds: { x: 0, y: 0, width: 100, height: 100 },
      children: [
        {
          role: "push button",
          name: "No visible state",
          bounds: { x: 0, y: 0, width: 10, height: 10 },
          states: ["enabled"],
        },
        {
          role: "push button",
          name: "Explicit hidden",
          bounds: { x: 0, y: 0, width: 10, height: 10 },
          states: ["hidden", "enabled"],
        },
        {
          role: "push button",
          name: "No states",
          bounds: { x: 0, y: 0, width: 10, height: 10 },
        },
      ],
    };
    const strictSnapshot = normalizeAtSpiTree(tree);
    expect(strictSnapshot.nodes.map((node) => node.name)).toEqual(["No states"]);
    const relaxed = normalizeAtSpiTree(tree, { requireVisible: false });
    expect(relaxed.nodes.map((node) => node.name)).toEqual(["No visible state", "No states"]);
  });

  test("retains status nodes only when name or value is populated", () => {
    const tree: RawAtSpiNode = {
      role: "panel",
      bounds: { x: 0, y: 0, width: 100, height: 100 },
      states: ["visible"],
      children: [
        {
          role: "status bar",
          name: "Ready",
          bounds: { x: 0, y: 0, width: 20, height: 10 },
          states: ["visible"],
        },
        {
          role: "statusbar",
          value: "Saved",
          bounds: { x: 0, y: 10, width: 20, height: 10 },
          states: ["visible"],
        },
        {
          role: "status",
          name: "   ",
          value: "   ",
          bounds: { x: 0, y: 20, width: 20, height: 10 },
          states: ["visible"],
        },
        {
          role: "search box",
          name: "Filter items",
          bounds: { x: 0, y: 30, width: 20, height: 10 },
          states: ["visible"],
        },
        {
          role: "searchbox",
          name: "Search",
          bounds: { x: 0, y: 40, width: 20, height: 10 },
          states: ["visible"],
        },
      ],
    };
    const snapshot = normalizeAtSpiTree(tree);
    expect(snapshot.nodes.map((node) => node.role)).toEqual([
      "status",
      "status",
      "textbox",
      "textbox",
    ]);
    expect(snapshot.nodes.map((node) => node.name)).toEqual([
      "Ready",
      "",
      "Filter items",
      "Search",
    ]);
    expect(snapshot.nodes[1]?.value).toBe("Saved");
  });

  test("enforces maxDepth and maxNodes deterministically", () => {
    const tree: RawAtSpiNode = {
      role: "frame",
      bounds: { x: 0, y: 0, width: 100, height: 100 },
      states: ["visible"],
      children: [
        {
          role: "panel",
          bounds: { x: 0, y: 0, width: 50, height: 50 },
          states: ["visible"],
          children: [
            {
              role: "push button",
              name: "One",
              bounds: { x: 0, y: 0, width: 10, height: 10 },
              states: ["visible"],
            },
            {
              role: "push button",
              name: "Two",
              bounds: { x: 10, y: 10, width: 10, height: 10 },
              states: ["visible"],
            },
            {
              role: "push button",
              name: "Three",
              bounds: { x: 20, y: 20, width: 10, height: 10 },
              states: ["visible"],
            },
          ],
        },
      ],
    };

    expect(normalizeAtSpiTree(tree, { maxDepth: 0 }).nodes).toEqual([]);
    expect(normalizeAtSpiTree(tree, { maxDepth: 1 }).nodes).toEqual([]);
    expect(
      normalizeAtSpiTree(tree, { maxDepth: 2, maxNodes: 2 }).nodes.map((node) => node.name),
    ).toEqual(["One", "Two"]);
    expect(
      normalizeAtSpiTree(tree, { maxDepth: 2, maxNodes: 2 }).nodes.map((node) => node.id),
    ).toEqual(["n1", "n2"]);
    expect(
      normalizeAtSpiTree(tree, { maxDepth: 2 }).nodes.map((node) => node.name),
    ).toEqual(["One", "Two", "Three"]);
  });

  test("formats compact snapshots and estimates tokens", () => {
    const snapshot = normalizeAtSpiTree(rawTree, {
      app: "chromium",
      capturedAt: "2026-01-02T03:04:05.000Z",
    });
    const compact = formatSnapshotCompact(snapshot);
    const lines = compact.split("\n");
    expect(lines.length).toBe(snapshot.nodes.length);
    expect(lines[0]).toContain("n1 button \"Submit\"");
    expect(lines[0]).toContain("center=[141,217]");
    expect(lines[0]).toContain("states=enabled,focusable,showing,visible");
    expect(compact).toContain("n2 textbox \"Long field name here\"");
    expect(compact).toContain("value=\"value text\"");

    expect(estimateTokenCount("")).toBe(0);
    expect(estimateTokenCount("1234")).toBe(1);
    expect(estimateTokenCount("12345")).toBe(2);
    expect(estimateTokenCount(compact)).toBe(Math.ceil(compact.length / 4));
  });
});

describe("benchmark fixtures", () => {
  const fixtureDir = join(import.meta.dir, "..", "bench", "fixtures");

  test("all five fixtures exist and contain no external URLs", () => {
    for (const name of FIXTURE_NAMES) {
      const path = join(fixtureDir, name);
      expect(existsSync(path)).toBe(true);
      const html = readFileSync(path, "utf8");
      expect(html.trim().length).toBeGreaterThan(0);
      expect(html).not.toContain("http://");
      expect(html).not.toContain("https://");
    }
  });
});

describe("atspi-dump.py", () => {
  const scriptPath = join(import.meta.dir, "..", "bench", "atspi-dump.py");

  test("normalizes a raw AT-SPI tree JSON fixture end-to-end", () => {
    const tempDir = mkdtempSync(join(tmpdir(), "taps-atspi-"));
    try {
      const rawPath = join(tempDir, "raw-tree.json");
      const raw = {
        root: {
          role: "application",
          name: "testapp",
          bounds: { x: 0, y: 0, width: 0, height: 0 },
          states: ["visible"],
          children: [
            {
              role: "push button",
              name: "Click me",
              bounds: { x: 10, y: 20, width: 40, height: 20 },
              states: ["visible", "enabled", "showing", "focusable", "showing"],
            },
            {
              role: "entry",
              name: "Skipped",
              bounds: { x: 0, y: 0, width: 20, height: 10 },
              states: ["enabled", "editable"],
            },
            {
              role: "push button",
              name: "Zero size",
              bounds: { x: 0, y: 0, width: 0, height: 10 },
              states: ["visible"],
            },
          ],
        },
      };
      writeFileSync(rawPath, JSON.stringify(raw));
      const result = Bun.spawnSync([
        "python3",
        scriptPath,
        "--from-json",
        rawPath,
        "--app",
        "testapp",
        "--max-nodes",
        "10",
      ]);
      expect(result.exitCode).toBe(0);
      const stdout = result.stdout.toString();
      const parsed = JSON.parse(stdout) as {
        version: number;
        capturedAt: string;
        app: string;
        nodes: Array<{
          id: string;
          role: string;
          name: string;
          bounds: { x: number; y: number; width: number; height: number };
          center: { x: number; y: number };
          states: string[];
        }>;
      };
      expect(parsed.version).toBe(1);
      expect(parsed.app).toBe("testapp");
      expect(typeof parsed.capturedAt).toBe("string");
      expect(parsed.nodes.length).toBe(1);
      expect(parsed.nodes[0]?.id).toBe("n1");
      expect(parsed.nodes[0]?.role).toBe("button");
      expect(parsed.nodes[0]?.name).toBe("Click me");
      expect(parsed.nodes[0]?.bounds).toEqual({ x: 10, y: 20, width: 40, height: 20 });
      expect(parsed.nodes[0]?.center).toEqual({ x: 30, y: 30 });
      expect(parsed.nodes[0]?.states).toEqual(["enabled", "focusable", "showing", "visible"]);
    } finally {
      rmSync(tempDir, { recursive: true, force: true });
    }
  });

  test("status node normalization matches the TypeScript normalizer", () => {
    const tempDir = mkdtempSync(join(tmpdir(), "taps-atspi-"));
    try {
      const rawPath = join(tempDir, "status-tree.json");
      const rawTree = {
        role: "application",
        name: "testapp",
        bounds: { x: 0, y: 0, width: 100, height: 100 },
        states: ["visible"],
        children: [
          {
            role: "status bar",
            name: "Ready",
            value: "",
            bounds: { x: 0, y: 0, width: 20, height: 10 },
            states: ["visible"],
          },
          {
            role: "statusbar",
            name: "",
            value: " Saved ",
            bounds: { x: 0, y: 10, width: 20, height: 10 },
            states: ["visible"],
          },
          {
            role: "status",
            name: "",
            value: "",
            bounds: { x: 0, y: 20, width: 20, height: 10 },
            states: ["visible"],
          },
          {
            role: "search box",
            name: "Filter items",
            bounds: { x: 0, y: 30, width: 20, height: 10 },
            states: ["visible"],
          },
        ],
      };
      writeFileSync(rawPath, JSON.stringify(rawTree));
      const result = Bun.spawnSync(["python3", scriptPath, "--from-json", rawPath]);
      expect(result.exitCode).toBe(0);
      const fromPython = JSON.parse(result.stdout.toString()) as {
        nodes: Array<{ role: string; name: string; value?: string }>;
      };
      const fromTypeScript = normalizeAtSpiTree(rawTree as RawAtSpiNode, {
        capturedAt: "fixed",
      });
      expect(
        fromPython.nodes.map((node) => [node.role, node.name, node.value ?? undefined]),
      ).toEqual(
        fromTypeScript.nodes.map((node) => [node.role, node.name, node.value ?? undefined]),
      );
      expect(fromPython.nodes.map((node) => node.role)).toEqual(["status", "status", "textbox"]);
    } finally {
      rmSync(tempDir, { recursive: true, force: true });
    }
  });

  test("pretty mode emits indented JSON and bad files fail non-zero", () => {
    const tempDir = mkdtempSync(join(tmpdir(), "taps-atspi-"));
    try {
      const rawPath = join(tempDir, "raw.json");
      writeFileSync(
        rawPath,
        JSON.stringify({
          role: "alert",
          name: "Saved",
          bounds: { x: 5, y: 5, width: 10, height: 10 },
          states: ["visible"],
        }),
      );
      const pretty = Bun.spawnSync(["python3", scriptPath, "--from-json", rawPath, "--pretty"]);
      expect(pretty.exitCode).toBe(0);
      const text = pretty.stdout.toString();
      expect(text).toContain("\n");
      const parsed = JSON.parse(text) as { nodes: Array<{ role: string }> };
      expect(parsed.nodes[0]?.role).toBe("dialog");

      const bad = Bun.spawnSync(["python3", scriptPath, "--from-json", join(tempDir, "missing.json")]);
      expect(bad.exitCode).not.toBe(0);
      expect(bad.stderr.toString().length).toBeGreaterThan(0);
    } finally {
      rmSync(tempDir, { recursive: true, force: true });
    }
  });
});
