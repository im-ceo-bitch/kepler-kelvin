-- Metadata only; no Telegram message text or credentials are stored in D1.
CREATE TABLE telegram_pair_codes (
  code_hash TEXT PRIMARY KEY,
  account_id TEXT NOT NULL UNIQUE REFERENCES accounts(id) ON DELETE CASCADE,
  expires_at INTEGER NOT NULL
);
CREATE TABLE telegram_links (
  account_id TEXT PRIMARY KEY REFERENCES accounts(id) ON DELETE CASCADE,
  chat_id TEXT NOT NULL UNIQUE,
  linked_at INTEGER NOT NULL
);
