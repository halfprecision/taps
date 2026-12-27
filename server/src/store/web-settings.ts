import type { Database } from "bun:sqlite";
import type { ConfiguredWebSearchProvider } from "../config/web.ts";
import { nowIso } from "../domain/types.ts";

export interface StoredWebSettings {
  readonly provider: ConfiguredWebSearchProvider | null;
  readonly braveApiKey: string | null;
  readonly tavilyApiKey: string | null;
  readonly searxngUrl: string | null;
  readonly updatedAt: string;
}

export interface WebSettingsPatch {
  readonly provider?: ConfiguredWebSearchProvider | null | undefined;
  readonly braveApiKey?: string | null | undefined;
  readonly tavilyApiKey?: string | null | undefined;
  readonly searxngUrl?: string | null | undefined;
}

interface WebSettingsRow {
  readonly provider: ConfiguredWebSearchProvider | null;
  readonly brave_api_key: string | null;
  readonly tavily_api_key: string | null;
  readonly searxng_url: string | null;
  readonly updated_at: string;
}

const COLUMNS = "provider, brave_api_key, tavily_api_key, searxng_url, updated_at";

function toSettings(row: WebSettingsRow): StoredWebSettings {
  return {
    provider: row.provider,
    braveApiKey: row.brave_api_key,
    tavilyApiKey: row.tavily_api_key,
    searxngUrl: row.searxng_url,
    updatedAt: row.updated_at,
  };
}

export function getStoredWebSettings(db: Database): StoredWebSettings | null {
  const row = db
    .query<WebSettingsRow, []>(`SELECT ${COLUMNS} FROM web_search_settings WHERE id = 1`)
    .get();
  return row === null ? null : toSettings(row);
}

export function upsertWebSettings(db: Database, patch: WebSettingsPatch): StoredWebSettings {
  const transaction = db.transaction(() => {
    const existing = getStoredWebSettings(db);
    const next: StoredWebSettings = {
      provider: patch.provider === undefined ? (existing?.provider ?? null) : patch.provider,
      braveApiKey: patch.braveApiKey === undefined ? (existing?.braveApiKey ?? null) : patch.braveApiKey,
      tavilyApiKey: patch.tavilyApiKey === undefined ? (existing?.tavilyApiKey ?? null) : patch.tavilyApiKey,
      searxngUrl: patch.searxngUrl === undefined ? (existing?.searxngUrl ?? null) : patch.searxngUrl,
      updatedAt: nowIso(),
    };
    db.run(
      `INSERT INTO web_search_settings (id, provider, brave_api_key, tavily_api_key, searxng_url, updated_at)
       VALUES (1, ?, ?, ?, ?, ?)
       ON CONFLICT(id) DO UPDATE SET
         provider = excluded.provider,
         brave_api_key = excluded.brave_api_key,
         tavily_api_key = excluded.tavily_api_key,
         searxng_url = excluded.searxng_url,
         updated_at = excluded.updated_at`,
      [next.provider, next.braveApiKey, next.tavilyApiKey, next.searxngUrl, next.updatedAt],
    );
    return next;
  });
  return transaction.immediate();
}
