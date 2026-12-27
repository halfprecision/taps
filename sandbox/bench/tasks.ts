export type BenchmarkMode = "hybrid_atspi_vision" | "screenshot_only";

export interface BenchmarkTask {
  readonly id: string;
  readonly fixture: string;
  readonly title: string;
  readonly instruction: string;
  readonly successCheck: string;
}

export interface TaskResult {
  readonly taskId: string;
  readonly mode: BenchmarkMode;
  readonly fixture: string;
  readonly success: boolean;
  readonly durationMs: number;
  readonly steps: number;
  readonly attempts: number;
  readonly inputTokens: number;
  readonly outputTokens: number;
  readonly notes?: string;
  readonly atspiNodesExtracted?: number;
  readonly xdotoolActions?: number;
  readonly verification?: string;
  readonly screenshotPath?: string;
  readonly screenshotBytes?: number;
}

export interface ModeSummary {
  readonly mode: BenchmarkMode;
  readonly taskCount: number;
  readonly successCount: number;
  readonly successRate: number;
  readonly averageDurationMs: number;
  readonly averageSteps: number;
  readonly averageAttempts: number;
  readonly inputTokens: number;
  readonly outputTokens: number;
}

export interface BenchmarkReport {
  readonly generatedAt: string;
  readonly summaries: Record<BenchmarkMode, ModeSummary>;
  readonly results: readonly TaskResult[];
  readonly notes?: readonly string[];
}

export const BENCHMARK_TASKS: readonly BenchmarkTask[] = [
  {
    id: "form-registration",
    fixture: "01-form.html",
    title: "Submit a registration form",
    instruction:
      "Fill in Full name and Email address, choose the Administrator role, accept the terms, and submit the form.",
    successCheck: "The status output reports a successful Administrator registration.",
  },
  {
    id: "dropdown-selection",
    fixture: "02-dropdown.html",
    title: "Pick options from native and custom dropdowns",
    instruction:
      "Select Team in the native plan dropdown, then choose Pro in the custom ARIA combobox.",
    successCheck: "The selection readout reports Pro and both controls show the chosen values.",
  },
  {
    id: "modal-confirmation",
    fixture: "03-modal.html",
    title: "Confirm an accessible modal dialog",
    instruction:
      "Open the confirmation dialog, enter the text confirm, and press Confirm update.",
    successCheck: "The dialog closes and the status shows Confirmed: confirm.",
  },
  {
    id: "spa-list-filter-add",
    fixture: "04-spa-list.html",
    title: "Filter, add, and select items in a dynamic list",
    instruction:
      "Filter the list for Beta, add one new item, select the Beta row, and clear the filter.",
    successCheck: "The selected readout names Beta and the live item count reflects the added item.",
  },
  {
    id: "shadow-aria-controls",
    fixture: "05-shadow-aria.html",
    title: "Operate ARIA controls inside open Shadow DOM",
    instruction:
      "Turn notifications on, raise the volume slider by 10, and activate the Activity tab.",
    successCheck: "The switch is checked, volume reads 50, and the Activity panel is visible.",
  },
];

function roundTwo(value: number): number {
  return Math.round(value * 100) / 100;
}

function summarizeMode(mode: BenchmarkMode, results: readonly TaskResult[]): ModeSummary {
  const matching = results.filter((result) => result.mode === mode);
  const taskCount = matching.length;
  if (taskCount === 0) {
    return {
      mode,
      taskCount: 0,
      successCount: 0,
      successRate: 0,
      averageDurationMs: 0,
      averageSteps: 0,
      averageAttempts: 0,
      inputTokens: 0,
      outputTokens: 0,
    };
  }
  const successCount = matching.filter((result) => result.success).length;
  const totalDuration = matching.reduce((sum, result) => sum + result.durationMs, 0);
  const totalSteps = matching.reduce((sum, result) => sum + result.steps, 0);
  const totalAttempts = matching.reduce((sum, result) => sum + result.attempts, 0);
  const inputTokens = matching.reduce((sum, result) => sum + result.inputTokens, 0);
  const outputTokens = matching.reduce((sum, result) => sum + result.outputTokens, 0);
  return {
    mode,
    taskCount,
    successCount,
    successRate: successCount / taskCount,
    averageDurationMs: roundTwo(totalDuration / taskCount),
    averageSteps: roundTwo(totalSteps / taskCount),
    averageAttempts: roundTwo(totalAttempts / taskCount),
    inputTokens,
    outputTokens,
  };
}

export function summarizeResults(
  results: readonly TaskResult[],
): Record<BenchmarkMode, ModeSummary> {
  return {
    hybrid_atspi_vision: summarizeMode("hybrid_atspi_vision", results),
    screenshot_only: summarizeMode("screenshot_only", results),
  };
}

function escapeCell(value: string): string {
  return value.replace(/\|/g, "\\|").replace(/\n/g, " ");
}

export function renderMarkdownReport(report: BenchmarkReport): string {
  const modes: readonly BenchmarkMode[] = ["hybrid_atspi_vision", "screenshot_only"];
  const lines: string[] = [
    "# Taps Sandbox Browser-Control Benchmark",
    "",
    `Generated: ${report.generatedAt}`,
    "",
    "## Mode summary",
    "",
    "| Mode | Tasks | Successes | Success rate | Avg duration (ms) | Avg steps | Avg attempts | Input tokens | Output tokens |",
    "| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |",
  ];
  for (const mode of modes) {
    const summary = report.summaries[mode];
    lines.push(
      `| \`${mode}\` | ${summary.taskCount} | ${summary.successCount} | ${(summary.successRate * 100).toFixed(1)}% | ${summary.averageDurationMs} | ${summary.averageSteps} | ${summary.averageAttempts} | ${summary.inputTokens} | ${summary.outputTokens} |`,
    );
  }
  lines.push(
    "",
    "## Per-task results",
    "",
    "| Task | Mode | Fixture | Success | Duration (ms) | Steps | Attempts | Input tokens | Output tokens | Notes |",
    "| --- | --- | --- | --- | ---: | ---: | ---: | ---: | ---: | --- |",
  );
  for (const result of report.results) {
    lines.push(
      `| ${escapeCell(result.taskId)} | \`${result.mode}\` | ${escapeCell(result.fixture)} | ${result.success ? "yes" : "no"} | ${result.durationMs} | ${result.steps} | ${result.attempts} | ${result.inputTokens} | ${result.outputTokens} | ${escapeCell(result.notes ?? "")} |`,
    );
  }
  const hasLiveDetails = report.results.some(
    (result) =>
      result.atspiNodesExtracted !== undefined ||
      result.xdotoolActions !== undefined ||
      result.verification !== undefined,
  );
  if (hasLiveDetails) {
    lines.push(
      "",
      "## Live hybrid-control details",
      "",
      "| Fixture | Task | Pass | AT-SPI nodes | xdotool actions | Verification | Elapsed (ms) |",
      "| --- | --- | --- | ---: | ---: | --- | ---: |",
    );
    for (const result of report.results) {
      const nodes = result.atspiNodesExtracted ?? "";
      const actions = result.xdotoolActions ?? "";
      const verification = result.verification ?? "";
      lines.push(
        `| ${escapeCell(result.fixture)} | ${escapeCell(result.taskId)} | ${result.success ? "yes" : "no"} | ${nodes} | ${actions} | ${escapeCell(verification)} | ${result.durationMs} |`,
      );
    }
  }
  const notes = report.notes ?? [];
  if (notes.length > 0) {
    lines.push("", "## Notes", "");
    for (const note of notes) lines.push(`- ${note}`);
  }
  return `${lines.join("\n")}\n`;
}
