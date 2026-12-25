import { describe, expect, test } from "bun:test";
import { PartialTextReader } from "../src/turns/send-message.ts";

const DOCS: readonly string[] = [
  '{"text":"hello world"}',
  '{"text":"line\\nbreak \\"quoted\\" \\\\ slash \\u0041"}' ,
  '{"text":"emoji \\uD83D\\uDE00 done"}',
  '{"text":"\\uD83D lone high and \\uDE00 lone low"}',
  '{"other":{"text":"nested"},"text":"real"}',
  '{"a":1,"b":[1,2,{"text":"no"}],"text":"yes","c":true}',
  '{"text":"  leading whitespace"}',
  '{"text":"tab\\tand\\u00e9 accent"}',
  '{ "text" : "spaced" , "extra" : [1, 2] }',
];

function readInFragments(doc: string, fragments: readonly string[]): string {
  const reader = new PartialTextReader();
  let out = "";
  for (const fragment of fragments) {
    out += reader.push(fragment);
  }
  return out;
}

describe("PartialTextReader", () => {
  for (const doc of DOCS) {
    const expected = (JSON.parse(doc) as { text: string }).text.toWellFormed();

    test(`whole document: ${doc}`, () => {
      expect(readInFragments(doc, [doc])).toBe(expected);
    });

    test(`every two-way split: ${doc}`, () => {
      for (let i = 0; i <= doc.length; i++) {
        const out = readInFragments(doc, [doc.slice(0, i), doc.slice(i)]);
        expect(out).toBe(expected);
      }
    });

    test(`one-character fragments: ${doc}`, () => {
      const fragments: string[] = [];
      for (let i = 0; i < doc.length; i++) {
        fragments.push(doc.slice(i, i + 1));
      }
      expect(readInFragments(doc, fragments)).toBe(expected);
    });
  }

  test("malformed input never throws and stops returning text", () => {
    const reader = new PartialTextReader();
    expect(() => reader.push('{"text":"a\\q"}')).not.toThrow();
    expect(reader.push('{"text":"more"}')).toBe("");
    const broken = new PartialTextReader();
    expect(() => broken.push('{"text":"\\u12')).not.toThrow();
    expect(broken.push('ZZZ"}')).toBe("");
    const notObject = new PartialTextReader();
    expect(notObject.push('["text","x"]')).toBe("");
  });

  test("a nested text key before the real one is not captured", () => {
    const reader = new PartialTextReader();
    const out = reader.push('{"a":{"text":"nested"},"text":"real"}');
    expect(out).toBe("real");
  });

  test("never returns half of a surrogate pair, whatever the split", () => {
    const doc = '{"text":"a\\ud83d\\ude00b\\ud83dc"}';
    for (let i = 0; i <= doc.length; i++) {
      const reader = new PartialTextReader();
      const parts = [reader.push(doc.slice(0, i)), reader.push(doc.slice(i))];
      expect(parts.every((part) => part.isWellFormed())).toBe(true);
      expect(parts.join("")).toBe("a\u{1F600}b\uFFFDc");
    }
  });
});
