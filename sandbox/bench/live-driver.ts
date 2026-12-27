import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import {
  estimateTokenCount,
  formatSnapshotCompact,
  type AtSpiSnapshot,
  type NormalizedNode,
} from "./atspi-normalizer.ts";
import { BENCHMARK_TASKS, type TaskResult } from "./tasks.ts";

export interface NodeMatcher {
  readonly role?: string | readonly string[];
  readonly name?: string;
  readonly nameIncludes?: string;
  readonly valueIncludes?: string;
  readonly hasState?: string;
  readonly notState?: string;
}

export interface FixtureVerification {
  readonly ok: boolean;
  readonly detail: string;
}

export interface LiveBenchmarkOptions {
  readonly fixtureDir: string;
  readonly artifactsDir?: string;
  readonly appName?: string;
  readonly timeoutMs?: number;
}

export interface LiveBenchmarkOutcome {
  readonly allPassed: boolean;
  readonly results: readonly TaskResult[];
}

const PNG_SIGNATURE = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a] as const;
const POLL_INTERVAL_MS = 300;
const STABLE_DELAY_MS = 150;

// Chromium exposes a button with aria-pressed as an AT-SPI toggle button, which normalizes to
// "switch". Rows in the SPA list are such buttons.
const PRESSABLE_ROLES = ["button", "switch"] as const;
const SPA_INITIAL_ROWS = ["Alpha report", "Beta report", "Gamma report"] as const;

function ok(detail: string): FixtureVerification {
  return { ok: true, detail };
}

function failed(detail: string): FixtureVerification {
  return { ok: false, detail };
}

export function findNode(snapshot: AtSpiSnapshot, matcher: NodeMatcher): NormalizedNode | undefined {
  return snapshot.nodes.find((node) => {
    if (matcher.role !== undefined) {
      const roles = typeof matcher.role === "string" ? [matcher.role] : matcher.role;
      if (!roles.includes(node.role)) return false;
    }
    if (matcher.name !== undefined && node.name !== matcher.name) return false;
    if (matcher.nameIncludes !== undefined && !node.name.includes(matcher.nameIncludes)) return false;
    if (matcher.valueIncludes !== undefined && !(node.value ?? "").includes(matcher.valueIncludes)) {
      return false;
    }
    if (matcher.hasState !== undefined && !node.states.includes(matcher.hasState.toLowerCase())) {
      return false;
    }
    if (matcher.notState !== undefined && node.states.includes(matcher.notState.toLowerCase())) {
      return false;
    }
    return true;
  });
}

export function nodeText(node: NormalizedNode): string {
  const parts: string[] = [];
  for (const raw of [node.name, node.value]) {
    if (typeof raw !== "string") continue;
    const trimmed = raw.trim();
    if (trimmed !== "" && !parts.includes(trimmed)) parts.push(trimmed);
  }
  return parts.join(" ");
}

export function hasStatusContaining(snapshot: AtSpiSnapshot, expected: string): boolean {
  return snapshot.nodes.some(
    (node) =>
      node.role === "status" &&
      (node.name.includes(expected) || (node.value ?? "").includes(expected)),
  );
}

function statusSummary(snapshot: AtSpiSnapshot): string {
  const statuses = snapshot.nodes
    .filter((node) => node.role === "status")
    .map(nodeText)
    .filter((text) => text !== "");
  return statuses.length > 0 ? statuses.join(" | ") : "<none>";
}

