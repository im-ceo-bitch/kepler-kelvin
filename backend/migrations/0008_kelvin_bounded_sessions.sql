-- Preserve existing valid sessions during a 90-day transition, without extending
-- shorter-lived tokens or resurrecting expired/revoked sessions. Safe to rerun.
UPDATE kelvin_identity_sessions
SET expires = CAST(strftime('%s','now') AS INTEGER) + 7776000
WHERE expires > CAST(strftime('%s','now') AS INTEGER) + 7776000;
