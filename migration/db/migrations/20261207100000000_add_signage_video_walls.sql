-- +micrate Up
-- SQL in section 'Up' is executed when this migration is applied

-- Video wall layout: rows of 0s (empty space) and 1s (displays), NULL is a single display
ALTER TABLE "zone" ADD COLUMN IF NOT EXISTS sign_layout TEXT;

-- Displays sharing a sign_sync_zone synchronise playback at their sign_sync_index
ALTER TABLE "sys"
  ADD COLUMN IF NOT EXISTS sign_sync_zone_id TEXT,
  ADD COLUMN IF NOT EXISTS sign_sync_index INTEGER NOT NULL DEFAULT 0;

ALTER TABLE "sys" DROP CONSTRAINT IF EXISTS sys_sign_sync_zone_id_fkey;
ALTER TABLE "sys"
  ADD CONSTRAINT sys_sign_sync_zone_id_fkey
  FOREIGN KEY (sign_sync_zone_id)
  REFERENCES "zone"(id)
  ON DELETE SET NULL;

ALTER TABLE "sys" DROP CONSTRAINT IF EXISTS sys_sign_sync_index_check;
ALTER TABLE "sys"
  ADD CONSTRAINT sys_sign_sync_index_check CHECK (sign_sync_index >= 0);

CREATE INDEX IF NOT EXISTS sys_sign_sync_zone_id_index
  ON "sys" (sign_sync_zone_id)
  WHERE sign_sync_zone_id IS NOT NULL;

-- +micrate Down
-- SQL section 'Down' is executed when this migration is rolled back

DROP INDEX IF EXISTS sys_sign_sync_zone_id_index;

ALTER TABLE "sys"
  DROP CONSTRAINT IF EXISTS sys_sign_sync_index_check,
  DROP CONSTRAINT IF EXISTS sys_sign_sync_zone_id_fkey;

ALTER TABLE "sys"
  DROP COLUMN IF EXISTS sign_sync_index,
  DROP COLUMN IF EXISTS sign_sync_zone_id;

ALTER TABLE "zone" DROP COLUMN IF EXISTS sign_layout;
