-- +micrate Up

ALTER TABLE "sys" ADD COLUMN camera_feeds jsonb NOT NULL DEFAULT '[]'::jsonb;

UPDATE "sys"
SET camera_feeds = (
  SELECT COALESCE(
    jsonb_agg(jsonb_build_object('name', '', 'url', url) ORDER BY position),
    '[]'::jsonb
  )
  FROM unnest(camera_snapshot_urls) WITH ORDINALITY AS entry(url, position)
  WHERE url IS NOT NULL
)
WHERE cardinality(camera_snapshot_urls) > 0;

ALTER TABLE "sys" DROP COLUMN camera_snapshot_urls;

-- +micrate Down

ALTER TABLE "sys" ADD COLUMN camera_snapshot_urls text[] DEFAULT '{}'::text[];

-- The legacy array can store URLs only.
UPDATE "sys"
SET camera_snapshot_urls = ARRAY(
  SELECT feed->>'url'
  FROM jsonb_array_elements(camera_feeds) WITH ORDINALITY AS entry(feed, position)
  ORDER BY position
)
WHERE jsonb_array_length(camera_feeds) > 0;

ALTER TABLE "sys" DROP COLUMN camera_feeds;