export function verifyFixtureEndState(taskId: string, snapshot: AtSpiSnapshot): FixtureVerification {
  switch (taskId) {
    case "form-registration": {
      const expected = "Registered Ada Lovelace <ada@example.test> as admin.";
      if (hasStatusContaining(snapshot, expected)) {
        return ok(`status reports "${expected}"`);
      }
      return failed(`status does not contain "${expected}"; saw ${statusSummary(snapshot)}`);
    }
    case "dropdown-selection": {
      if (!hasStatusContaining(snapshot, "Selection: Pro")) {
        return failed(`status does not contain "Selection: Pro"; saw ${statusSummary(snapshot)}`);
      }
      if (findNode(snapshot, { name: "Pro" }) !== undefined) {
        return failed('option "Pro" is still visible; listbox did not close');
      }
      return ok('status contains "Selection: Pro" and option "Pro" is hidden');
    }
    case "modal-confirmation": {
      if (!hasStatusContaining(snapshot, "Confirmed: confirm")) {
        return failed(`status does not contain "Confirmed: confirm"; saw ${statusSummary(snapshot)}`);
      }
      if (findNode(snapshot, { name: "Confirm update" }) !== undefined) {
        return failed('button "Confirm update" is still visible; dialog did not close');
      }
      return ok('status contains "Confirmed: confirm" and the dialog is closed');
    }
    case "spa-list-filter-add": {
      const problems: string[] = [];
      if (!hasStatusContaining(snapshot, "Selected: Beta report")) {
        problems.push(`status does not contain "Selected: Beta report"; saw ${statusSummary(snapshot)}`);
      }
      if (!hasStatusContaining(snapshot, "4 items")) {
        problems.push(`status does not contain "4 items"; saw ${statusSummary(snapshot)}`);
      }
      for (const name of [...SPA_INITIAL_ROWS, "New item 1"]) {
        if (findNode(snapshot, { role: PRESSABLE_ROLES, name }) === undefined) {
          problems.push(`button "${name}" is missing`);
        }
      }
      if (problems.length > 0) return failed(problems.join("; "));
      return ok('status contains "Selected: Beta report" and "4 items" with all four buttons visible');
    }
    case "shadow-aria-controls": {
      const problems: string[] = [];
      const toggle = findNode(snapshot, {
        role: ["switch", "checkbox", "button"],
        name: "Notifications on",
      });
      if (toggle === undefined) {
        problems.push('switch "Notifications on" is missing');
      } else if (!toggle.states.includes("checked")) {
        problems.push(`switch "Notifications on" is not checked (states=${toggle.states.join(",")})`);
      }
      const slider = findNode(snapshot, { role: "slider", name: "Volume" });
      if (slider === undefined) {
        problems.push('slider "Volume" is missing');
      } else if (slider.value !== "50") {
        problems.push(`slider "Volume" value is ${JSON.stringify(slider.value ?? null)}, expected "50"`);
      }
      const tab = findNode(snapshot, { role: "tab", name: "Activity" });
      if (tab === undefined) {
        problems.push('tab "Activity" is missing');
      } else if (!tab.states.includes("selected")) {
        problems.push(`tab "Activity" is not selected (states=${tab.states.join(",")})`);
      }
      if (!hasStatusContaining(snapshot, "Activity tab active.")) {
        problems.push(`status does not contain "Activity tab active."; saw ${statusSummary(snapshot)}`);
      }
      if (problems.length > 0) return failed(problems.join("; "));
      return ok('switch checked, volume "50", Activity tab selected, and status updated');
    }
    default:
      return failed(`unknown task id ${JSON.stringify(taskId)}`);
  }
}

interface FixtureContext {
  readonly taskId: string;
  readonly fixture: string;
  readonly appName: string;
  readonly dumpScript: string;
  readonly timeoutMs: number;
  readonly displayWidth: number;
  readonly displayHeight: number;
  atspiNodesExtracted: number;
  xdotoolActions: number;
  inputTokens: number;
  lastSnapshot: AtSpiSnapshot | null;
  lastCompact: string;
}

interface XdotoolInvocation {
  readonly ok: boolean;
  readonly stdout: string;
  readonly stderr: string;
  readonly exitCode: number | null;
}

function isAtSpiSnapshot(value: unknown): value is AtSpiSnapshot {
  if (value === null || typeof value !== "object") return false;
  const record = value as Record<string, unknown>;
  return (
    record["version"] === 1 &&
    typeof record["capturedAt"] === "string" &&
    typeof record["app"] === "string" &&
    Array.isArray(record["nodes"])
  );
}

