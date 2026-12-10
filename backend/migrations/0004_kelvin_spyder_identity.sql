CREATE TABLE IF NOT EXISTS kelvin_spyder_links (identity_id TEXT PRIMARY KEY NOT NULL, user_id TEXT NOT NULL UNIQUE REFERENCES kelvin_identity_users(id) ON DELETE CASCADE);
CREATE TABLE IF NOT EXISTS kelvin_spyder_challenges (nonce TEXT PRIMARY KEY NOT NULL, payload TEXT NOT NULL, expires INTEGER NOT NULL, link_user TEXT REFERENCES kelvin_identity_users(id) ON DELETE CASCADE);
CREATE INDEX IF NOT EXISTS kelvin_spyder_challenge_expiry ON kelvin_spyder_challenges(expires);
