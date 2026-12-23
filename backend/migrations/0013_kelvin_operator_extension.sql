-- Additive extension: old clients still claim ordinary protocol 1/2 tasks only.
ALTER TABLE kelvin_workstation_tasks ADD COLUMN engine_operator INTEGER NOT NULL DEFAULT 0 CHECK(engine_operator IN (0,1));
ALTER TABLE kelvin_workstation_devices ADD COLUMN engine_operator INTEGER NOT NULL DEFAULT 0 CHECK(engine_operator IN (0,1));
