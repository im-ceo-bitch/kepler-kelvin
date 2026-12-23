-- Existing jobs remain protocol 1; no resubmission or reinterpretation.
ALTER TABLE kelvin_workstation_tasks ADD COLUMN engine_protocol INTEGER NOT NULL DEFAULT 1 CHECK(engine_protocol IN (1,2));
ALTER TABLE kelvin_workstation_tasks ADD COLUMN engine_agent TEXT NOT NULL DEFAULT 'kelvin' CHECK(engine_agent IN ('kelvin','kelvin-engineer','sales-agency','sales-freelance','sales-linkedin'));
ALTER TABLE kelvin_workstation_tasks ADD COLUMN engine_provider TEXT NOT NULL DEFAULT 'auto' CHECK(engine_provider IN ('auto','codex','claude'));
CREATE INDEX IF NOT EXISTS kelvin_workspace_engine_protocol ON kelvin_workstation_tasks(device_id,engine_protocol,state,priority,created);
ALTER TABLE kelvin_workstation_devices ADD COLUMN engine_protocol INTEGER NOT NULL DEFAULT 1 CHECK(engine_protocol IN (1,2));
