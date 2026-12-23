-- Additive: older held requests remain held; never reinterpret historical user intent.
ALTER TABLE kelvin_workstation_tasks ADD COLUMN execution_mode TEXT NOT NULL DEFAULT 'held' CHECK(execution_mode IN ('held','answer','tool'));
ALTER TABLE kelvin_workstation_tasks ADD COLUMN engine_outcome TEXT CHECK(engine_outcome IN ('completed','failed','uncertain'));
ALTER TABLE kelvin_workstation_tasks ADD COLUMN engine_receipt TEXT;
ALTER TABLE kelvin_workstation_tasks ADD COLUMN engine_digest TEXT;
ALTER TABLE kelvin_workstation_tasks ADD COLUMN engine_response TEXT;
CREATE INDEX IF NOT EXISTS kelvin_workspace_engine ON kelvin_workstation_tasks(device_id,execution_mode,state,priority,created);
