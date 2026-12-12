-- Existing valid sessions become persistent. Do not reactivate already expired tokens.
-- Keep the NOT NULL legacy column and an old-worker-compatible sentinel for rollback.
DELETE FROM kelvin_identity_sessions WHERE expires <= CAST(strftime('%s','now') AS INTEGER);
UPDATE kelvin_identity_sessions SET expires = 253402300799 WHERE expires > CAST(strftime('%s','now') AS INTEGER);