function captureSnapshot(ctx: FixtureContext): AtSpiSnapshot {
  const result = Bun.spawnSync([
    "python3",
    ctx.dumpScript,
    "--app",
    ctx.appName,
    "--max-nodes",
    "500",
  ]);
  if (result.exitCode !== 0) {
    const stderr = result.stderr.toString().trim();
    throw new Error(
      `atspi-dump.py failed (exit ${result.exitCode ?? "null"}): ${stderr === "" ? "no stderr" : stderr}`,
    );
  }
  let parsed: unknown;
  try {
    parsed = JSON.parse(result.stdout.toString());
  } catch {
    throw new Error("atspi-dump.py produced invalid JSON");
  }
  if (!isAtSpiSnapshot(parsed)) {
    throw new Error("atspi-dump.py produced an unexpected snapshot shape");
  }
  const compact = formatSnapshotCompact(parsed);
  ctx.inputTokens += estimateTokenCount(compact);
  ctx.atspiNodesExtracted = Math.max(ctx.atspiNodesExtracted, parsed.nodes.length);
  ctx.lastSnapshot = parsed;
  ctx.lastCompact = compact;
  return parsed;
}

function invokeXdotool(ctx: FixtureContext, args: readonly string[]): XdotoolInvocation {
  // A window search only reads state; everything else is an action.
  if (args[0] !== "search") ctx.xdotoolActions += 1;
  const result = Bun.spawnSync(["xdotool", ...args]);
  return {
    ok: result.exitCode === 0,
    stdout: result.stdout.toString(),
    stderr: result.stderr.toString().trim(),
    exitCode: result.exitCode,
  };
}

function runXdotool(ctx: FixtureContext, args: readonly string[]): string {
  const invocation = invokeXdotool(ctx, args);
  if (!invocation.ok) {
    throw new Error(
      `xdotool ${args.join(" ")} failed (exit ${invocation.exitCode ?? "null"}): ${invocation.stderr === "" ? "no stderr" : invocation.stderr}`,
    );
  }
  return invocation.stdout;
}

function parseDimension(raw: string | undefined, fallback: number): number {
  if (raw === undefined) return fallback;
  const value = Number(raw.trim());
  if (!Number.isFinite(value) || value <= 0) return fallback;
  return Math.floor(value);
}

function firstWindowId(stdout: string): string {
  for (const line of stdout.split(/\s+/)) {
    const trimmed = line.trim();
    if (trimmed !== "") return trimmed;
  }
  return "";
}

function activateChromiumWindow(ctx: FixtureContext): void {
  let windowId = "";
  const byClass = invokeXdotool(ctx, ["search", "--onlyvisible", "--class", "chromium"]);
  if (byClass.ok) windowId = firstWindowId(byClass.stdout);
  if (windowId === "") {
    const byName = invokeXdotool(ctx, ["search", "--name", "chromium"]);
    if (byName.ok) windowId = firstWindowId(byName.stdout);
  }
  if (windowId === "") {
    throw new Error("could not find a Chromium window with xdotool search");
  }
  const activate = invokeXdotool(ctx, ["windowactivate", "--sync", windowId]);
  if (!activate.ok) {
    throw new Error(
      `xdotool windowactivate failed (exit ${activate.exitCode ?? "null"}): ${activate.stderr === "" ? "no stderr" : activate.stderr}`,
    );
  }
}

function navigateToFixture(ctx: FixtureContext, fixtureDir: string): void {
  const url = pathToFileURL(join(fixtureDir, ctx.fixture)).href;
  runXdotool(ctx, ["key", "--clearmodifiers", "ctrl+l"]);
  runXdotool(ctx, ["key", "--clearmodifiers", "BackSpace"]);
  runXdotool(ctx, ["type", "--delay", "20", "--clearmodifiers", url]);
  runXdotool(ctx, ["key", "--clearmodifiers", "Return"]);
}

