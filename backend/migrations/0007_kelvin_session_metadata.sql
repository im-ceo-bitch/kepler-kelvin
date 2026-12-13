-- Additive migration: retain every existing session and its token digest.
ALTER TABLE kelvin_session_security ADD COLUMN device_model TEXT;
ALTER TABLE kelvin_session_security ADD COLUMN platform TEXT;
ALTER TABLE kelvin_session_security ADD COLUMN app_version TEXT;
ALTER TABLE kelvin_session_security ADD COLUMN last_seen_at INTEGER;
