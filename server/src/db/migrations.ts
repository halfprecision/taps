import type { Database } from "bun:sqlite";

export interface Migration {
  readonly version: number;
  up(db: Database): void;
}

export const SCHEMA_VERSION = 13;

const VERSION_1: Migration = {
  version: 1,
  up(db) {
    // Full-text search is required by memory recall later on, so check it is available now.
    db.run("CREATE VIRTUAL TABLE IF NOT EXISTS search_bootstrap USING fts5(content)");
    db.run("DROP TABLE search_bootstrap");
  },
};

const SCHEMA_V2: readonly string[] = [
  `CREATE TABLE bots (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    instructions TEXT NOT NULL DEFAULT '',
    provider TEXT NOT NULL,
    model TEXT NOT NULL,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
  ) STRICT`,
  `CREATE TABLE chats (
    id TEXT PRIMARY KEY,
    bot_id TEXT NOT NULL REFERENCES bots(id) ON DELETE CASCADE,
    title TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
  ) STRICT`,
  `CREATE INDEX chats_bot_updated ON chats (bot_id, updated_at)`,
  `CREATE TABLE turns (
    id TEXT PRIMARY KEY,
    chat_id TEXT NOT NULL REFERENCES chats(id) ON DELETE CASCADE,
    status TEXT NOT NULL CHECK (status IN ('running', 'completed', 'failed', 'aborted')),
    provider TEXT NOT NULL,
    model TEXT NOT NULL,
    error_code TEXT,
    error_message TEXT,
    started_at TEXT NOT NULL,
    finished_at TEXT
  ) STRICT`,
  `CREATE UNIQUE INDEX turns_one_running ON turns (chat_id) WHERE status = 'running'`,
  `CREATE INDEX turns_chat ON turns (chat_id)`,
  `CREATE TABLE messages (
    id TEXT PRIMARY KEY,
    chat_id TEXT NOT NULL REFERENCES chats(id) ON DELETE CASCADE,
    turn_id TEXT NOT NULL REFERENCES turns(id) ON DELETE CASCADE,
    seq INTEGER NOT NULL,
    role TEXT NOT NULL CHECK (role IN ('user', 'assistant')),
    visibility TEXT NOT NULL CHECK (visibility IN ('visible', 'internal')),
    status TEXT NOT NULL CHECK (status IN ('streaming', 'complete', 'failed', 'aborted')),
    created_at TEXT NOT NULL,
    completed_at TEXT,
    UNIQUE (chat_id, seq)
  ) STRICT`,
  `CREATE INDEX messages_turn ON messages (turn_id)`,
  `CREATE TABLE message_blocks (
    message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
    position INTEGER NOT NULL,
    type TEXT NOT NULL CHECK (type IN ('text', 'tool_call', 'tool_result', 'status', 'approval')),
    data TEXT NOT NULL CHECK (json_valid(data) AND json_type(data) = 'object'),
    PRIMARY KEY (message_id, position)
  ) STRICT`,
  `CREATE TABLE memory_nodes (
    num INTEGER PRIMARY KEY,
    id TEXT NOT NULL UNIQUE,
    bot_id TEXT REFERENCES bots(id) ON DELETE CASCADE,
    title TEXT NOT NULL,
    body TEXT NOT NULL,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
  ) STRICT`,
  `CREATE INDEX memory_nodes_bot ON memory_nodes (bot_id)`,
  `CREATE VIRTUAL TABLE memory_nodes_fts USING fts5(
    title,
    body,
    content='memory_nodes',
    content_rowid='num'
  )`,
  `CREATE TRIGGER memory_nodes_after_insert AFTER INSERT ON memory_nodes BEGIN
    INSERT INTO memory_nodes_fts (rowid, title, body) VALUES (new.num, new.title, new.body);
  END`,
  `CREATE TRIGGER memory_nodes_after_delete AFTER DELETE ON memory_nodes BEGIN
    INSERT INTO memory_nodes_fts (memory_nodes_fts, rowid, title, body) VALUES ('delete', old.num, old.title, old.body);
  END`,
  `CREATE TRIGGER memory_nodes_after_update AFTER UPDATE ON memory_nodes BEGIN
    INSERT INTO memory_nodes_fts (memory_nodes_fts, rowid, title, body) VALUES ('delete', old.num, old.title, old.body);
    INSERT INTO memory_nodes_fts (rowid, title, body) VALUES (new.num, new.title, new.body);
  END`,
  `CREATE TABLE vault_items (
    -- Values are always encrypted before they reach this table; plaintext secrets are never stored.
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL UNIQUE,
    ciphertext BLOB NOT NULL,
    nonce BLOB NOT NULL,
    key_id TEXT NOT NULL,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
  ) STRICT`,
  `CREATE TABLE audit_log (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    at TEXT NOT NULL,
    actor TEXT NOT NULL,
    action TEXT NOT NULL,
    subject_type TEXT,
    subject_id TEXT,
    detail TEXT NOT NULL DEFAULT '{}' CHECK (json_valid(detail) AND json_type(detail) = 'object')
  ) STRICT`,
  `CREATE TRIGGER audit_log_no_update BEFORE UPDATE ON audit_log BEGIN
    SELECT RAISE(ABORT, 'audit_log is append-only');
  END`,
  `CREATE TRIGGER audit_log_no_delete BEFORE DELETE ON audit_log BEGIN
    SELECT RAISE(ABORT, 'audit_log is append-only');
  END`,
  `CREATE TABLE sandboxes (
    id TEXT PRIMARY KEY,
    chat_id TEXT REFERENCES chats(id) ON DELETE SET NULL,
    kind TEXT NOT NULL CHECK (kind IN ('browser', 'desktop')),
    status TEXT NOT NULL CHECK (status IN ('starting', 'ready', 'stopped', 'failed')),
    created_at TEXT NOT NULL,
    last_used_at TEXT,
    expires_at TEXT
  ) STRICT`,
  `CREATE INDEX sandboxes_chat ON sandboxes (chat_id)`,
  `CREATE TABLE sandbox_events (
    id INTEGER PRIMARY KEY,
    sandbox_id TEXT NOT NULL REFERENCES sandboxes(id) ON DELETE CASCADE,
    at TEXT NOT NULL,
    type TEXT NOT NULL,
    detail TEXT NOT NULL DEFAULT '{}' CHECK (json_valid(detail) AND json_type(detail) = 'object')
  ) STRICT`,
  `CREATE INDEX sandbox_events_sandbox ON sandbox_events (sandbox_id)`,
];

