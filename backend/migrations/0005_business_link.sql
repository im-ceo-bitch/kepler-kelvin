-- A business client never receives the full personal account bearer.
CREATE TABLE business_pair_codes (
  code_hash TEXT PRIMARY KEY,
  parent_hash TEXT NOT NULL REFERENCES sessions(token_hash) ON DELETE CASCADE,
  expires_at INTEGER NOT NULL
);
CREATE INDEX business_codes_parent ON business_pair_codes(parent_hash);
CREATE TABLE business_sessions (
  token_hash TEXT PRIMARY KEY,
  parent_hash TEXT NOT NULL REFERENCES sessions(token_hash) ON DELETE CASCADE,
  expires_at INTEGER NOT NULL
);
CREATE INDEX business_sessions_parent ON business_sessions(parent_hash);
