import { describe, expect, test } from "bun:test";
import {
  findNode,
  hasStatusContaining,
  nodeText,
  verifyFixtureEndState,
} from "../bench/live-driver.ts";
import type { AtSpiSnapshot, NormalizedNode } from "../bench/atspi-normalizer.ts";
import {
  renderMarkdownReport,
  summarizeResults,
  type BenchmarkReport,
  type TaskResult,
} from "../bench/tasks.ts";

interface NodeOptions {
  readonly id?: string;
  readonly value?: string;
  readonly states?: readonly string[];
  readonly bounds?: { readonly x: number; readonly y: number; readonly width: number; readonly height: number };
}

function makeNode(role: string, name: string, options: NodeOptions = {}): NormalizedNode {
  const bounds = options.bounds ?? { x: 10, y: 10, width: 100, height: 30 };
  const node: NormalizedNode = {
    id: options.id ?? "n1",
    role,
    name,
    ...(options.value !== undefined ? { value: options.value } : {}),
    bounds,
    center: {
      x: Math.round(bounds.x + bounds.width / 2),
      y: Math.round(bounds.y + bounds.height / 2),
    },
    states: options.states ?? ["visible"],
  };
  return node;
}

function makeSnapshot(nodes: readonly NormalizedNode[]): AtSpiSnapshot {
  return {
    version: 1,
    capturedAt: "2026-01-02T03:04:05.000Z",
    app: "chromium",
    nodes,
  };
}

describe("findNode", () => {
  const snapshot = makeSnapshot([
    makeNode("button", "Submit", { id: "n1", states: ["visible", "enabled"] }),
    makeNode("textbox", "Full name", { id: "n2", value: "Ada", states: ["visible", "editable"] }),
    makeNode("status", "Saved", { id: "n3", value: "done" }),
    makeNode("option", "Pro", { id: "n4" }),
  ]);

  test("matches by role string or array, name, includes, and states", () => {
    expect(findNode(snapshot, { role: "button", name: "Submit" })?.id).toBe("n1");
    expect(findNode(snapshot, { role: ["checkbox", "button"], name: "Submit" })?.id).toBe("n1");
    expect(findNode(snapshot, { role: ["switch"], name: "Submit" })).toBeUndefined();
    expect(findNode(snapshot, { nameIncludes: "Sub" })?.id).toBe("n1");
    expect(findNode(snapshot, { valueIncludes: "Ad" })?.id).toBe("n2");
    expect(findNode(snapshot, { hasState: "enabled" })?.id).toBe("n1");
    expect(findNode(snapshot, { role: "button", notState: "enabled" })).toBeUndefined();
    expect(findNode(snapshot, { role: "textbox", notState: "enabled" })?.id).toBe("n2");
    expect(findNode(snapshot, { role: "option", name: "Enterprise" })).toBeUndefined();
  });
});

describe("nodeText and hasStatusContaining", () => {
  test("combines name and value cleanly", () => {
    expect(nodeText(makeNode("status", "Ready"))).toBe("Ready");
    expect(nodeText(makeNode("status", "", { value: "Saved" }))).toBe("Saved");
    expect(nodeText(makeNode("status", "Status", { value: "Saved" }))).toBe("Status Saved");
    expect(nodeText(makeNode("status", "  "))).toBe("");
  });

  test("checks status nodes by name or value only", () => {
    const snapshot = makeSnapshot([
      makeNode("status", "Ready to save"),
      makeNode("status", "", { value: "Saved" }),
      makeNode("button", "Saved button"),
    ]);
    expect(hasStatusContaining(snapshot, "Ready")).toBe(true);
    expect(hasStatusContaining(snapshot, "Saved")).toBe(true);
    expect(hasStatusContaining(snapshot, "button")).toBe(false);
    expect(hasStatusContaining(snapshot, "Missing")).toBe(false);
  });
});