async function pollSnapshot(
  ctx: FixtureContext,
  description: string,
  evaluate: (snapshot: AtSpiSnapshot) => FixtureVerification,
): Promise<AtSpiSnapshot> {
  const deadline = performance.now() + ctx.timeoutMs;
  let lastDetail = "";
  let lastError = "";
  while (performance.now() < deadline) {
    try {
      const snapshot = captureSnapshot(ctx);
      const outcome = evaluate(snapshot);
      if (outcome.ok) return snapshot;
      lastDetail = outcome.detail;
      lastError = "";
    } catch (error) {
      lastError = error instanceof Error ? error.message : String(error);
    }
    await Bun.sleep(POLL_INTERVAL_MS);
  }
  const suffix =
    lastError !== ""
      ? `; last snapshot error: ${lastError}`
      : lastDetail !== ""
        ? `; last state: ${lastDetail}`
        : "";
  throw new Error(`timed out after ${ctx.timeoutMs}ms waiting for ${description}${suffix}`);
}

function withinDisplay(ctx: FixtureContext, node: NormalizedNode): boolean {
  return (
    node.center.x >= 0 &&
    node.center.x < ctx.displayWidth &&
    node.center.y >= 0 &&
    node.center.y < ctx.displayHeight
  );
}

function sameBounds(a: NormalizedNode, b: NormalizedNode): boolean {
  return (
    a.bounds.x === b.bounds.x &&
    a.bounds.y === b.bounds.y &&
    a.bounds.width === b.bounds.width &&
    a.bounds.height === b.bounds.height
  );
}

async function resolveStableNode(
  ctx: FixtureContext,
  matcher: NodeMatcher,
  label: string,
): Promise<NormalizedNode> {
  const deadline = performance.now() + ctx.timeoutMs;
  let lastReason = "node not found";
  while (performance.now() < deadline) {
    let first: AtSpiSnapshot;
    try {
      first = captureSnapshot(ctx);
    } catch (error) {
      lastReason = error instanceof Error ? error.message : String(error);
      await Bun.sleep(POLL_INTERVAL_MS);
      continue;
    }
    const found = findNode(first, matcher);
    if (found === undefined) {
      lastReason = `${label} not found`;
      await Bun.sleep(POLL_INTERVAL_MS);
      continue;
    }
    if (!withinDisplay(ctx, found)) {
      lastReason = `${label} center (${found.center.x},${found.center.y}) is outside the ${ctx.displayWidth}x${ctx.displayHeight} display`;
      await Bun.sleep(POLL_INTERVAL_MS);
      continue;
    }
    await Bun.sleep(STABLE_DELAY_MS);
    let second: AtSpiSnapshot;
    try {
      second = captureSnapshot(ctx);
    } catch (error) {
      lastReason = error instanceof Error ? error.message : String(error);
      await Bun.sleep(POLL_INTERVAL_MS);
      continue;
    }
    const again = findNode(second, matcher);
    if (again === undefined) {
      lastReason = `${label} disappeared between snapshots`;
      continue;
    }
    if (!withinDisplay(ctx, again)) {
      lastReason = `${label} center (${again.center.x},${again.center.y}) is outside the ${ctx.displayWidth}x${ctx.displayHeight} display`;
      continue;
    }
    if (sameBounds(found, again)) return again;
    lastReason = `${label} bounds changed between snapshots`;
  }
  throw new Error(`could not get stable bounds for ${label}: ${lastReason}`);
}

async function clickStableNode(
  ctx: FixtureContext,
  matcher: NodeMatcher,
  label: string,
): Promise<NormalizedNode> {
  const node = await resolveStableNode(ctx, matcher, label);
  runXdotool(ctx, [
    "mousemove",
    "--sync",
    String(node.center.x),
    String(node.center.y),
    "click",
    "1",
  ]);
  return node;
}

async function waitForTextboxValue(
  ctx: FixtureContext,
  matcher: NodeMatcher,
  expected: string,
  label: string,
): Promise<void> {
  await pollSnapshot(ctx, `${label} value ${JSON.stringify(expected)}`, (snapshot) => {
    const node = findNode(snapshot, matcher);
    if (node === undefined) return failed(`${label} is missing`);
    if (node.value !== expected) {
      return failed(`${label} value is ${JSON.stringify(node.value ?? null)}`);
    }
    return ok("");
  });
}

async function typeIntoField(
  ctx: FixtureContext,
  matcher: NodeMatcher,
  label: string,
  text: string,
): Promise<void> {
  await clickStableNode(ctx, matcher, label);
  runXdotool(ctx, ["type", "--delay", "20", "--clearmodifiers", text]);
  await waitForTextboxValue(ctx, matcher, text, label);
}

