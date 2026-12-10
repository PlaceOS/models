-- +micrate Up
-- SQL in section 'Up' is executed when this migration is applied

-- Proxy targets for AV/IoT devices and vendor APIs, addressed by a slug that is
-- unique within an authority. Replaces the k8s-reverse-proxy credential Secret.
CREATE TABLE IF NOT EXISTS "device_proxies" (
  id UUID PRIMARY KEY DEFAULT uuidv7(),
  authority_id TEXT NOT NULL,
  slug TEXT NOT NULL,
  name TEXT NOT NULL,
  description TEXT NOT NULL DEFAULT '',

  auth_type TEXT NOT NULL DEFAULT 'NONE',
  -- encrypted JSON object, its keys depend on auth_type
  secrets TEXT NOT NULL,
  -- optional JS run by browserless before auth_type is applied: its output is
  -- merged over secrets and may replace the upstream request
  script TEXT,
  verify_tls BOOLEAN NOT NULL DEFAULT TRUE,

  created_at TIMESTAMPTZ NOT NULL,
  updated_at TIMESTAMPTZ NOT NULL,

  CONSTRAINT device_proxies_auth_type_check
    CHECK (auth_type IN ('NONE', 'BASIC', 'DIGEST', 'BEARER', 'HEADER', 'QUERY_PARAM')),
  FOREIGN KEY (authority_id) REFERENCES authority(id) ON DELETE CASCADE
);

CREATE UNIQUE INDEX IF NOT EXISTS device_proxies_authority_slug_idx
  ON "device_proxies" (authority_id, slug);

-- +micrate Down
-- SQL section 'Down' is executed when this migration is rolled back

DROP TABLE IF EXISTS "device_proxies";
