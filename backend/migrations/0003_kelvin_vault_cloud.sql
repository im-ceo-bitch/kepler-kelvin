-- Separate from ordinary identity snapshots. Payload is authenticated ciphertext generated on-device.
CREATE TABLE IF NOT EXISTS kelvin_vault_cloud (
 user_id TEXT PRIMARY KEY REFERENCES kelvin_identity_users(id) ON DELETE CASCADE,
 revision INTEGER NOT NULL CHECK(revision > 0),
 ciphertext TEXT NOT NULL
);
