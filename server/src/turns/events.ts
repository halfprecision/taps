import type { MessageBlock } from "../domain/blocks.ts";
import type { ApiMessage } from "../domain/types.ts";

export interface TurnError {
  readonly code: string;
  readonly message: string;
}

export type TurnEvent =
  | { readonly type: "turn.started"; readonly turnId: string; readonly chatId: string; readonly message: ApiMessage }
  | { readonly type: "message.started"; readonly turnId: string; readonly message: ApiMessage }
  | {
      readonly type: "block.started";
      readonly turnId: string;
      readonly messageId: string;
      readonly index: number;
      readonly block: MessageBlock;
    }
  | {
      readonly type: "block.delta";
      readonly turnId: string;
      readonly messageId: string;
      readonly index: number;
      readonly delta: { readonly type: "text"; readonly text: string };
    }
  | {
      readonly type: "block.completed";
      readonly turnId: string;
      readonly messageId: string;
      readonly index: number;
      readonly block: MessageBlock;
    }
  | { readonly type: "message.completed"; readonly turnId: string; readonly message: ApiMessage }
  | { readonly type: "message.failed"; readonly turnId: string; readonly message: ApiMessage; readonly error: TurnError }
  | { readonly type: "turn.completed"; readonly turnId: string }
  | { readonly type: "turn.failed"; readonly turnId: string; readonly error: TurnError };
