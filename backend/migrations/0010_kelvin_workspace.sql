-- Isolated candidate workspace. No changes to the existing identity/session schema.
CREATE TABLE IF NOT EXISTS kelvin_workstation_devices (
 id TEXT PRIMARY KEY, user_id TEXT NOT NULL REFERENCES kelvin_identity_users(id) ON DELETE CASCADE,
 name TEXT NOT NULL, pairing_digest TEXT UNIQUE, credential_digest TEXT UNIQUE,
 state TEXT NOT NULL CHECK(state IN ('pending','active','revoked')),
 expires INTEGER NOT NULL, last_seen INTEGER, worker_running INTEGER NOT NULL DEFAULT 0 CHECK(worker_running IN (0,1)), created INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS kelvin_workstation_devices_owner ON kelvin_workstation_devices(user_id,state);
CREATE TABLE IF NOT EXISTS kelvin_workstation_tasks (
 id TEXT PRIMARY KEY, user_id TEXT NOT NULL REFERENCES kelvin_identity_users(id) ON DELETE CASCADE,
 device_id TEXT NOT NULL REFERENCES kelvin_workstation_devices(id) ON DELETE CASCADE,
 intent TEXT NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('diagnostic','request')),
 payload TEXT NOT NULL, priority INTEGER NOT NULL CHECK(priority IN (0,1)),
 state TEXT NOT NULL CHECK(state IN ('held','queued','running','completed','cancelled')),
 created INTEGER NOT NULL, updated INTEGER NOT NULL, attempt INTEGER NOT NULL DEFAULT 0,
 lease_digest TEXT, lease_until INTEGER, result TEXT,
 UNIQUE(user_id,intent)
);
CREATE INDEX IF NOT EXISTS kelvin_workstation_queue ON kelvin_workstation_tasks(device_id,state,priority,created);