async function waitForNodeState(
  ctx: FixtureContext,
  matcher: NodeMatcher,
  state: string,
  label: string,
): Promise<void> {
  const expectedState = state.toLowerCase();
  await pollSnapshot(ctx, `${label} state ${JSON.stringify(expectedState)}`, (snapshot) => {
    const node = findNode(snapshot, matcher);
    if (node === undefined) return failed(`${label} is missing`);
    if (!node.states.includes(expectedState)) {
      return failed(`${label} states=[${node.states.join(",")}]`);
    }
    return ok("");
  });
}

function initialCondition(taskId: string, snapshot: AtSpiSnapshot): FixtureVerification {
  switch (taskId) {
    case "form-registration": {
      if (findNode(snapshot, { role: "textbox", name: "Full name" }) === undefined) {
        return failed('textbox "Full name" is missing');
      }
      return ok("");
    }
    case "dropdown-selection": {
      if (findNode(snapshot, { role: "combobox", name: "Native plan selection" }) === undefined) {
        return failed('combobox "Native plan selection" is missing');
      }
      if (findNode(snapshot, { role: "combobox", name: "Custom plan selection" }) === undefined) {
        return failed('combobox "Custom plan selection" is missing');
      }
      if (!hasStatusContaining(snapshot, "Selection: none")) {
        return failed(`status does not contain "Selection: none"; saw ${statusSummary(snapshot)}`);
      }
      return ok("");
    }
    case "modal-confirmation": {
      if (
        findNode(snapshot, { role: "button", name: "Open confirmation dialog" }) === undefined
      ) {
        return failed('button "Open confirmation dialog" is missing');
      }
      if (!hasStatusContaining(snapshot, "No action yet.")) {
        return failed(`status does not contain "No action yet."; saw ${statusSummary(snapshot)}`);
      }
      return ok("");
    }
    case "spa-list-filter-add": {
      if (findNode(snapshot, { role: "textbox", name: "Filter items" }) === undefined) {
        return failed('textbox "Filter items" is missing');
      }
      for (const name of SPA_INITIAL_ROWS) {
        if (findNode(snapshot, { role: PRESSABLE_ROLES, name }) === undefined) {
          return failed(`row "${name}" is missing`);
        }
      }
      if (!hasStatusContaining(snapshot, "3 items")) {
        return failed(`status does not contain "3 items"; saw ${statusSummary(snapshot)}`);
      }
      if (!hasStatusContaining(snapshot, "Selected: none")) {
        return failed(`status does not contain "Selected: none"; saw ${statusSummary(snapshot)}`);
      }
      return ok("");
    }
    case "shadow-aria-controls": {
      const toggle = findNode(snapshot, {
        role: ["switch", "checkbox", "button"],
        name: "Notifications off",
      });
      if (toggle === undefined) return failed('switch "Notifications off" is missing');
      if (!hasStatusContaining(snapshot, "Ready.")) {
        return failed(`status does not contain "Ready."; saw ${statusSummary(snapshot)}`);
      }
      return ok("");
    }
    default:
      return failed(`unknown task id ${JSON.stringify(taskId)}`);
  }
}

async function waitForNode(
  ctx: FixtureContext,
  matcher: NodeMatcher,
  label: string,
): Promise<void> {
  await pollSnapshot(ctx, `${label} to appear`, (snapshot) => {
    if (findNode(snapshot, matcher) === undefined) return failed(`${label} is missing`);
    return ok("");
  });
}

async function waitForNodeAbsent(
  ctx: FixtureContext,
  matcher: NodeMatcher,
  label: string,
): Promise<void> {
  await pollSnapshot(ctx, `${label} to disappear`, (snapshot) => {
    if (findNode(snapshot, matcher) !== undefined) return failed(`${label} is still visible`);
    return ok("");
  });
}

