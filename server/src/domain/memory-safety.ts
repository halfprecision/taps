import { createHash } from "node:crypto";

const PAYMENT_CARD_RUN = /\d+(?:[\s-]+\d+)*/g;

function luhnValid(digits: string): boolean {
  let sum = 0;
  let double = false;
  for (let i = digits.length - 1; i >= 0; i -= 1) {
    let value = digits.charCodeAt(i) - 48;
    if (value < 0 || value > 9) return false;
    if (double) {
      value *= 2;
      if (value > 9) value -= 9;
    }
    sum += value;
    double = !double;
  }
  return sum % 10 === 0;
}

function hasCardIssuerPrefix(digits: string): boolean {
  if (digits.startsWith("4")) return true;
  if (/^5[1-5]/.test(digits)) return true;
  if (digits.length >= 4) {
    const first4 = Number(digits.slice(0, 4));
    if (first4 >= 2221 && first4 <= 2720) return true;
    if (first4 >= 3528 && first4 <= 3589) return true;
    if (first4 >= 644 && first4 <= 649) return true;
  }
  if (digits.startsWith("34") || digits.startsWith("37")) return true;
  if (digits.startsWith("300") || digits.startsWith("301") || digits.startsWith("302")) return true;
  if (digits.startsWith("303") || digits.startsWith("304") || digits.startsWith("305")) return true;
  if (digits.startsWith("36") || digits.startsWith("38")) return true;
  if (digits.startsWith("6011") || digits.startsWith("65")) return true;
  if (digits.startsWith("62")) return true;
  if (digits.startsWith("50") || digits.startsWith("56") || digits.startsWith("57")) return true;
  if (digits.startsWith("58") || digits.startsWith("59")) return true;
  if (digits.startsWith("60") || digits.startsWith("61") || digits.startsWith("63")) return true;
  if (digits.startsWith("66") || digits.startsWith("67") || digits.startsWith("68") || digits.startsWith("69")) {
    return true;
  }
  return false;
}

export function isPaymentCardNumber(digits: string): boolean {
  if (!/^\d{13,19}$/.test(digits)) return false;
  if (!hasCardIssuerPrefix(digits)) return false;
  return luhnValid(digits);
}

export function containsPaymentCard(text: string): boolean {
  PAYMENT_CARD_RUN.lastIndex = 0;
  let match: RegExpExecArray | null;
  while ((match = PAYMENT_CARD_RUN.exec(text)) !== null) {
    const digits = match[0].replace(/\D/g, "");
    for (let start = 0; start < digits.length; start += 1) {
      for (let length = 13; length <= 19; length += 1) {
        const end = start + length;
        if (end > digits.length) break;
        if (isPaymentCardNumber(digits.slice(start, end))) return true;
      }
    }
  }
  return false;
}