const VERSION_2: Migration = {
  version: 2,
  up(db) {
    for (const statement of SCHEMA_V2) {
      db.run(statement);
    }
  },
};

const VERSION_3: Migration = {
  version: 3,
  up(db) {
    db.run("DROP TRIGGER memory_nodes_after_insert");
    db.run("DROP TRIGGER memory_nodes_after_delete");
    db.run("DROP TRIGGER memory_nodes_after_update");
    db.run("DROP TABLE memory_nodes_fts");
    db.run("ALTER TABLE memory_nodes ADD COLUMN path TEXT NOT NULL DEFAULT 'notes'");
    db.run("DROP INDEX memory_nodes_bot");
    db.run("CREATE INDEX memory_nodes_bot_path ON memory_nodes (bot_id, path)");
    db.run("CREATE INDEX memory_nodes_path ON memory_nodes (path)");
    db.run(`CREATE VIRTUAL TABLE memory_nodes_fts USING fts5(
      title,
      body,
      path,
      content='memory_nodes',
      content_rowid='num'
    )`);
    // Without secure-delete, words of deleted rows stay readable in the index file as dead entries.
    // Forgetting must remove them.
    db.run("INSERT INTO memory_nodes_fts (memory_nodes_fts, rank) VALUES ('secure-delete', 1)");
    db.run("INSERT INTO memory_nodes_fts (memory_nodes_fts) VALUES ('rebuild')");
    db.run(`CREATE TRIGGER memory_nodes_after_insert AFTER INSERT ON memory_nodes BEGIN
      INSERT INTO memory_nodes_fts (rowid, title, body, path) VALUES (new.num, new.title, new.body, new.path);
    END`);
    db.run(`CREATE TRIGGER memory_nodes_after_delete AFTER DELETE ON memory_nodes BEGIN
      INSERT INTO memory_nodes_fts (memory_nodes_fts, rowid, title, body, path)
      VALUES ('delete', old.num, old.title, old.body, old.path);
    END`);
    db.run(`CREATE TRIGGER memory_nodes_after_update AFTER UPDATE ON memory_nodes BEGIN
      INSERT INTO memory_nodes_fts (memory_nodes_fts, rowid, title, body, path)
      VALUES ('delete', old.num, old.title, old.body, old.path);
      INSERT INTO memory_nodes_fts (rowid, title, body, path) VALUES (new.num, new.title, new.body, new.path);
    END`);
  },
};