describe("verifyFixtureEndState", () => {
  test("form-registration passes with registration status and fails otherwise", () => {
    const pass = makeSnapshot([
      makeNode("status", "", {
        value: "Registered Ada Lovelace <ada@example.test> as admin.",
      }),
    ]);
    expect(verifyFixtureEndState("form-registration", pass).ok).toBe(true);
    const fail = makeSnapshot([
      makeNode("status", "", { value: "Please accept the terms before submitting." }),
    ]);
    expect(verifyFixtureEndState("form-registration", fail).ok).toBe(false);
  });

  test("dropdown-selection requires Pro selection with the listbox closed", () => {
    const pass = makeSnapshot([makeNode("status", "", { value: "Selection: Pro" })]);
    expect(verifyFixtureEndState("dropdown-selection", pass).ok).toBe(true);
    const wrongSelection = makeSnapshot([makeNode("status", "", { value: "Selection: Team" })]);
    expect(verifyFixtureEndState("dropdown-selection", wrongSelection).ok).toBe(false);
    const stillOpen = makeSnapshot([
      makeNode("status", "", { value: "Selection: Pro" }),
      makeNode("option", "Pro"),
    ]);
    expect(verifyFixtureEndState("dropdown-selection", stillOpen).ok).toBe(false);
  });

  test("modal-confirmation requires confirmed status with the dialog button gone", () => {
    const pass = makeSnapshot([makeNode("status", "", { value: "Confirmed: confirm" })]);
    expect(verifyFixtureEndState("modal-confirmation", pass).ok).toBe(true);
    const notConfirmed = makeSnapshot([makeNode("status", "", { value: "Cancelled." })]);
    expect(verifyFixtureEndState("modal-confirmation", notConfirmed).ok).toBe(false);
    const stillOpen = makeSnapshot([
      makeNode("status", "", { value: "Confirmed: confirm" }),
      makeNode("button", "Confirm update"),
    ]);
    expect(verifyFixtureEndState("modal-confirmation", stillOpen).ok).toBe(false);
  });

  test("a dialog or listbox that is still open fails whatever role it is exposed with", () => {
    const dialogOpen = makeSnapshot([
      makeNode("status", "", { value: "Confirmed: confirm" }),
      makeNode("switch", "Confirm update"),
    ]);
    expect(verifyFixtureEndState("modal-confirmation", dialogOpen).ok).toBe(false);
    const listboxOpen = makeSnapshot([
      makeNode("status", "", { value: "Selection: Pro" }),
      makeNode("treeitem", "Pro"),
    ]);
    expect(verifyFixtureEndState("dropdown-selection", listboxOpen).ok).toBe(false);
  });

  test("spa-list-filter-add requires selected row, count, and all buttons", () => {
    const buttons = ["Alpha report", "Beta report", "Gamma report", "New item 1"].map((name) =>
      makeNode("button", name),
    );
    const pass = makeSnapshot([
      makeNode("status", "", { value: "4 items" }),
      makeNode("status", "", { value: "Selected: Beta report" }),
      ...buttons,
    ]);
    expect(verifyFixtureEndState("spa-list-filter-add", pass).ok).toBe(true);
    // Chromium reports aria-pressed buttons as toggle buttons, normalized to "switch".
    const toggles = makeSnapshot([
      makeNode("status", "", { value: "4 items" }),
      makeNode("status", "", { value: "Selected: Beta report" }),
      ...buttons.map((node) => makeNode("switch", node.name)),
    ]);
    expect(verifyFixtureEndState("spa-list-filter-add", toggles).ok).toBe(true);
    const missingItem = makeSnapshot([
      makeNode("status", "", { value: "4 items" }),
      makeNode("status", "", { value: "Selected: Beta report" }),
      ...buttons.slice(0, 3),
    ]);
    expect(verifyFixtureEndState("spa-list-filter-add", missingItem).ok).toBe(false);
    const wrongCount = makeSnapshot([
      makeNode("status", "", { value: "3 items" }),
      makeNode("status", "", { value: "Selected: Beta report" }),
      ...buttons,
    ]);
    expect(verifyFixtureEndState("spa-list-filter-add", wrongCount).ok).toBe(false);
  });

  test("shadow-aria-controls requires checked switch, volume 50, selected tab, and status", () => {
    const passingNodes = [
      makeNode("switch", "Notifications on", { states: ["visible", "checked"] }),
      makeNode("slider", "Volume", { value: "50" }),
      makeNode("tab", "Activity", { states: ["visible", "selected"] }),
      makeNode("status", "", { value: "Activity tab active." }),
    ];
    expect(verifyFixtureEndState("shadow-aria-controls", makeSnapshot(passingNodes)).ok).toBe(
      true,
    );
    expect(
      verifyFixtureEndState(
        "shadow-aria-controls",
        makeSnapshot([
          makeNode("checkbox", "Notifications on", { states: ["visible", "checked"] }),
          makeNode("slider", "Volume", { value: "50" }),
          makeNode("tab", "Activity", { states: ["visible", "selected"] }),
          makeNode("status", "", { value: "Activity tab active." }),
        ]),
      ).ok,
    ).toBe(true);

    const failingVariants = [
      [
        makeNode("switch", "Notifications on", { states: ["visible"] }),
        passingNodes[1],
        passingNodes[2],
        passingNodes[3],
      ],
      [
        passingNodes[0],
        makeNode("slider", "Volume", { value: "45" }),
        passingNodes[2],
        passingNodes[3],
      ],
      [
        passingNodes[0],
        passingNodes[1],
        makeNode("tab", "Activity", { states: ["visible"] }),
        passingNodes[3],
      ],
      [
        passingNodes[0],
        passingNodes[1],
        passingNodes[2],
        makeNode("status", "", { value: "Ready." }),
      ],
    ];
    for (const variant of failingVariants) {
      const nodes = variant.filter((node): node is NormalizedNode => node !== undefined);
      expect(verifyFixtureEndState("shadow-aria-controls", makeSnapshot(nodes)).ok).toBe(false);
    }
  });

  test("unknown task ids fail verification", () => {
    expect(verifyFixtureEndState("not-a-task", makeSnapshot([])).ok).toBe(false);
  });
});

