/// Hub 本地 SQLite schema 与迁移。
///
/// 版本号写入 `PRAGMA user_version`（SQLite 标准位），同时同步 `hub_meta.schema_version`。
/// 迁移只追加、不修改历史条目；新增表/列/索引时追加一个新的 [HubMigration] 并递增版本。
library;

/// 一次 schema 迁移：从 `version - 1` 升到 `version`，语句在单个事务内执行。
class HubMigration {
  const HubMigration({
    required this.version,
    required this.description,
    required this.statements,
  });

  final int version;
  final String description;
  final List<String> statements;
}

/// 目标 schema 版本（= 最后一个迁移的版本号）。
const int kHubSchemaVersion = 6;

/// 全部迁移，按版本号升序。
const List<HubMigration> kHubMigrations = <HubMigration>[
  HubMigration(
    version: 1,
    description: 'P0 初始 Hub schema：身份/信任/名册/主题/消息/run/task/确认/附件/幂等/备份',
    statements: <String>[
      // 主题、消息、run、task 等字段对齐 lg-server/src/room_schema.ts，减少映射成本。
      '''
      CREATE TABLE hub_meta (
        key   TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
      ''',
      '''
      CREATE TABLE trusted_peers (
        peer_id       TEXT PRIMARY KEY,
        kind          TEXT NOT NULL,
        name          TEXT NOT NULL DEFAULT '',
        platform      TEXT NOT NULL DEFAULT '',
        public_key    TEXT NOT NULL DEFAULT '',
        key_id        TEXT NOT NULL DEFAULT '',
        profile_json  TEXT NOT NULL DEFAULT '{}',
        paired_at     INTEGER NOT NULL,
        last_seen_at  INTEGER,
        revoked_at    INTEGER
      )
      ''',
      '''
      CREATE TABLE devices (
        bot_id                  TEXT PRIMARY KEY,
        slot_id                 TEXT NOT NULL DEFAULT '',
        terminal_id             TEXT NOT NULL UNIQUE,
        name                    TEXT NOT NULL UNIQUE,
        platform                TEXT NOT NULL DEFAULT '',
        kind                    TEXT NOT NULL DEFAULT 'satellite',
        version                 TEXT NOT NULL DEFAULT '',
        capabilities_json       TEXT NOT NULL DEFAULT '[]',
        write_capabilities_json TEXT NOT NULL DEFAULT '[]',
        capability_specs_json   TEXT NOT NULL DEFAULT '[]',
        apps_json               TEXT NOT NULL DEFAULT '[]',
        approval_mode           TEXT NOT NULL DEFAULT 'confirm',
        allow_write_auto        INTEGER NOT NULL DEFAULT 0,
        allow_medium_auto       INTEGER NOT NULL DEFAULT 0,
        runtime_policy_json     TEXT NOT NULL DEFAULT '{}',
        dialog_default_engine   TEXT NOT NULL DEFAULT '',
        last_seen_at            INTEGER,
        created_at              INTEGER NOT NULL
      )
      ''',
      '''
      CREATE TABLE topics (
        id             TEXT PRIMARY KEY,
        room           TEXT NOT NULL,
        name           TEXT NOT NULL,
        name_source    TEXT NOT NULL DEFAULT 'auto',
        origin         TEXT NOT NULL DEFAULT 'auto',
        kind           TEXT NOT NULL DEFAULT 'group',
        dialog_mode    TEXT NOT NULL DEFAULT '',
        instance_id    TEXT NOT NULL DEFAULT '',
        app_id         TEXT NOT NULL DEFAULT '',
        action_id      TEXT NOT NULL DEFAULT '',
        project_id     TEXT NOT NULL DEFAULT '',
        scope_type     TEXT NOT NULL DEFAULT '',
        scope_id       TEXT NOT NULL DEFAULT '',
        app_session_id TEXT NOT NULL DEFAULT '',
        invoke_args    TEXT NOT NULL DEFAULT '{}',
        status         TEXT NOT NULL DEFAULT 'open',
        created_by     TEXT NOT NULL DEFAULT '',
        created_at     INTEGER NOT NULL,
        seed_seq       INTEGER,
        last_active_at INTEGER NOT NULL,
        archived_at    INTEGER
      )
      ''',
      'CREATE INDEX idx_topics_room_status ON topics(room, status, last_active_at)',
      '''
      CREATE TABLE topic_terminals (
        topic_id    TEXT NOT NULL,
        terminal_id TEXT NOT NULL,
        PRIMARY KEY (topic_id, terminal_id)
      )
      ''',
      '''
      CREATE TABLE topic_app_sessions (
        topic_id       TEXT NOT NULL,
        terminal_id    TEXT NOT NULL,
        app_session_id TEXT NOT NULL,
        updated_at     INTEGER NOT NULL,
        PRIMARY KEY (topic_id, terminal_id)
      )
      ''',
      '''
      CREATE TABLE topic_handoffs (
        id                TEXT PRIMARY KEY,
        topic_id          TEXT NOT NULL,
        from_task_id      TEXT NOT NULL DEFAULT '',
        from_terminal_id  TEXT NOT NULL DEFAULT '',
        from_bot_id       TEXT NOT NULL DEFAULT '',
        from_bot_name     TEXT NOT NULL DEFAULT '',
        to_terminal_id    TEXT NOT NULL,
        to_bot_id         TEXT NOT NULL DEFAULT '',
        to_bot_name       TEXT NOT NULL DEFAULT '',
        summary           TEXT NOT NULL DEFAULT '',
        context_json      TEXT NOT NULL DEFAULT '[]',
        artifacts_json    TEXT NOT NULL DEFAULT '[]',
        workspace_json    TEXT NOT NULL DEFAULT '{}',
        app_id            TEXT NOT NULL DEFAULT '',
        action_id         TEXT NOT NULL DEFAULT '',
        invoke_args_json  TEXT NOT NULL DEFAULT '{}',
        status            TEXT NOT NULL DEFAULT 'pending',
        hops              INTEGER NOT NULL DEFAULT 1,
        error             TEXT NOT NULL DEFAULT '',
        dispatch_task_id  TEXT NOT NULL DEFAULT '',
        created_by        TEXT NOT NULL DEFAULT '',
        created_at        INTEGER NOT NULL,
        updated_at        INTEGER NOT NULL
      )
      ''',
      '''
      CREATE UNIQUE INDEX idx_topic_handoffs_source
        ON topic_handoffs(topic_id, from_task_id)
        WHERE from_task_id != ''
      ''',
      'CREATE INDEX idx_topic_handoffs_topic ON topic_handoffs(topic_id, created_at)',
      '''
      CREATE TABLE topic_name_history (
        topic_id TEXT NOT NULL,
        old_name TEXT NOT NULL,
        new_name TEXT NOT NULL,
        at       INTEGER NOT NULL,
        by_id    TEXT NOT NULL
      )
      ''',
      'CREATE INDEX idx_topic_name_history ON topic_name_history(topic_id, at)',
      // local_seq 是 Hub 内全序，兼作历史分页、重连补拉与已读水位；message id 稳定唯一。
      '''
      CREATE TABLE messages (
        local_seq     INTEGER PRIMARY KEY AUTOINCREMENT,
        id            TEXT NOT NULL UNIQUE,
        room          TEXT NOT NULL DEFAULT '',
        topic_id      TEXT NOT NULL DEFAULT '',
        sender_id     TEXT NOT NULL,
        sender_name   TEXT NOT NULL DEFAULT '',
        sender_avatar TEXT NOT NULL DEFAULT '',
        kind          TEXT NOT NULL DEFAULT 'text',
        text          TEXT NOT NULL DEFAULT '',
        file_json     TEXT,
        meta_json     TEXT,
        card_json     TEXT,
        progress_json TEXT,
        created_at    INTEGER NOT NULL,
        updated_at    INTEGER NOT NULL,
        recalled      INTEGER NOT NULL DEFAULT 0,
        recalled_at   INTEGER,
        rev           INTEGER NOT NULL DEFAULT 1
      )
      ''',
      'CREATE INDEX idx_messages_topic_seq ON messages(topic_id, local_seq)',
      'CREATE INDEX idx_messages_room_seq ON messages(room, local_seq)',
      'CREATE INDEX idx_messages_created ON messages(created_at)',
      '''
      CREATE TABLE runs (
        run_id              TEXT PRIMARY KEY,
        bot_id              TEXT NOT NULL,
        owner_terminal_id   TEXT NOT NULL DEFAULT '',
        requester_id        TEXT NOT NULL DEFAULT '',
        topic_id            TEXT NOT NULL DEFAULT '',
        trigger_message_id  TEXT NOT NULL DEFAULT '',
        instruction         TEXT NOT NULL DEFAULT '',
        project_id          TEXT NOT NULL DEFAULT '',
        card_message_id     TEXT NOT NULL DEFAULT '',
        status              TEXT NOT NULL,
        created_at          INTEGER NOT NULL,
        updated_at          INTEGER NOT NULL,
        expires_at          INTEGER
      )
      ''',
      'CREATE INDEX idx_runs_status ON runs(status, updated_at)',
      'CREATE INDEX idx_runs_topic ON runs(topic_id, created_at)',
      '''
      CREATE TABLE run_steps (
        run_id     TEXT NOT NULL,
        step_id    TEXT NOT NULL,
        seq        INTEGER NOT NULL,
        action_id  TEXT NOT NULL DEFAULT '',
        task_id    TEXT NOT NULL DEFAULT '',
        status     TEXT NOT NULL,
        summary    TEXT NOT NULL DEFAULT '',
        started_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        PRIMARY KEY (run_id, step_id)
      )
      ''',
      'CREATE INDEX idx_run_steps_task ON run_steps(task_id)',
      '''
      CREATE TABLE tasks (
        id                  TEXT PRIMARY KEY,
        bot_id              TEXT NOT NULL,
        trigger_message_id  TEXT NOT NULL,
        requester_id        TEXT NOT NULL DEFAULT '',
        owner_terminal_id   TEXT NOT NULL DEFAULT '',
        instruction         TEXT NOT NULL DEFAULT '',
        action_id           TEXT NOT NULL DEFAULT '',
        args_json           TEXT NOT NULL DEFAULT '{}',
        script              TEXT NOT NULL DEFAULT '',
        context_json        TEXT NOT NULL DEFAULT '[]',
        status              TEXT NOT NULL,
        approval            TEXT NOT NULL DEFAULT '',
        progress            TEXT NOT NULL DEFAULT '',
        result_message_id   TEXT,
        error               TEXT,
        created_at          INTEGER NOT NULL,
        updated_at          INTEGER NOT NULL,
        expires_at          INTEGER,
        transport           TEXT NOT NULL DEFAULT 'none',
        UNIQUE (bot_id, trigger_message_id)
      )
      ''',
      'CREATE INDEX idx_tasks_status ON tasks(status, updated_at)',
      'CREATE INDEX idx_tasks_bot ON tasks(bot_id, created_at)',
      '''
      CREATE TABLE task_events (
        id           INTEGER PRIMARY KEY AUTOINCREMENT,
        task_id      TEXT NOT NULL,
        seq          INTEGER NOT NULL,
        kind         TEXT NOT NULL,
        payload_json TEXT NOT NULL DEFAULT '{}',
        created_at   INTEGER NOT NULL,
        UNIQUE (task_id, seq)
      )
      ''',
      '''
      CREATE TABLE confirmations (
        id           TEXT PRIMARY KEY,
        bot_id       TEXT NOT NULL,
        task_id      TEXT NOT NULL DEFAULT '',
        confirm_id   TEXT NOT NULL,
        action_label TEXT NOT NULL DEFAULT '',
        target       TEXT NOT NULL DEFAULT '',
        requester    TEXT NOT NULL DEFAULT '',
        status       TEXT NOT NULL DEFAULT 'pending',
        created_at   INTEGER NOT NULL,
        resolved_at  INTEGER,
        resolved_by  TEXT
      )
      ''',
      'CREATE INDEX idx_confirmations_task ON confirmations(task_id)',
      'CREATE UNIQUE INDEX idx_confirmations_confirm ON confirmations(bot_id, confirm_id)',
      // 附件主副本在 Hub 内容寻址仓 attachments/<sha256[0:2]>/<sha256>；表是索引。
      '''
      CREATE TABLE attachments (
        id           TEXT PRIMARY KEY,
        sha256       TEXT NOT NULL UNIQUE,
        size         INTEGER NOT NULL DEFAULT 0,
        mime         TEXT NOT NULL DEFAULT '',
        name         TEXT NOT NULL DEFAULT '',
        local_path   TEXT NOT NULL DEFAULT '',
        state        TEXT NOT NULL DEFAULT 'local',
        source       TEXT NOT NULL DEFAULT '',
        created_at   INTEGER NOT NULL,
        last_used_at INTEGER
      )
      ''',
      '''
      CREATE TABLE command_dedupe (
        principal_id TEXT NOT NULL,
        req_id       TEXT NOT NULL,
        result_json  TEXT NOT NULL,
        created_at   INTEGER NOT NULL,
        PRIMARY KEY (principal_id, req_id)
      )
      ''',
      'CREATE INDEX idx_command_dedupe_created ON command_dedupe(created_at)',
      // 备份默认关闭；只有开启备份后才有行写入。
      '''
      CREATE TABLE backup_outbox (
        id              INTEGER PRIMARY KEY AUTOINCREMENT,
        entity          TEXT NOT NULL,
        entity_id       TEXT NOT NULL,
        op              TEXT NOT NULL,
        rev             INTEGER NOT NULL DEFAULT 0,
        payload_json    TEXT NOT NULL DEFAULT '{}',
        created_at      INTEGER NOT NULL,
        attempts        INTEGER NOT NULL DEFAULT 0,
        next_attempt_at INTEGER NOT NULL DEFAULT 0
      )
      ''',
      'CREATE INDEX idx_backup_outbox_next ON backup_outbox(next_attempt_at, id)',
      '''
      CREATE TABLE backup_state (
        key   TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
      ''',
    ],
  ),
  HubMigration(
    version: 2,
    description: 'P1 本机智能对话：长期记忆、已读水位与 Hub 本地机器人名册',
    statements: <String>[
      // 长期记忆由 Hub 侧 LLM Orchestrator 读写（remember 工具 / 编译进 system prompt）。
      '''
      CREATE TABLE hub_memory (
        id         TEXT PRIMARY KEY,
        scope      TEXT NOT NULL DEFAULT '',
        text       TEXT NOT NULL,
        created_at INTEGER NOT NULL
      )
      ''',
      'CREATE INDEX idx_hub_memory_scope ON hub_memory(scope, created_at)',
      // 已读水位：principal + 作用域（room:<room> / topic:<topicId>）→ 最大 local_seq。
      '''
      CREATE TABLE hub_read_state (
        principal_id TEXT NOT NULL,
        scope        TEXT NOT NULL,
        last_seq     INTEGER NOT NULL DEFAULT 0,
        updated_at   INTEGER NOT NULL,
        PRIMARY KEY (principal_id, scope)
      )
      ''',
      // Hub 本地助手名册；为空时使用内置默认助手 bot_assistant / 助手。
      '''
      CREATE TABLE hub_bots (
        bot_id            TEXT PRIMARY KEY,
        name              TEXT NOT NULL,
        system_prompt     TEXT NOT NULL DEFAULT '',
        tools_json        TEXT NOT NULL DEFAULT '[]',
        owner_terminal_id TEXT NOT NULL DEFAULT '',
        created_at        INTEGER NOT NULL,
        updated_at        INTEGER NOT NULL
      )
      ''',
    ],
  ),
  HubMigration(
    version: 3,
    description: 'P6 分身任务：消息附件/交互、任务会话字段、交互与产物表',
    statements: <String>[
      'ALTER TABLE messages ADD COLUMN attachments_json TEXT',
      'ALTER TABLE messages ADD COLUMN interaction_json TEXT',
      "ALTER TABLE tasks ADD COLUMN topic_id TEXT NOT NULL DEFAULT ''",
      "ALTER TABLE tasks ADD COLUMN app_session_id TEXT NOT NULL DEFAULT ''",
      "ALTER TABLE tasks ADD COLUMN app_id TEXT NOT NULL DEFAULT ''",
      "ALTER TABLE tasks ADD COLUMN attachments_json TEXT NOT NULL DEFAULT '[]'",
      '''
      CREATE TABLE task_interactions (
        task_id         TEXT NOT NULL,
        interaction_id  TEXT NOT NULL,
        kind            TEXT NOT NULL DEFAULT 'question',
        prompt          TEXT NOT NULL DEFAULT '',
        options_json    TEXT NOT NULL DEFAULT '[]',
        multi_select    INTEGER NOT NULL DEFAULT 0,
        allow_free_text INTEGER NOT NULL DEFAULT 0,
        details_json    TEXT NOT NULL DEFAULT '{}',
        status          TEXT NOT NULL DEFAULT 'pending',
        answer          TEXT NOT NULL DEFAULT '',
        answered_by     TEXT NOT NULL DEFAULT '',
        answered_at     INTEGER NOT NULL DEFAULT 0,
        expires_at      INTEGER NOT NULL DEFAULT 0,
        message_id      TEXT NOT NULL DEFAULT '',
        created_at      INTEGER NOT NULL,
        PRIMARY KEY (task_id, interaction_id)
      )
      ''',
      '''
      CREATE TABLE task_artifacts (
        task_id      TEXT NOT NULL,
        artifact_id  TEXT NOT NULL,
        name         TEXT NOT NULL DEFAULT '',
        size         INTEGER NOT NULL DEFAULT 0,
        content_type TEXT NOT NULL DEFAULT '',
        url          TEXT NOT NULL DEFAULT '',
        created_at   INTEGER NOT NULL,
        PRIMARY KEY (task_id, artifact_id)
      )
      ''',
    ],
  ),
  HubMigration(
    version: 4,
    description: 'P6 交互回答待投递：执行端离线补偿投递 bot_task_input',
    statements: <String>[
      '''
      CREATE TABLE task_input_deliveries (
        task_id        TEXT NOT NULL,
        interaction_id TEXT NOT NULL,
        peer_id        TEXT NOT NULL DEFAULT '',
        answer         TEXT NOT NULL DEFAULT '',
        answered_by    TEXT NOT NULL DEFAULT '',
        status         TEXT NOT NULL DEFAULT 'pending',
        attempts       INTEGER NOT NULL DEFAULT 0,
        created_at     INTEGER NOT NULL,
        updated_at     INTEGER NOT NULL,
        delivered_at   INTEGER,
        PRIMARY KEY (task_id, interaction_id)
      )
      ''',
      'CREATE INDEX idx_task_input_deliveries_status '
          'ON task_input_deliveries(status, peer_id, created_at)',
    ],
  ),
  HubMigration(
    version: 5,
    description: 'P7 分身/设备统一：hub_satellites 作为 Hub 本地的分身唯一记录',
    statements: <String>[
      '''
      CREATE TABLE hub_satellites (
        id                TEXT PRIMARY KEY,
        label             TEXT NOT NULL,
        platform          TEXT NOT NULL,
        arch              TEXT NOT NULL DEFAULT '',
        device_id         TEXT UNIQUE,
        join_code_hash    TEXT,
        join_expires_at   INTEGER,
        join_used_at      INTEGER,
        approval_mode     TEXT NOT NULL DEFAULT 'confirm',
        allow_write_auto  INTEGER NOT NULL DEFAULT 0,
        allow_medium_auto INTEGER NOT NULL DEFAULT 0,
        created_at        INTEGER NOT NULL,
        updated_at        INTEGER NOT NULL
      )
      ''',
      'CREATE INDEX idx_hub_satellites_device ON hub_satellites(device_id)',
      'CREATE INDEX idx_hub_satellites_join ON hub_satellites(join_code_hash)',
    ],
  ),
  HubMigration(
    version: 6,
    description: '任务派发保留工程/作用域绑定：tasks 增加 project/scope 字段',
    statements: <String>[
      "ALTER TABLE tasks ADD COLUMN project_id TEXT NOT NULL DEFAULT ''",
      "ALTER TABLE tasks ADD COLUMN scope_type TEXT NOT NULL DEFAULT ''",
      "ALTER TABLE tasks ADD COLUMN scope_id TEXT NOT NULL DEFAULT ''",
    ],
  ),
];