async function driveFixture(ctx: FixtureContext): Promise<FixtureVerification> {
  switch (ctx.taskId) {
    case "form-registration": {
      await typeIntoField(
        ctx,
        { role: "textbox", name: "Full name" },
        'textbox "Full name"',
        "Ada Lovelace",
      );
      await typeIntoField(
        ctx,
        { role: "textbox", name: "Email address" },
        'textbox "Email address"',
        "ada@example.test",
      );
      await clickStableNode(ctx, { role: "radio", name: "Administrator" }, 'radio "Administrator"');
      await waitForNodeState(
        ctx,
        { role: "radio", name: "Administrator" },
        "checked",
        'radio "Administrator"',
      );
      await clickStableNode(
        ctx,
        { role: "checkbox", name: "I accept the terms" },
        'checkbox "I accept the terms"',
      );
      await waitForNodeState(
        ctx,
        { role: "checkbox", name: "I accept the terms" },
        "checked",
        'checkbox "I accept the terms"',
      );
      await clickStableNode(
        ctx,
        { role: "button", name: "Submit registration" },
        'button "Submit registration"',
      );
      break;
    }
    case "dropdown-selection": {
      await clickStableNode(
        ctx,
        { role: "combobox", name: "Native plan selection" },
        'combobox "Native plan selection"',
      );
      runXdotool(ctx, ["key", "--clearmodifiers", "Down"]);
      runXdotool(ctx, ["key", "--clearmodifiers", "Return"]);
      await pollSnapshot(ctx, 'status containing "Selection: Team"', (snapshot) => {
        if (!hasStatusContaining(snapshot, "Selection: Team")) {
          return failed(`status does not contain "Selection: Team"; saw ${statusSummary(snapshot)}`);
        }
        return ok("");
      });
      await clickStableNode(
        ctx,
        { role: "combobox", name: "Custom plan selection" },
        'combobox "Custom plan selection"',
      );
      await waitForNode(
        ctx,
        { role: ["option", "listitem", "menuitem"], name: "Pro" },
        'option "Pro"',
      );
      await clickStableNode(
        ctx,
        { role: ["option", "listitem", "menuitem"], name: "Pro" },
        'option "Pro"',
      );
      break;
    }
    case "modal-confirmation": {
      await clickStableNode(
        ctx,
        { role: "button", name: "Open confirmation dialog" },
        'button "Open confirmation dialog"',
      );
      await waitForNode(ctx, { role: "textbox", name: "Confirmation text" }, 'textbox "Confirmation text"');
      await waitForNode(ctx, { role: "button", name: "Confirm update" }, 'button "Confirm update"');
      await typeIntoField(
        ctx,
        { role: "textbox", name: "Confirmation text" },
        'textbox "Confirmation text"',
        "confirm",
      );
      await clickStableNode(ctx, { role: "button", name: "Confirm update" }, 'button "Confirm update"');
      break;
    }
    case "spa-list-filter-add": {
      await typeIntoField(
        ctx,
        { role: "textbox", name: "Filter items" },
        'textbox "Filter items"',
        "Beta",
      );
      await waitForNodeAbsent(ctx, { name: "Alpha report" }, 'button "Alpha report"');
      await waitForNode(ctx, { role: PRESSABLE_ROLES, name: "Beta report" }, 'button "Beta report"');
      await clickStableNode(ctx, { role: "button", name: "Add Item" }, 'button "Add Item"');
      await waitForNode(ctx, { role: PRESSABLE_ROLES, name: "New item 1" }, 'button "New item 1"');
      await clickStableNode(ctx, { role: PRESSABLE_ROLES, name: "Beta report" }, 'button "Beta report"');
      await pollSnapshot(ctx, 'status containing "Selected: Beta report"', (snapshot) => {
        if (!hasStatusContaining(snapshot, "Selected: Beta report")) {
          return failed(
            `status does not contain "Selected: Beta report"; saw ${statusSummary(snapshot)}`,
          );
        }
        return ok("");
      });
      await clickStableNode(ctx, { role: "textbox", name: "Filter items" }, 'textbox "Filter items"');
      runXdotool(ctx, ["key", "--clearmodifiers", "ctrl+a"]);
      runXdotool(ctx, ["key", "--clearmodifiers", "BackSpace"]);
      break;
    }
    case "shadow-aria-controls": {
      await clickStableNode(
        ctx,
        { role: ["switch", "checkbox", "button"], name: "Notifications off" },
        'switch "Notifications off"',
      );
      await waitForNode(
        ctx,
        { role: ["switch", "checkbox", "button"], name: "Notifications on" },
        'switch "Notifications on"',
      );
      await clickStableNode(ctx, { role: "slider", name: "Volume" }, 'slider "Volume"');
      runXdotool(ctx, ["key", "--clearmodifiers", "Right"]);
      await Bun.sleep(200);
      runXdotool(ctx, ["key", "--clearmodifiers", "Right"]);
      await pollSnapshot(ctx, 'slider value "50" or status "Volume set to 50."', (snapshot) => {
        const slider = findNode(snapshot, { role: "slider", name: "Volume" });
        if (slider?.value === "50" || hasStatusContaining(snapshot, "Volume set to 50.")) {
          return ok("");
        }
        return failed(
          `slider value is ${JSON.stringify(slider?.value ?? null)}; saw ${statusSummary(snapshot)}`,
        );
      });
      await clickStableNode(ctx, { role: "tab", name: "Activity" }, 'tab "Activity"');
      break;
    }
    default:
      throw new Error(`unknown task id ${JSON.stringify(ctx.taskId)}`);
  }

  const finalSnapshot = await pollSnapshot(ctx, `end state for ${ctx.taskId}`, (snapshot) =>
    verifyFixtureEndState(ctx.taskId, snapshot),
  );
  return verifyFixtureEndState(ctx.taskId, finalSnapshot);
}

