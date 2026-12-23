CREATE TABLE IF NOT EXISTS tasks (
 id TEXT PRIMARY KEY,
 idempotency_key TEXT NOT NULL UNIQUE,
 spec_hash TEXT NOT NULL,
 agent TEXT NOT NULL,
 kind TEXT NOT NULL,
 resource TEXT,
 payload TEXT NOT NULL,
 retry_safe INTEGER NOT NULL CHECK(retry_safe IN(0,1)),
 max_attempts INTEGER NOT NULL CHECK(max_attempts BETWEEN 1 AND 20),
 state TEXT NOT NULL CHECK(state IN ('queued','running','completed','failed','uncertain','cancelled')),
 attempt INTEGER NOT NULL DEFAULT 0,
 worker TEXT,
 lease_token TEXT,
 lease_until_ms INTEGER,
 created_ms INTEGER NOT NULL,
 updated_ms INTEGER NOT NULL,
 result TEXT,
 CHECK((state='running' AND worker IS NOT NULL AND lease_token IS NOT NULL AND lease_until_ms IS NOT NULL) OR state!='running')
);
CREATE INDEX IF NOT EXISTS tasks_claim ON tasks(state, kind, created_ms, id);
CREATE INDEX IF NOT EXISTS tasks_resource ON tasks(resource,state);
CREATE UNIQUE INDEX IF NOT EXISTS tasks_resource_exclusive ON tasks(resource)
WHERE resource IS NOT NULL AND state IN ('running','uncertain');
CREATE TABLE IF NOT EXISTS events (
 seq INTEGER PRIMARY KEY AUTOINCREMENT,
 task_id TEXT NOT NULL REFERENCES tasks(id),
 kind TEXT NOT NULL,
 attempt INTEGER NOT NULL,
 created_ms INTEGER NOT NULL,
 detail TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS receipts (
 receipt_id TEXT PRIMARY KEY,
 task_id TEXT NOT NULL REFERENCES tasks(id),
 attempt INTEGER NOT NULL,
 lease_token TEXT NOT NULL,
 outcome TEXT NOT NULL CHECK(outcome IN ('completed','failed','cancelled')),
 result TEXT NOT NULL,
 digest TEXT NOT NULL,
 committed_ms INTEGER NOT NULL,
 acknowledged_ms INTEGER,
 UNIQUE(task_id,attempt)
);
CREATE INDEX IF NOT EXISTS receipts_pending ON receipts(acknowledged_ms,committed_ms);
PRAGMA application_id=1262832726;
PRAGMA user_version=1;
