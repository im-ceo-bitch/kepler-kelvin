CREATE TABLE IF NOT EXISTS kelvin_identity_users (id TEXT PRIMARY KEY, provider TEXT NOT NULL, subject TEXT NOT NULL, email TEXT, created_at INTEGER NOT NULL, UNIQUE(provider, subject));
CREATE TABLE IF NOT EXISTS kelvin_identity_sessions (digest TEXT PRIMARY KEY, user_id TEXT NOT NULL REFERENCES kelvin_identity_users(id) ON DELETE CASCADE, expires INTEGER NOT NULL);
CREATE INDEX IF NOT EXISTS kelvin_identity_session_user ON kelvin_identity_sessions(user_id);
CREATE TABLE IF NOT EXISTS kelvin_identity_challenges (id TEXT PRIMARY KEY, provider TEXT NOT NULL, nonce TEXT NOT NULL, verifier_hash TEXT, expires INTEGER NOT NULL, user_id TEXT, ticket TEXT);
CREATE TABLE IF NOT EXISTS kelvin_identity_snapshots (user_id TEXT PRIMARY KEY REFERENCES kelvin_identity_users(id) ON DELETE CASCADE, revision TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS kelvin_identity_chunks (user_id TEXT NOT NULL REFERENCES kelvin_identity_users(id) ON DELETE CASCADE, revision TEXT NOT NULL, part INTEGER NOT NULL, payload TEXT NOT NULL, PRIMARY KEY(user_id,part));