const SECRET_PATTERNS: readonly RegExp[] = [
  /-----BEGIN [^-]*PRIVATE KEY-----/,
  /https?:\/\/[^\s/@]+:[^\s/@]+@/i,
  /\bBearer\s+[A-Za-z0-9+/_.=:~-]{8,}/i,
  /sk-(?:proj-|ant-)?[A-Za-z0-9_-]{12,}/,
  /gh[pousr]_[A-Za-z0-9]{16,}/,
  /github_pat_[A-Za-z0-9_]{20,}/,
  /xox[baprs]-[A-Za-z0-9-]{12,}/,
  /(?:AKIA|ASIA)[0-9A-Z]{16}/,
  /AIza[0-9A-Za-z_-]{30,}/,
  /glpat-[A-Za-z0-9_-]{20,}/,
  /eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+/,
  /\b(?:password|passwd|pwd|passphrase|api[_ -]?key|access[_ -]?token|refresh[_ -]?token|id[_ -]?token|auth[_ -]?token|session[_ -]?token|private[_ -]?key|client[_ -]?secret|signing[_ -]?key|master[_ -]?key|vault[_ -]?key|bot[_ -]?token|totp[_ -]?secret|otp[_ -]?code|cvv|cvc)\s*(?:[:=]|\bis\b)\s*["']?[^\s"',;}{]{3,}/i,
  /\b(?:secret|token|pin)\s*[:=]\s*["']?[^\s"',;}{]{4,}/i,
];

const BASIC_AUTH = /\bBasic\s+([A-Za-z0-9+/=]{8,})/gi;

function containsBasicAuth(text: string): boolean {
  BASIC_AUTH.lastIndex = 0;
  let match: RegExpExecArray | null;
  while ((match = BASIC_AUTH.exec(text)) !== null) {
    const encoded = match[1] ?? "";
    try {
      const decoded = Buffer.from(encoded, "base64");
      if (decoded.includes(0x3a)) return true;
    } catch {
      // Not base64: not an auth header value.
    }
  }
  return false;
}

function containsSecretInText(text: string): boolean {
  if (containsBasicAuth(text)) return true;
  for (const pattern of SECRET_PATTERNS) {
    if (pattern.test(text)) return true;
  }
  return containsPaymentCard(text);
}

/** Checks text for credential shapes, auth headers, private key blocks and payment card numbers. */
export function containsSecret(...texts: Array<string | null | undefined>): boolean {
  for (const text of texts) {
    if (text === null || text === undefined || text.length === 0) continue;
    if (containsSecretInText(text)) return true;
    const unwrapped = text.replace(/[^\S\n]*\n\s*/g, "");
    if (unwrapped !== text && containsSecretInText(unwrapped)) return true;
  }
  return false;
}

const REDACTION_PATTERNS: readonly RegExp[] = [
  /-----BEGIN [^-]*PRIVATE KEY-----[\s\S]*?-----END [^-]*PRIVATE KEY-----/g,
  /-----BEGIN [^-]*PRIVATE KEY-----/g,
  /https?:\/\/[^\s/@]+:[^\s/@]+@/gi,
  /\bBearer\s+[A-Za-z0-9+/_.=:~-]{8,}/gi,
  /\bBasic\s+[A-Za-z0-9+/=]{8,}/gi,
  /sk-(?:proj-|ant-)?[A-Za-z0-9_-]{12,}/g,
  /gh[pousr]_[A-Za-z0-9]{16,}/g,
  /github_pat_[A-Za-z0-9_]{20,}/g,
  /xox[baprs]-[A-Za-z0-9-]{12,}/g,
  /(?:AKIA|ASIA)[0-9A-Z]{16}/g,
  /AIza[0-9A-Za-z_-]{30,}/g,
  /glpat-[A-Za-z0-9_-]{20,}/g,
  /eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+/g,
  /\b(?:password|passwd|pwd|passphrase|api[_ -]?key|access[_ -]?token|refresh[_ -]?token|id[_ -]?token|auth[_ -]?token|session[_ -]?token|private[_ -]?key|client[_ -]?secret|signing[_ -]?key|master[_ -]?key|vault[_ -]?key|bot[_ -]?token|totp[_ -]?secret|otp[_ -]?code|cvv|cvc)\s*(?:[:=]|\bis\b)\s*["']?[^\s"',;}{]{3,}/gi,
  /\b(?:secret|token|pin)\s*[:=]\s*["']?[^\s"',;}{]{4,}/gi,
];

function redactPass(text: string): string {
  let out = text;
  for (const pattern of REDACTION_PATTERNS) {
    pattern.lastIndex = 0;
    if (pattern.source.includes("Basic")) {
      out = out.replace(pattern, (match) => {
        const token = match.replace(/^\s*Basic\s+/i, "");
        try {
          const decoded = Buffer.from(token, "base64");
          return decoded.includes(0x3a) ? "[redacted]" : match;
        } catch {
          return match;
        }
      });
      continue;
    }
    out = out.replace(pattern, "[redacted]");
  }
  out = out.replace(PAYMENT_CARD_RUN, (run) => {
    const digits = run.replace(/\D/g, "");
    for (let start = 0; start < digits.length; start += 1) {
      for (let length = 13; length <= 19; length += 1) {
        const end = start + length;
        if (end > digits.length) break;
        if (isPaymentCardNumber(digits.slice(start, end))) return "[redacted]";
      }
    }
    return run;
  });
  return out;
}

export function redactSecrets(text: string): string {
  const direct = redactPass(text);
  if (!containsSecret(direct)) return direct;
  const unwrapped = text.replace(/[^\S\n]*\n\s*/g, "");
  return redactPass(unwrapped);
}

export function foldQuote(value: string): string {
  return value
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "")
    .replace(/[\u201c\u201d\u00ab\u00bb\u201e\u201f]/g, '"')
    .replace(/[\u2018\u2019\u201a\u201b\u2039\u203a]/g, "'")
    .replace(/\s+/g, " ")
    .trim()
    .toLowerCase();
}

export function quoteAppearsInMessage(quote: string, messageText: string): boolean {
  const foldedQuote = foldQuote(quote);
  if (foldedQuote.length === 0) return false;
  return foldQuote(messageText).includes(foldedQuote);
}

const FACT_SEGMENTER = new Intl.Segmenter(undefined, { granularity: "word" });

export function normalizeFactKey(value: string): string {
  const folded = value
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "")
    .toLowerCase();
  const tokens: string[] = [];
  for (const part of FACT_SEGMENTER.segment(folded)) {
    if (part.isWordLike) tokens.push(part.segment);
  }
  return tokens.join(" ");
}

export function sameFact(a: string, b: string): boolean {
  const left = normalizeFactKey(a);
  if (left.length === 0) return false;
  return left === normalizeFactKey(b);
}

export function factFingerprint(text: string): string {
  const key = normalizeFactKey(text);
  if (key.length === 0) return "";
  return createHash("sha256").update(key).digest("hex");
}