const SCHEMA_V4: readonly string[] = [
  `CREATE TABLE tasks (
    id TEXT PRIMARY KEY,
    bot_id TEXT NOT NULL REFERENCES bots(id) ON DELETE CASCADE,
    chat_id TEXT REFERENCES chats(id) ON DELETE SET NULL,
    title TEXT NOT NULL,
    prompt TEXT NOT NULL,
    status TEXT NOT NULL CHECK (status IN ('queued', 'running', 'waiting_approval', 'completed', 'failed', 'canceled')),
    summary TEXT,
    result TEXT,
    error_code TEXT,
    error_message TEXT,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    started_at TEXT,
    completed_at TEXT
  ) STRICT`,
  `CREATE INDEX tasks_status_created ON tasks (status, created_at)`,
  `CREATE INDEX tasks_bot_created ON tasks (bot_id, created_at)`,
  `CREATE INDEX tasks_chat_created ON tasks (chat_id, created_at)`,
  `CREATE TABLE task_events (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
    type TEXT NOT NULL CHECK (type IN ('created', 'started', 'progress', 'completed', 'failed', 'canceled')),
    message TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL
  ) STRICT`,
  `CREATE INDEX task_events_task ON task_events (task_id, id)`,
  `CREATE TRIGGER task_events_no_update BEFORE UPDATE ON task_events BEGIN
    SELECT RAISE(ABORT, 'task_events is append-only');
  END`,
];

const VERSION_4: Migration = {
  version: 4,
  up(db) {
    for (const statement of SCHEMA_V4) {
      db.run(statement);
    }
  },
};

const VERSION_5: Migration = {
  version: 5,
  up(db) {
    db.run(`CREATE TABLE managed_providers (
      id TEXT PRIMARY KEY,
      kind TEXT NOT NULL CHECK (kind IN ('chat-completions','codex-cli','claude-cli','vibe-cli')),
      name TEXT NOT NULL,
      base_url TEXT,
      api_key TEXT,
      default_model TEXT,
      enabled INTEGER NOT NULL DEFAULT 1 CHECK (enabled IN (0, 1)),
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL,
      CHECK ((kind = 'chat-completions') = (base_url IS NOT NULL)),
      CHECK (kind = 'chat-completions' OR api_key IS NULL)
    )`);
  },
};

const VERSION_6: Migration = {
  version: 6,
  up(db) {
    // Nothing references message_blocks, so rebuilding it inside this transaction is safe with foreign keys on.
    db.run(`CREATE TABLE message_blocks_new (
      message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
      position INTEGER NOT NULL,
      type TEXT NOT NULL CHECK (type IN ('text', 'tool_call', 'tool_result', 'status', 'approval', 'image', 'file')),
      data TEXT NOT NULL CHECK (json_valid(data) AND json_type(data) = 'object'),
      PRIMARY KEY (message_id, position)
    ) STRICT`);
    db.run(
      "INSERT INTO message_blocks_new (message_id, position, type, data) SELECT message_id, position, type, data FROM message_blocks",
    );
    db.run("DROP TABLE message_blocks");
    db.run("ALTER TABLE message_blocks_new RENAME TO message_blocks");
    db.run(`CREATE TABLE attachments (
      id TEXT PRIMARY KEY,
      -- SET NULL, not CASCADE: the row is the only record of the file on disk, so it must outlive its chat
      -- or a file would be orphaned. There is no chat delete route today.
      chat_id TEXT REFERENCES chats(id) ON DELETE SET NULL,
      message_id TEXT REFERENCES messages(id) ON DELETE SET NULL,
      filename TEXT NOT NULL,
      mime_type TEXT NOT NULL,
      size_bytes INTEGER NOT NULL CHECK (size_bytes > 0),
      sha256 TEXT NOT NULL,
      storage_path TEXT NOT NULL UNIQUE,
      created_at TEXT NOT NULL
    ) STRICT`);
    db.run("CREATE INDEX attachments_chat ON attachments (chat_id)");
    db.run("CREATE INDEX attachments_message ON attachments (message_id)");
  },
};

const SCHEMA_V7: readonly string[] = [
  `CREATE TABLE pages (
    id TEXT PRIMARY KEY,
    bot_id TEXT NOT NULL REFERENCES bots(id) ON DELETE CASCADE,
    -- SET NULL: a page outlives the chat it was written in.
    chat_id TEXT REFERENCES chats(id) ON DELETE SET NULL,
    title TEXT NOT NULL,
    summary TEXT NOT NULL DEFAULT '',
    content_type TEXT NOT NULL CHECK (content_type IN ('markdown', 'json-blocks', 'html-sandbox')),
    content TEXT NOT NULL,
    version INTEGER NOT NULL DEFAULT 1 CHECK (version >= 1),
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
  ) STRICT`,
  `CREATE INDEX pages_updated ON pages (updated_at)`,
  `CREATE INDEX pages_bot_updated ON pages (bot_id, updated_at)`,
  `CREATE INDEX pages_chat_updated ON pages (chat_id, updated_at)`,
  `CREATE TABLE page_revisions (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    page_id TEXT NOT NULL REFERENCES pages(id) ON DELETE CASCADE,
    version INTEGER NOT NULL CHECK (version >= 1),
    title TEXT NOT NULL,
    summary TEXT NOT NULL,
    content_type TEXT NOT NULL CHECK (content_type IN ('markdown', 'json-blocks', 'html-sandbox')),
    content TEXT NOT NULL,
    author TEXT NOT NULL CHECK (author IN ('user', 'assistant')),
    created_at TEXT NOT NULL,
    UNIQUE (page_id, version)
  ) STRICT`,
  `CREATE TRIGGER page_revisions_no_update BEFORE UPDATE ON page_revisions BEGIN
    SELECT RAISE(ABORT, 'page_revisions is append-only');
  END`,
  // A cascade deletes the page row first, so this guard lets page and bot
  // deletes clean up revisions while never dropping one revision directly.
  `CREATE TRIGGER page_revisions_no_delete BEFORE DELETE ON page_revisions
  WHEN EXISTS (SELECT 1 FROM pages WHERE id = old.page_id) BEGIN
    SELECT RAISE(ABORT, 'page_revisions is append-only');
  END`,
];

