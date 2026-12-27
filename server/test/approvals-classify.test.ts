import { describe, expect, test } from "bun:test";
import { approvalRisk, classifyTool, needsApproval, splitWords } from "../src/approvals/classify.ts";
import type { ApprovalMode } from "../src/domain/approvals.ts";

function tool(name: string, readOnly: boolean | null, destructive: boolean | null) {
  return { name, annotations: { readOnly, destructive } };
}

describe("tool classification", () => {
  test("splits identifiers at separators and camelCase borders", () => {
    expect(splitWords("github_deleteBranch")).toEqual(["github", "delete", "branch"]);
    expect(splitWords("HTTPServer-deleteAll")).toEqual(["http", "server", "delete", "all"]);
    expect(splitWords("already_snake_case")).toEqual(["already", "snake", "case"]);
  });

  test("uses hints only when they are consistent and no final verb is present", () => {
    expect(classifyTool(tool("read_file", true, null))).toBe("read");
    expect(classifyTool(tool("read_file", true, false))).toBe("read");
    expect(classifyTool(tool("update_file", null, false))).toBe("change");
    expect(classifyTool(tool("publish_post", false, false))).toBe("permanent");
    expect(classifyTool(tool("delete_file", true, false))).toBe("permanent");
    expect(classifyTool(tool("removeItem", true, false))).toBe("permanent");
    expect(classifyTool(tool("frobnicate", null, null))).toBe("permanent");
    expect(classifyTool(tool("frobnicate", true, true))).toBe("permanent");
    expect(classifyTool(tool("frobnicate", false, null))).toBe("permanent");
  });

  test("checks every mode and class combination", () => {
    const modes: readonly ApprovalMode[] = ["changes", "always", "never"];
    const classes = ["read", "change", "permanent"] as const;
    const expected: Record<ApprovalMode, readonly boolean[]> = {
      changes: [false, true, true],
      always: [true, true, true],
      never: [false, false, false],
    };
    for (const mode of modes) {
      expect(classes.map((toolClass) => needsApproval(mode, toolClass))).toEqual([...expected[mode]]);
    }
  });

  test("risk is permanent for permanent tools or cut facts", () => {
    expect(approvalRisk("read", false)).toBe("normal");
    expect(approvalRisk("change", false)).toBe("normal");
    expect(approvalRisk("permanent", false)).toBe("permanent");
    expect(approvalRisk("read", true)).toBe("permanent");
    expect(approvalRisk("change", true)).toBe("permanent");
    expect(approvalRisk("permanent", true)).toBe("permanent");
  });
});