function captureScreenshot(path: string): number {
  const result = Bun.spawnSync(["scrot", "-o", path]);
  if (result.exitCode !== 0) {
    const stderr = result.stderr.toString().trim();
    throw new Error(
      `scrot failed (exit ${result.exitCode ?? "null"}): ${stderr === "" ? "no stderr" : stderr}`,
    );
  }
  if (!existsSync(path)) throw new Error(`screenshot file was not created: ${path}`);
  const bytes = readFileSync(path);
  if (bytes.length <= 1024) {
    throw new Error(`screenshot is too small (${bytes.length} bytes): ${path}`);
  }
  for (let index = 0; index < PNG_SIGNATURE.length; index++) {
    if (bytes[index] !== PNG_SIGNATURE[index]) {
      throw new Error(`screenshot is not a PNG: ${path}`);
    }
  }
  return bytes.length;
}

function fixtureStem(fixture: string): string {
  return fixture.replace(/\.html$/i, "");
}

function requireCommand(name: string): void {
  if (Bun.which(name) === null) {
    throw new Error(`live benchmark requires ${name} on PATH`);
  }
}

export async function runLiveBenchmark(
  options: LiveBenchmarkOptions,
): Promise<LiveBenchmarkOutcome> {
  const display = process.env["DISPLAY"]?.trim() ?? "";
  if (display === "") {
    throw new Error("live benchmark requires DISPLAY to be set to an active X11 display");
  }
  for (const command of ["xdotool", "scrot", "python3"]) requireCommand(command);
  const dumpScript = join(import.meta.dir, "atspi-dump.py");
  if (!existsSync(dumpScript)) {
    throw new Error(`missing AT-SPI dump script: ${dumpScript}`);
  }
  if (!existsSync(options.fixtureDir)) {
    throw new Error(`fixture directory does not exist: ${options.fixtureDir}`);
  }
  const appName =
    options.appName ??
    (process.env["TAPS_ATSPI_APP"]?.trim() || "chromium");
  const timeoutMs = options.timeoutMs ?? 15000;
  if (!Number.isFinite(timeoutMs) || timeoutMs <= 0) {
    throw new Error("timeoutMs must be a positive number");
  }
  const displayWidth = parseDimension(process.env["TAPS_DISPLAY_WIDTH"], 1280);
  const displayHeight = parseDimension(process.env["TAPS_DISPLAY_HEIGHT"], 800);

  const ownsArtifactsDir = options.artifactsDir === undefined;
  const artifactsDir =
    options.artifactsDir ?? mkdtempSync(join(tmpdir(), "taps-bench-"));
  if (!ownsArtifactsDir) mkdirSync(artifactsDir, { recursive: true });

  const results: TaskResult[] = [];
  try {
    for (const task of BENCHMARK_TASKS) {
      if (!existsSync(join(options.fixtureDir, task.fixture))) {
        throw new Error(`missing fixture file: ${join(options.fixtureDir, task.fixture)}`);
      }
      const ctx: FixtureContext = {
        taskId: task.id,
        fixture: task.fixture,
        appName,
        dumpScript,
        timeoutMs,
        displayWidth,
        displayHeight,
        atspiNodesExtracted: 0,
        xdotoolActions: 0,
        inputTokens: 0,
        lastSnapshot: null,
        lastCompact: "",
      };
      const startedAt = performance.now();
      let success = false;
      let verification = "";
      let screenshotPath: string | undefined;
      let screenshotBytes: number | undefined;
      try {
        activateChromiumWindow(ctx);
        navigateToFixture(ctx, options.fixtureDir);
        await pollSnapshot(ctx, `initial state for ${task.fixture}`, (snapshot) =>
          initialCondition(task.id, snapshot),
        );
        const verified = await driveFixture(ctx);
        if (!verified.ok) throw new Error(`final verification failed: ${verified.detail}`);
        verification = verified.detail;
        const shotPath = join(artifactsDir, `${fixtureStem(task.fixture)}.png`);
        const shotBytes = captureScreenshot(shotPath);
        screenshotPath = shotPath;
        screenshotBytes = shotBytes;
        success = true;
      } catch (error) {
        const reason = error instanceof Error ? error.message : String(error);
        verification = `FAILED: ${reason}`;
        const failurePath = join(artifactsDir, `${fixtureStem(task.fixture)}-failure.png`);
        try {
          screenshotBytes = captureScreenshot(failurePath);
          screenshotPath = failurePath;
        } catch (screenshotError) {
          const message = screenshotError instanceof Error ? screenshotError.message : String(screenshotError);
          console.error(`live-driver: ${task.fixture} failure screenshot error: ${message}`);
        }
        console.error(`live-driver: ${task.fixture} failed: ${reason}`);
        if (ctx.lastSnapshot !== null) {
          if (options.artifactsDir !== undefined) {
            const dumpPath = join(artifactsDir, `${fixtureStem(task.fixture)}-atspi.json`);
            try {
              writeFileSync(dumpPath, `${JSON.stringify(ctx.lastSnapshot, null, 2)}\n`, "utf8");
            } catch (dumpError) {
              const message = dumpError instanceof Error ? dumpError.message : String(dumpError);
              console.error(`live-driver: ${task.fixture} snapshot dump error: ${message}`);
            }
          }
          console.error(`live-driver: last AT-SPI snapshot for ${task.fixture}:`);
          console.error(
            ctx.lastCompact !== "" ? ctx.lastCompact : formatSnapshotCompact(ctx.lastSnapshot),
          );
        } else {
          console.error(`live-driver: no AT-SPI snapshot was captured for ${task.fixture}`);
        }
      }
      const durationMs = Math.round(performance.now() - startedAt);
      const notes = success
        ? "scripted live hybrid AT-SPI2 + xdotool fixture run"
        : "scripted live hybrid fixture failed; see verification";
      results.push({
        taskId: task.id,
        mode: "hybrid_atspi_vision",
        fixture: task.fixture,
        success,
        durationMs,
        steps: ctx.xdotoolActions,
        attempts: 1,
        inputTokens: ctx.inputTokens,
        outputTokens: 0,
        notes,
        verification,
        atspiNodesExtracted: ctx.atspiNodesExtracted,
        xdotoolActions: ctx.xdotoolActions,
        ...(screenshotPath !== undefined ? { screenshotPath } : {}),
        ...(screenshotBytes !== undefined ? { screenshotBytes } : {}),
      });
    }
  } finally {
    if (ownsArtifactsDir) rmSync(artifactsDir, { recursive: true, force: true });
  }

  return {
    allPassed: results.every((result) => result.success),
    results,
  };
}