const VERSION_7: Migration = {
  version: 7,
  up(db) {
    for (const statement of SCHEMA_V7) {
      db.run(statement);
    }
  },
};

const VERSION_8: Migration = {
  version: 8,
  up(db) {
    db.run(`CREATE TABLE mcp_connectors (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      transport TEXT NOT NULL CHECK (transport IN ('streamable-http', 'stdio')),
      url TEXT,
      headers_json TEXT CHECK (headers_json IS NULL OR (json_valid(headers_json) AND json_type(headers_json) = 'object')),
      command TEXT,
      args_json TEXT CHECK (args_json IS NULL OR (json_valid(args_json) AND json_type(args_json) = 'array')),
      env_json TEXT CHECK (env_json IS NULL OR (json_valid(env_json) AND json_type(env_json) = 'object')),
      enabled INTEGER NOT NULL DEFAULT 1 CHECK (enabled IN (0, 1)),
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL,
      CHECK ((transport = 'streamable-http') = (url IS NOT NULL)),
      CHECK ((transport = 'streamable-http') = (headers_json IS NOT NULL)),
      CHECK ((transport = 'stdio') = (command IS NOT NULL)),
      CHECK ((transport = 'stdio') = (args_json IS NOT NULL)),
      CHECK ((transport = 'stdio') = (env_json IS NOT NULL))
    ) STRICT`);
  },
};

const VERSION_9: Migration = {
  version: 9,
  up(db) {
    db.run(
      "ALTER TABLE mcp_connectors ADD COLUMN approval TEXT NOT NULL DEFAULT 'changes' CHECK (approval IN ('changes', 'always', 'never'))",
    );
    db.run(`CREATE TABLE config_connector_settings (
      connector_id TEXT PRIMARY KEY,
      approval TEXT NOT NULL CHECK (approval IN ('changes', 'always', 'never')),
      updated_at TEXT NOT NULL
    ) STRICT`);
    db.run(`CREATE TABLE approvals (
      id TEXT PRIMARY KEY,
      bot_id TEXT NOT NULL REFERENCES bots(id) ON DELETE CASCADE,
      chat_id TEXT REFERENCES chats(id) ON DELETE SET NULL,
      task_id TEXT REFERENCES tasks(id) ON DELETE SET NULL,
      turn_id TEXT REFERENCES turns(id) ON DELETE SET NULL,
      origin TEXT NOT NULL CHECK (origin IN ('chat', 'task')),
      kind TEXT NOT NULL CHECK (kind IN ('action', 'choice')),
      title TEXT NOT NULL,
      detail TEXT NOT NULL DEFAULT '',
      facts_json TEXT NOT NULL CHECK (json_valid(facts_json) AND json_type(facts_json) = 'array'),
      facts_cut INTEGER NOT NULL DEFAULT 0 CHECK (facts_cut IN (0, 1)),
      options_json TEXT NOT NULL CHECK (json_valid(options_json) AND json_type(options_json) = 'array'),
      recommended_option_id TEXT,
      selected_option_id TEXT,
      action_label TEXT NOT NULL,
      risk TEXT NOT NULL CHECK (risk IN ('normal', 'permanent')),
      connector_id TEXT,
      connector_name TEXT,
      tool_name TEXT,
      arguments_json TEXT CHECK (arguments_json IS NULL OR (json_valid(arguments_json) AND json_type(arguments_json) = 'object')),
      connection_hash TEXT,
      call_id TEXT NOT NULL,
      call_name TEXT NOT NULL,
      call_arguments TEXT NOT NULL,
      status TEXT NOT NULL CHECK (status IN ('pending', 'approved', 'denied', 'expired', 'canceled')),
      execution TEXT NOT NULL DEFAULT 'none' CHECK (execution IN ('none', 'ready', 'running', 'succeeded', 'failed', 'unknown', 'skipped')),
      created_at TEXT NOT NULL,
      expires_at TEXT NOT NULL,
      answered_at TEXT,
      executed_at TEXT,
      CHECK ((kind = 'action') = (connector_id IS NOT NULL AND tool_name IS NOT NULL AND arguments_json IS NOT NULL AND connection_hash IS NOT NULL))
    ) STRICT`);
    db.run("CREATE INDEX approvals_status_created ON approvals (status, created_at)");
    db.run("CREATE INDEX approvals_chat_created ON approvals (chat_id, created_at)");
    db.run("CREATE INDEX approvals_task ON approvals (task_id)");
    db.run(
      "CREATE UNIQUE INDEX approvals_one_pending_task ON approvals (task_id) WHERE status = 'pending' AND task_id IS NOT NULL",
    );
    db.run(`CREATE TABLE task_checkpoints (
      task_id TEXT PRIMARY KEY REFERENCES tasks(id) ON DELETE CASCADE,
      approval_id TEXT NOT NULL REFERENCES approvals(id) ON DELETE CASCADE,
      state_json TEXT NOT NULL CHECK (json_valid(state_json) AND json_type(state_json) = 'object'),
      updated_at TEXT NOT NULL
    ) STRICT`);
  },
};

