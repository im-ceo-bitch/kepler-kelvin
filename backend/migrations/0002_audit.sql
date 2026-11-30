CREATE TABLE account_audit (id TEXT PRIMARY KEY, account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE, action TEXT NOT NULL CHECK (action IN ('provisioned','session_revoked')), created_at INTEGER NOT NULL);
CREATE INDEX account_audit_account ON account_audit(account_id, created_at);
