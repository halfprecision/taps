import { isRecord } from "../domain/blocks.ts";
import type { ToolDefinition } from "../providers/types.ts";

export const ASK_CHOICE_TOOL_NAME = "ask_choice";

export const CHOICE_QUESTION_MAX = 200;
export const CHOICE_DETAIL_MAX = 300;
export const CHOICE_OPTION_LABEL_MAX = 80;
export const CHOICE_OPTION_DETAIL_MAX = 160;
export const CHOICE_ACTION_LABEL_MAX = 20;
export const CHOICE_MIN_OPTIONS = 2;
export const CHOICE_MAX_OPTIONS = 6;

export const ASK_CHOICE_TOOL: ToolDefinition = {
  name: ASK_CHOICE_TOOL_NAME,
  description:
    "Use only when the user must decide between concrete alternatives; use send_message for open questions. " +
    "Ask the user to choose one of 2 to 6 options. The user answers on a card; after they choose, the request continues " +
    "by itself in the background and the result is posted in this chat. Do not ask the same question again.",
  parameters: {
    type: "object",
    properties: {
      question: {
        type: "string",
        description: `The question to show as the card title, 1 to ${CHOICE_QUESTION_MAX} characters.`,
      },
      detail: {
        type: "string",
        description: `Optional short explanation under the question, at most ${CHOICE_DETAIL_MAX} characters.`,
      },
      options: {
        type: "array",
        description: `The ${CHOICE_MIN_OPTIONS} to ${CHOICE_MAX_OPTIONS} concrete choices.`,
        minItems: CHOICE_MIN_OPTIONS,
        maxItems: CHOICE_MAX_OPTIONS,
        items: {
          type: "object",
          properties: {
            label: { type: "string", description: `Short option label, 1 to ${CHOICE_OPTION_LABEL_MAX} characters.` },
            detail: { type: "string", description: `Optional option detail, at most ${CHOICE_OPTION_DETAIL_MAX} characters.` },
          },
          required: ["label"],
          additionalProperties: false,
        },
      },
      recommended: {
        type: "integer",
        minimum: 1,
        maximum: CHOICE_MAX_OPTIONS,
        description: "Optional 1-based index of the option you recommend.",
      },
      actionLabel: {
        type: "string",
        description: `Optional label for the confirm button, 1 to ${CHOICE_ACTION_LABEL_MAX} characters. Defaults to Choose.`,
      },
    },
    required: ["question", "options"],
    additionalProperties: false,
  },
};

export interface ChoiceOption {
  readonly id: string;
  readonly label: string;
  readonly detail: string;
}

export interface ChoiceRequest {
  readonly question: string;
  readonly detail: string;
  readonly options: readonly ChoiceOption[];
  readonly recommendedOptionId: string | null;
  readonly actionLabel: string;
}

export type ChoiceParseResult =
  | { readonly ok: true; readonly value: ChoiceRequest }
  | { readonly ok: false; readonly reason: string };

function fail(reason: string): ChoiceParseResult {
  return { ok: false, reason };
}

export function parseAskChoice(raw: string): ChoiceParseResult {
  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch {
    return fail("The arguments are not valid JSON.");
  }
  if (!isRecord(parsed)) return fail("The arguments must be a JSON object.");
  for (const key of Object.keys(parsed)) {
    if (key !== "question" && key !== "detail" && key !== "options" && key !== "recommended" && key !== "actionLabel") {
      return fail(`Unknown field "${key}".`);
    }
  }
  const rawQuestion = parsed["question"];
  if (rawQuestion === undefined) return fail('Field "question" is required.');
  if (typeof rawQuestion !== "string") return fail('Field "question" must be a string.');
  const question = rawQuestion.trim().toWellFormed();
  if (question.length < 1 || question.length > CHOICE_QUESTION_MAX) {
    return fail(`Field "question" must be 1 to ${CHOICE_QUESTION_MAX} characters after trimming.`);
  }

  let detail = "";
  const rawDetail = parsed["detail"];
  if (rawDetail !== undefined) {
    if (typeof rawDetail !== "string") return fail('Field "detail" must be a string.');
    detail = rawDetail.trim().toWellFormed();
    if (detail.length > CHOICE_DETAIL_MAX) {
      return fail(`Field "detail" must be at most ${CHOICE_DETAIL_MAX} characters.`);
    }
  }

  const rawOptions = parsed["options"];
  if (rawOptions === undefined) return fail('Field "options" is required.');
  if (!Array.isArray(rawOptions)) return fail('Field "options" must be an array.');
  if (rawOptions.length < CHOICE_MIN_OPTIONS || rawOptions.length > CHOICE_MAX_OPTIONS) {
    return fail(`Field "options" must have ${CHOICE_MIN_OPTIONS} to ${CHOICE_MAX_OPTIONS} entries.`);
  }
  const options: ChoiceOption[] = [];
  const labels = new Set<string>();
  for (let index = 0; index < rawOptions.length; index += 1) {
    const item: unknown = rawOptions[index];
    if (!isRecord(item)) return fail(`Field "options[${index}]" must be an object.`);
    for (const key of Object.keys(item)) {
      if (key !== "label" && key !== "detail") return fail(`Unknown field "options[${index}].${key}".`);
    }
    const rawLabel = item["label"];
    if (rawLabel === undefined) return fail(`Field "options[${index}].label" is required.`);
    if (typeof rawLabel !== "string") return fail(`Field "options[${index}].label" must be a string.`);
    const label = rawLabel.trim().toWellFormed();
    if (label.length < 1 || label.length > CHOICE_OPTION_LABEL_MAX) {
      return fail(
        `Field "options[${index}].label" must be 1 to ${CHOICE_OPTION_LABEL_MAX} characters after trimming.`,
      );
    }
    if (labels.has(label)) return fail(`Option labels must not be duplicated.`);
    labels.add(label);
    let optionDetail = "";
    const rawOptionDetail = item["detail"];
    if (rawOptionDetail !== undefined) {
      if (typeof rawOptionDetail !== "string") return fail(`Field "options[${index}].detail" must be a string.`);
      optionDetail = rawOptionDetail.trim().toWellFormed();
      if (optionDetail.length > CHOICE_OPTION_DETAIL_MAX) {
        return fail(
          `Field "options[${index}].detail" must be at most ${CHOICE_OPTION_DETAIL_MAX} characters.`,
        );
      }
    }
    options.push({ id: String(index + 1), label, detail: optionDetail });
  }

  let recommendedOptionId: string | null = null;
  const rawRecommended = parsed["recommended"];
  if (rawRecommended !== undefined) {
    if (
      typeof rawRecommended !== "number" ||
      !Number.isInteger(rawRecommended) ||
      rawRecommended < 1 ||
      rawRecommended > options.length
    ) {
      return fail(`Field "recommended" must be an integer from 1 to ${options.length}.`);
    }
    recommendedOptionId = String(rawRecommended);
  }

  let actionLabel = "Choose";
  const rawActionLabel = parsed["actionLabel"];
  if (rawActionLabel !== undefined) {
    if (typeof rawActionLabel !== "string") return fail('Field "actionLabel" must be a string.');
    actionLabel = rawActionLabel.trim().toWellFormed();
    if (actionLabel.length < 1 || actionLabel.length > CHOICE_ACTION_LABEL_MAX) {
      return fail(
        `Field "actionLabel" must be 1 to ${CHOICE_ACTION_LABEL_MAX} characters after trimming.`,
      );
    }
  }

  return {
    ok: true,
    value: { question, detail, options, recommendedOptionId, actionLabel },
  };
}