const VERSION_10: Migration = {
  version: 10,
  up(db) {
    db.run(`CREATE TABLE routines (
      id TEXT PRIMARY KEY,
      bot_id TEXT NOT NULL REFERENCES bots(id) ON DELETE CASCADE,
      title TEXT NOT NULL,
      prompt TEXT NOT NULL,
      schedule_type TEXT NOT NULL CHECK (schedule_type IN ('cron', 'interval')),
      cron_expression TEXT,
      interval_minutes INTEGER,
      time_zone TEXT NOT NULL,
      enabled INTEGER NOT NULL DEFAULT 1 CHECK (enabled IN (0, 1)),
      next_run_at TEXT,
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL,
      CHECK ((schedule_type = 'cron') = (cron_expression IS NOT NULL AND interval_minutes IS NULL)),
      CHECK ((schedule_type = 'interval') = (interval_minutes IS NOT NULL AND cron_expression IS NULL AND interval_minutes >= 15))
    ) STRICT`);
    db.run("CREATE INDEX routines_bot_created ON routines (bot_id, created_at)");
    db.run(
      "CREATE INDEX routines_enabled_next ON routines (enabled, next_run_at) WHERE enabled = 1 AND next_run_at IS NOT NULL",
    );
    db.run("ALTER TABLE tasks ADD COLUMN routine_id TEXT REFERENCES routines(id) ON DELETE SET NULL");
    db.run(
      "CREATE INDEX tasks_routine_created ON tasks (routine_id, created_at) WHERE routine_id IS NOT NULL",
    );
    db.run(`CREATE TABLE routine_runs (
      id TEXT PRIMARY KEY,
      routine_id TEXT NOT NULL REFERENCES routines(id) ON DELETE CASCADE,
      task_id TEXT REFERENCES tasks(id) ON DELETE SET NULL,
      trigger TEXT NOT NULL CHECK (trigger IN ('scheduled', 'manual')),
      status TEXT NOT NULL CHECK (status IN ('queued', 'running', 'waiting_approval', 'completed', 'failed', 'canceled', 'skipped')),
      scheduled_for TEXT,
      skip_reason TEXT CHECK (skip_reason IS NULL OR skip_reason IN ('still_running', 'server_offline')),
      summary TEXT,
      error_message TEXT,
      started_at TEXT NOT NULL,
      completed_at TEXT,
      CHECK ((status = 'skipped') = (skip_reason IS NOT NULL)),
      CHECK (status != 'skipped' OR task_id IS NULL)
    ) STRICT`);
    // rowid cannot appear in an SQLite index key; SQLite keeps it implicitly as the tie-breaker.
    db.run("CREATE INDEX routine_runs_routine_started ON routine_runs (routine_id, started_at DESC)");
    db.run("CREATE INDEX routine_runs_task ON routine_runs (task_id) WHERE task_id IS NOT NULL");
    db.run(
      "CREATE UNIQUE INDEX routine_runs_unique_slot ON routine_runs (routine_id, scheduled_for) WHERE scheduled_for IS NOT NULL",
    );
  },
};