describe("renderMarkdownReport live details", () => {
  test("renders live hybrid-control details table when live fields are present", () => {
    const results: TaskResult[] = [
      {
        taskId: "form-registration",
        mode: "hybrid_atspi_vision",
        fixture: "01-form.html",
        success: true,
        durationMs: 1234,
        steps: 7,
        attempts: 1,
        inputTokens: 50,
        outputTokens: 0,
        notes: "scripted live run",
        atspiNodesExtracted: 42,
        xdotoolActions: 7,
        verification: "status reports registration",
        screenshotPath: "/tmp/01-form.png",
        screenshotBytes: 2048,
      },
    ];
    const report: BenchmarkReport = {
      generatedAt: "2026-01-02T03:04:05.000Z",
      summaries: summarizeResults(results),
      results,
      notes: ["scripted driver"],
    };
    const markdown = renderMarkdownReport(report);
    expect(markdown).toContain("## Live hybrid-control details");
    expect(markdown).toContain(
      "| Fixture | Task | Pass | AT-SPI nodes | xdotool actions | Verification | Elapsed (ms) |",
    );
    expect(markdown).toContain(
      "| 01-form.html | form-registration | yes | 42 | 7 | status reports registration | 1234 |",
    );
    expect(markdown).toContain("## Mode summary");
    expect(markdown).toContain("## Per-task results");
  });

  test("omits live details table for dry-run style results", () => {
    const results: TaskResult[] = [
      {
        taskId: "form-registration",
        mode: "hybrid_atspi_vision",
        fixture: "01-form.html",
        success: true,
        durationMs: 1200,
        steps: 3,
        attempts: 1,
        inputTokens: 80,
        outputTokens: 24,
        notes: "dry-run deterministic fixture check",
      },
    ];
    const report: BenchmarkReport = {
      generatedAt: "2026-01-02T03:04:05.000Z",
      summaries: summarizeResults(results),
      results,
    };
    expect(renderMarkdownReport(report)).not.toContain("## Live hybrid-control details");
  });
});
