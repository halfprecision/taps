import { describe, expect, test } from "bun:test";
import { presentAction } from "../src/approvals/present.ts";
import type { JsonObject } from "../src/domain/blocks.ts";

function present(
  args: JsonObject,
  options: {
    toolName?: string;
    connectorId?: string;
    connectorName?: string;
    toolTitle?: string | null;
    toolClass?: "read" | "change" | "permanent";
  } = {},
) {
  return presentAction({
    connectorId: options.connectorId ?? "github",
    connectorName: options.connectorName ?? "GitHub",
    toolName: options.toolName ?? "delete_branch",
    toolTitle: options.toolTitle ?? null,
    toolClass: options.toolClass ?? "permanent",
    args,
  });
}

describe("approval presentation", () => {
  test("builds the human name and title from the tool, not the model", () => {
    const result = present({ branch: "main" });
    expect(result.title).toBe("Delete branch?");
    expect(result.actionLabel).toBe("Delete");
    expect(present({}, { toolName: "archive_thread", toolClass: "change" }).title).toBe("Archive thread?");
    expect(present({}, { toolName: "github_delete_branch" }).title).toBe("Delete branch?");
    expect(present({}, { connectorName: "Home Assistant", connectorId: "home", toolName: "home_turn_on" }).title).toBe(
      "Turn on?",
    );
    expect(present({}, { toolTitle: "  GitHub delete branch  " }).title).toBe("Delete branch?");
    expect(present({}, { toolTitle: "Already?" }).title).toBe("Already?");
    const long = present({}, { toolName: "x".repeat(200) });
    expect(long.title).toHaveLength(120);
    expect(long.title.endsWith("?")).toBe(true);
  });

  test("action labels use known verbs and array counts for final verbs", () => {
    expect(present({}, { toolName: "update_item" }).actionLabel).toBe("Update");
    expect(present({}, { toolName: "frobnicate" }).actionLabel).toBe("Do it");
    expect(present({ files: ["a", "b", "c"] }, { toolName: "delete_files" }).actionLabel).toBe("Delete 3");
    expect(present({ files: ["a", "b"] }, { toolName: "remove_files" }).actionLabel).toBe("Remove 2");
    expect(present({ files: ["a"] }, { toolName: "delete_files" }).actionLabel).toBe("Delete");
    expect(present({ files: ["a", "b"], more: ["c", "d"] }, { toolName: "delete_files" }).actionLabel).toBe("Delete");
    expect(present({ files: ["a", "b"] }, { toolName: "update_files" }).actionLabel).toBe("Update");
    expect(present({}, { toolName: "post_message" }).actionLabel).toBe("Post");
  });

  test("formats scalars, arrays, nested objects and pairs", () => {
    const result = present(
      {
        branch: "main",
        count: 16,
        force: true,
        dry_run: false,
        note: null,
        empty_list: [],
        empty_object: {},
        tags: ["one", "two"],
        mixed: [1, { a: 2 }],
      },
      { toolName: "update_branch" },
    );
    expect(result.facts).toEqual([
      { label: "Branch", value: "main" },
      { label: "Count", value: "16" },
      { label: "Force", value: "Yes" },
      { label: "Dry run", value: "No" },
      { label: "Note", value: "None" },
      { label: "Empty list", value: "None" },
      { label: "Empty object", value: "None" },
      { label: "Tags", value: "one" },
      { label: "", value: "two" },
      { label: "Mixed", value: '[1,{"a":2}]' },
    ]);

    const pairs = present({
      from: "a",
      to: "b",
      old_sha: "111",
      new_sha: "222",
      oldBranch: "main",
      branch: "next",
      current_count: 1,
      new_count: 2,
    });
    expect(pairs.facts).toEqual([
      { label: "From to", value: "a → b" },
      { label: "Sha", value: "111 → 222" },
      { label: "Branch", value: "main → next" },
      { label: "Count", value: "1 → 2" },
    ]);
  });

  test("flattens nested objects up to depth three then uses compact JSON", () => {
    const result = present(
      {
        outer: { inner: "value" },
        a: { b: { c: "deep" } },
        too: { deep: { object: { leaf: 1 } } },
      },
      { toolName: "update_config" },
    );
    expect(result.facts).toEqual([
      { label: "Outer inner", value: "value" },
      { label: "A b c", value: "deep" },
      { label: "Too deep object", value: '{"leaf":1}' },
    ]);
  });

  test("caps values and facts and marks the card as cut", () => {
    const longValue = "x".repeat(2500);
    const result = present({ long: longValue });
    expect(result.facts).toEqual([{ label: "Long", value: "x".repeat(2000) }]);
    expect(result.factsCut).toBe(true);
    expect(result.risk).toBe("permanent");
    expect(result.detail).toBe("Can't be undone");

    const many: JsonObject = {};
    for (let i = 0; i < 70; i += 1) many[`f${i}`] = i;
    const capped = present(many);
    expect(capped.facts).toHaveLength(60);
    expect(capped.factsCut).toBe(true);
    expect(capped.facts[59]).toEqual({ label: "F59", value: "59" });
  });

  test("detail is the first two values joined, says what is left out, collapses newlines, and risk follows the class", () => {
    const result = present(
      { path: "a\nb", force: true, other: "third" },
      { toolName: "update_file", toolClass: "change", connectorName: "Files" },
    );
    expect(result.risk).toBe("normal");
    expect(result.detail).toBe("a b · Yes · +1 more");
    const long = present({ body: "x".repeat(61) }, { toolName: "update_file", toolClass: "change" });
    expect(long.detail).toBe(`${"x".repeat(59)}…`);
    expect(result.factsCut).toBe(false);
    const noFacts = present({}, { toolName: "update_file", toolClass: "change", connectorName: "Files" });
    expect(noFacts.facts).toEqual([]);
    expect(noFacts.detail).toBe("Files");
    const permanent = present({}, { toolName: "frobnicate", toolClass: "permanent" });
    expect(permanent.detail).toBe("Can't be undone");
  });
});