const VERSION_11: Migration = {
  version: 11,
  up(db) {
    db.run(
      "ALTER TABLE memory_nodes ADD COLUMN status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'archived'))",
    );
    db.run(
      "ALTER TABLE memory_nodes ADD COLUMN confidence TEXT NOT NULL DEFAULT 'confirmed' CHECK (confidence IN ('confirmed', 'inferred'))",
    );
    db.run(
      "ALTER TABLE memory_nodes ADD COLUMN origin TEXT NOT NULL DEFAULT 'user' CHECK (origin IN ('user', 'tool', 'auto', 'import'))",
    );
    db.run("ALTER TABLE memory_nodes ADD COLUMN source_chat_id TEXT REFERENCES chats(id) ON DELETE SET NULL");
    db.run("ALTER TABLE memory_nodes ADD COLUMN source_message_id TEXT REFERENCES messages(id) ON DELETE SET NULL");
    db.run("ALTER TABLE memory_nodes ADD COLUMN source_quote TEXT");
    db.run("ALTER TABLE memory_nodes ADD COLUMN expires_at TEXT");
    db.run("ALTER TABLE memory_nodes ADD COLUMN archived_at TEXT");
    db.run(
      "ALTER TABLE memory_nodes ADD COLUMN archive_reason TEXT CHECK (archive_reason IS NULL OR archive_reason IN ('manual', 'expired', 'duplicate', 'superseded', 'obsolete', 'contradicted', 'stale'))",
    );
    db.run("ALTER TABLE memory_nodes ADD COLUMN superseded_by TEXT REFERENCES memory_nodes(id) ON DELETE SET NULL");
    db.run("CREATE INDEX memory_nodes_bot_status_updated ON memory_nodes (bot_id, status, updated_at DESC)");
    db.run(
      "CREATE INDEX memory_nodes_status_expires ON memory_nodes (status, expires_at) WHERE status = 'active' AND expires_at IS NOT NULL",
    );
    db.run("CREATE INDEX memory_nodes_superseded_by ON memory_nodes (superseded_by) WHERE superseded_by IS NOT NULL");
    db.run(`CREATE TABLE memory_settings (
      scope_key TEXT PRIMARY KEY,
      bot_id TEXT UNIQUE REFERENCES bots(id) ON DELETE CASCADE,
      learning_paused INTEGER CHECK (learning_paused IS NULL OR learning_paused IN (0, 1)),
      allow_sensitive INTEGER CHECK (allow_sensitive IS NULL OR allow_sensitive IN (0, 1)),
      memory_provider TEXT,
      memory_model TEXT,
      learning_watermark TEXT,
      generation INTEGER NOT NULL DEFAULT 0 CHECK (generation >= 0),
      forget_generation INTEGER NOT NULL DEFAULT 0 CHECK (forget_generation >= 0),
      updated_at TEXT NOT NULL,
      CHECK ((scope_key = 'global' AND bot_id IS NULL) OR (bot_id IS NOT NULL AND scope_key = bot_id)),
      CHECK ((memory_provider IS NULL) = (memory_model IS NULL))
    ) STRICT`);
    db.run(`CREATE TABLE memory_processed_messages (
      message_id TEXT PRIMARY KEY REFERENCES messages(id) ON DELETE CASCADE,
      bot_id TEXT NOT NULL REFERENCES bots(id) ON DELETE CASCADE,
      chat_id TEXT NOT NULL REFERENCES chats(id) ON DELETE CASCADE,
      status TEXT NOT NULL CHECK (status IN ('processed', 'skipped', 'failed')),
      attempts INTEGER NOT NULL DEFAULT 1 CHECK (attempts >= 1),
      processed_at TEXT NOT NULL
    ) STRICT`);
    db.run("CREATE INDEX memory_processed_bot_status ON memory_processed_messages (bot_id, status)");
    // Pre-upgrade history must not be swept by background learning.
    db.run(`INSERT OR IGNORE INTO memory_processed_messages (message_id, bot_id, chat_id, status, attempts, processed_at)
      SELECT m.id, c.bot_id, m.chat_id, 'skipped', 1, strftime('%Y-%m-%dT%H:%M:%fZ', 'now')
      FROM messages m
      JOIN chats c ON c.id = m.chat_id
      WHERE m.role = 'user' AND m.visibility = 'visible'`);
    db.run(`CREATE TABLE memory_forgotten (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      bot_id TEXT REFERENCES bots(id) ON DELETE CASCADE,
      scope_key TEXT NOT NULL,
      fingerprint TEXT NOT NULL,
      forgotten_at TEXT NOT NULL,
      CHECK ((scope_key = 'global' AND bot_id IS NULL) OR (bot_id IS NOT NULL AND scope_key = bot_id)),
      UNIQUE (scope_key, fingerprint)
    ) STRICT`);
    db.run("CREATE INDEX memory_forgotten_scope ON memory_forgotten (scope_key, fingerprint)");
  },
};

