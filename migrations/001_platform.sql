CREATE EXTENSION IF NOT EXISTS postgis;
CREATE TABLE IF NOT EXISTS users (
 id UUID PRIMARY KEY, email TEXT NOT NULL UNIQUE, password_hash TEXT NOT NULL,
 created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE TABLE IF NOT EXISTS devices (
 id UUID PRIMARY KEY, owner_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
 name TEXT NOT NULL, imei TEXT NOT NULL UNIQUE,
 protocol TEXT NOT NULL CHECK(protocol IN ('gt06','generic')),
 token_hash CHAR(64) NOT NULL UNIQUE,
 status TEXT NOT NULL DEFAULT 'provisioned' CHECK(status IN ('provisioned','online','offline','disabled')),
 last_seen TIMESTAMPTZ, created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS devices_owner_created_idx ON devices(owner_id, created_at DESC);
CREATE TABLE IF NOT EXISTS locations (
 id BIGSERIAL PRIMARY KEY, device_id UUID NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
 latitude DOUBLE PRECISION NOT NULL CHECK(latitude BETWEEN -90 AND 90),
 longitude DOUBLE PRECISION NOT NULL CHECK(longitude BETWEEN -180 AND 180),
 speed_kph DOUBLE PRECISION CHECK(speed_kph IS NULL OR speed_kph BETWEEN 0 AND 500),
 heading_degrees DOUBLE PRECISION CHECK(heading_degrees IS NULL OR (heading_degrees >= 0 AND heading_degrees < 360)),
 altitude_m DOUBLE PRECISION, accuracy_m DOUBLE PRECISION CHECK(accuracy_m IS NULL OR accuracy_m >= 0),
 recorded_at TIMESTAMPTZ NOT NULL, received_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
 geom geometry(Point,4326) NOT NULL
);
CREATE INDEX IF NOT EXISTS locations_device_recorded_idx ON locations(device_id, recorded_at DESC);
CREATE INDEX IF NOT EXISTS locations_geom_gist_idx ON locations USING GIST(geom);
CREATE TABLE IF NOT EXISTS commands (
 id UUID PRIMARY KEY, device_id UUID NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
 owner_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
 command_type TEXT NOT NULL CHECK(command_type IN ('request_location','set_reporting_interval')),
 payload JSONB NOT NULL DEFAULT '{}'::jsonb,
 status TEXT NOT NULL DEFAULT 'queued' CHECK(status IN ('queued','delivered','acknowledged','failed','expired')),
 created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(), delivered_at TIMESTAMPTZ,
 completed_at TIMESTAMPTZ, result_message TEXT
);
CREATE INDEX IF NOT EXISTS commands_device_status_created_idx ON commands(device_id,status,created_at);
CREATE INDEX IF NOT EXISTS commands_owner_created_idx ON commands(owner_id,created_at DESC);
