-- Reauthenticate previously linked accounts: old sessions did not record device provenance.
DELETE FROM kelvin_identity_sessions WHERE user_id IN (SELECT user_id FROM kelvin_spyder_links);
CREATE TABLE IF NOT EXISTS kelvin_session_security (
 digest TEXT PRIMARY KEY REFERENCES kelvin_identity_sessions(digest) ON DELETE CASCADE,
 public_id TEXT NOT NULL UNIQUE, method TEXT NOT NULL, issued_at INTEGER NOT NULL,
 identity_id TEXT, device_key TEXT, verified_at INTEGER,
 CHECK ((method='spyder' AND identity_id IS NOT NULL AND device_key IS NOT NULL AND verified_at IS NOT NULL) OR
        (method<>'spyder' AND identity_id IS NULL AND device_key IS NULL AND verified_at IS NULL))
);
INSERT INTO kelvin_session_security(digest,public_id,method,issued_at)
 SELECT digest, lower(hex(randomblob(16))), 'legacy', 0 FROM kelvin_identity_sessions WHERE digest NOT IN (SELECT digest FROM kelvin_session_security);
ALTER TABLE kelvin_spyder_challenges ADD COLUMN link_session TEXT;