const VERSION_12: Migration = {
  version: 12,
  up(db) {
    db.run(`CREATE VIRTUAL TABLE chats_fts USING fts5(
      title,
      content='chats',
      content_rowid='rowid'
    )`);
    db.run("INSERT INTO chats_fts (chats_fts, rank) VALUES ('secure-delete', 1)");
    db.run("INSERT INTO chats_fts (chats_fts) VALUES ('rebuild')");
    db.run(`CREATE TRIGGER chats_fts_after_insert AFTER INSERT ON chats BEGIN
      INSERT INTO chats_fts (rowid, title) VALUES (new.rowid, new.title);
    END`);
    db.run(`CREATE TRIGGER chats_fts_after_delete AFTER DELETE ON chats BEGIN
      INSERT INTO chats_fts (chats_fts, rowid, title) VALUES ('delete', old.rowid, old.title);
    END`);
    db.run(`CREATE TRIGGER chats_fts_after_update AFTER UPDATE ON chats BEGIN
      INSERT INTO chats_fts (chats_fts, rowid, title) VALUES ('delete', old.rowid, old.title);
      INSERT INTO chats_fts (rowid, title) VALUES (new.rowid, new.title);
    END`);

    db.run(`CREATE VIRTUAL TABLE pages_fts USING fts5(
      title,
      summary,
      content,
      content='pages',
      content_rowid='rowid'
    )`);
    db.run("INSERT INTO pages_fts (pages_fts, rank) VALUES ('secure-delete', 1)");
    db.run("INSERT INTO pages_fts (pages_fts) VALUES ('rebuild')");
    db.run(`CREATE TRIGGER pages_fts_after_insert AFTER INSERT ON pages BEGIN
      INSERT INTO pages_fts (rowid, title, summary, content) VALUES (new.rowid, new.title, new.summary, new.content);
    END`);
    db.run(`CREATE TRIGGER pages_fts_after_delete AFTER DELETE ON pages BEGIN
      INSERT INTO pages_fts (pages_fts, rowid, title, summary, content)
      VALUES ('delete', old.rowid, old.title, old.summary, old.content);
    END`);
    db.run(`CREATE TRIGGER pages_fts_after_update AFTER UPDATE ON pages BEGIN
      INSERT INTO pages_fts (pages_fts, rowid, title, summary, content)
      VALUES ('delete', old.rowid, old.title, old.summary, old.content);
      INSERT INTO pages_fts (rowid, title, summary, content) VALUES (new.rowid, new.title, new.summary, new.content);
    END`);

    db.run(`CREATE VIRTUAL TABLE tasks_fts USING fts5(
      title,
      prompt,
      summary,
      result,
      content='tasks',
      content_rowid='rowid'
    )`);
    db.run("INSERT INTO tasks_fts (tasks_fts, rank) VALUES ('secure-delete', 1)");
    db.run("INSERT INTO tasks_fts (tasks_fts) VALUES ('rebuild')");
    db.run(`CREATE TRIGGER tasks_fts_after_insert AFTER INSERT ON tasks BEGIN
      INSERT INTO tasks_fts (rowid, title, prompt, summary, result)
      VALUES (new.rowid, new.title, new.prompt, new.summary, new.result);
    END`);
    db.run(`CREATE TRIGGER tasks_fts_after_delete AFTER DELETE ON tasks BEGIN
      INSERT INTO tasks_fts (tasks_fts, rowid, title, prompt, summary, result)
      VALUES ('delete', old.rowid, old.title, old.prompt, old.summary, old.result);
    END`);
    db.run(`CREATE TRIGGER tasks_fts_after_update AFTER UPDATE ON tasks BEGIN
      INSERT INTO tasks_fts (tasks_fts, rowid, title, prompt, summary, result)
      VALUES ('delete', old.rowid, old.title, old.prompt, old.summary, old.result);
      INSERT INTO tasks_fts (rowid, title, prompt, summary, result)
      VALUES (new.rowid, new.title, new.prompt, new.summary, new.result);
    END`);

    db.run(`CREATE VIRTUAL TABLE message_blocks_fts USING fts5(
      message_id UNINDEXED,
      position UNINDEXED,
      body
    )`);
    db.run("INSERT INTO message_blocks_fts (message_blocks_fts, rank) VALUES ('secure-delete', 1)");
    db.run(`INSERT INTO message_blocks_fts (rowid, message_id, position, body)
      SELECT mb.rowid, mb.message_id, mb.position, COALESCE(json_extract(mb.data, '$.text'), '')
      FROM message_blocks mb
      JOIN messages m ON m.id = mb.message_id
      WHERE mb.type = 'text' AND m.visibility = 'visible'`);
    db.run(`CREATE TRIGGER message_blocks_fts_after_insert AFTER INSERT ON message_blocks
      WHEN new.type = 'text' AND EXISTS (
        SELECT 1 FROM messages m WHERE m.id = new.message_id AND m.visibility = 'visible'
      )
      BEGIN
        INSERT INTO message_blocks_fts (rowid, message_id, position, body)
        VALUES (new.rowid, new.message_id, new.position, COALESCE(json_extract(new.data, '$.text'), ''));
      END`);
    db.run(`CREATE TRIGGER message_blocks_fts_after_delete AFTER DELETE ON message_blocks BEGIN
      DELETE FROM message_blocks_fts WHERE rowid = old.rowid;
    END`);
    db.run(`CREATE TRIGGER message_blocks_fts_after_update AFTER UPDATE ON message_blocks BEGIN
      DELETE FROM message_blocks_fts WHERE rowid = old.rowid;
      INSERT INTO message_blocks_fts (rowid, message_id, position, body)
      SELECT new.rowid, new.message_id, new.position, COALESCE(json_extract(new.data, '$.text'), '')
      WHERE new.type = 'text' AND EXISTS (
        SELECT 1 FROM messages m WHERE m.id = new.message_id AND m.visibility = 'visible'
      );
    END`);
    db.run(`CREATE TRIGGER messages_fts_after_visibility_update AFTER UPDATE OF visibility ON messages BEGIN
      DELETE FROM message_blocks_fts
      WHERE message_id = old.id
        AND old.visibility = 'visible'
        AND new.visibility != 'visible';
      INSERT INTO message_blocks_fts (rowid, message_id, position, body)
      SELECT mb.rowid, mb.message_id, mb.position, COALESCE(json_extract(mb.data, '$.text'), '')
      FROM message_blocks mb
      JOIN messages m ON m.id = mb.message_id
      WHERE mb.message_id = new.id
        AND mb.type = 'text'
        AND m.visibility = 'visible'
        AND old.visibility != 'visible'
        AND new.visibility = 'visible';
    END`);
  },
};

