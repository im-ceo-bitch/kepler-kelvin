-- A single bounded encrypted transition per account. Old snapshots remain authoritative.
CREATE TABLE IF NOT EXISTS kelvin_snapshot_delta (
 user_id TEXT PRIMARY KEY REFERENCES kelvin_identity_users(id) ON DELETE CASCADE,
 base_revision TEXT NOT NULL, revision TEXT NOT NULL, payload TEXT NOT NULL
);