const VERSION_13: Migration = {
  version: 13,
  up(db) {
    // Nothing references managed_providers via foreign keys, so rebuilding it inside this transaction is safe.
    db.run(`CREATE TABLE managed_providers_new (
      id TEXT PRIMARY KEY,
      kind TEXT NOT NULL CHECK (kind IN ('chat-completions','openai-responses','codex-cli','claude-cli','vibe-cli')),
      name TEXT NOT NULL,
      base_url TEXT,
      api_key TEXT,
      default_model TEXT,
      reasoning_effort TEXT CHECK (reasoning_effort IS NULL OR reasoning_effort IN ('minimal','low','medium','high')),
      enabled INTEGER NOT NULL DEFAULT 1 CHECK (enabled IN (0, 1)),
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL,
      CHECK ((kind IN ('chat-completions','openai-responses')) = (base_url IS NOT NULL)),
      CHECK (kind IN ('chat-completions','openai-responses') OR api_key IS NULL),
      CHECK (kind = 'openai-responses' OR reasoning_effort IS NULL)
    ) STRICT`);
    db.run(`INSERT INTO managed_providers_new (id, kind, name, base_url, api_key, default_model, reasoning_effort, enabled, created_at, updated_at)
      SELECT id, kind, name, base_url, api_key, default_model, NULL, enabled, created_at, updated_at FROM managed_providers`);
    db.run("DROP TABLE managed_providers");
    db.run("ALTER TABLE managed_providers_new RENAME TO managed_providers");
    db.run(`CREATE TABLE web_search_settings (
      id INTEGER PRIMARY KEY CHECK (id = 1),
      provider TEXT CHECK (provider IS NULL OR provider IN ('auto','duckduckgo','brave','tavily','searxng')),
      brave_api_key TEXT,
      tavily_api_key TEXT,
      searxng_url TEXT,
      updated_at TEXT NOT NULL
    ) STRICT`);
  },
};

export const MIGRATIONS: readonly Migration[] = [
  VERSION_1,
  VERSION_2,
  VERSION_3,
  VERSION_4,
  VERSION_5,
  VERSION_6,
  VERSION_7,
  VERSION_8,
  VERSION_9,
  VERSION_10,
  VERSION_11,
  VERSION_12,
  VERSION_13,
];

function currentVersion(db: Database): number {
  const table = db
    .query<{ name: string }, []>("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'schema_migrations'")
    .get();
  if (table === null) return 0;
  const row = db.query<{ version: number | null }, []>("SELECT MAX(version) AS version FROM schema_migrations").get();
  return row?.version ?? 0;
}

/**
 * Brings the database up to date inside one immediate transaction: reads the current
 * version, runs every pending migration in order, then records one row for SCHEMA_VERSION.
 * All or nothing on failure. A newer file version is refused.
 */
export function migrate(db: Database, migrations: readonly Migration[] = MIGRATIONS): void {
  const transaction = db.transaction(() => {
    const current = currentVersion(db);
    if (current > SCHEMA_VERSION) {
      throw new Error(
        `Database schema version ${current} is newer than the supported version ${SCHEMA_VERSION}; refusing to open it.`,
      );
    }
    const pending = migrations.filter((migration) => migration.version > current);
    if (pending.length === 0) return;
    db.run(`CREATE TABLE IF NOT EXISTS schema_migrations (
      version INTEGER PRIMARY KEY,
      applied_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
    )`);
    for (const migration of pending) {
      migration.up(db);
    }
    db.run("INSERT INTO schema_migrations (version) VALUES (?)", [SCHEMA_VERSION]);
  });
  transaction.immediate();
}
