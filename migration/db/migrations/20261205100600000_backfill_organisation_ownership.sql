-- +micrate Up

-- Preserve databases that applied this step before the PR migrations were renumbered.
-- +micrate StatementBegin
DO $tenancy_migration$
BEGIN
  IF (
    SELECT is_applied FROM micrate_db_version
    WHERE version_id = 20261105100600000
    ORDER BY id DESC LIMIT 1
  ) THEN
    RETURN;
  END IF;

-- SQL in section 'Up' is executed when this migration is applied

-- ---------------------------------------------------------------------------
-- PPT-526: backfill Partner/Organisation ownership for existing data.
--
-- Idempotent and additive: every statement only creates missing rows or fills
-- NULL organisation_id columns, so it is safe to re-apply and safe on databases
-- where operators have already assigned ownership by hand. Where inference is
-- ambiguous the row is deliberately LEFT NULL for a human to resolve (the
-- org_zone convention is known to be non-exclusive and sometimes absent).
--
-- What it does:
--   1. Ensures a management partner exists ("PlaceOS" — the platform
--      operator's own organisation).
--   2. Creates one organisation-owned Organisation per Authority that has none, named
--      "<authority name> (<domain>)" (domain uniqueness makes this collision
--      free), and points the authority at it. Estates that span several
--      authorities under one real-world organisation (e.g. NTT's two domains) are
--      merged later by re-pointing authority.organisation_id by hand or API.
--   3. Zones: a zone belongs to the organisation of the authority whose
--      config->>'org_zone' names the zone's ROOT zone — only when exactly one
--      organisation is implied (shared org zones stay NULL).
--   4. Systems: the single distinct organisation of their zones, if unambiguous.
--   5. Modules: logic modules via their control system; shared device/service
--      modules via the systems that reference them, if unambiguous.
--   6. Trigger definitions: via their control system when system-scoped;
--      unscoped trigger definitions stay NULL (shared library semantics).
--   7. Edges: via their bound user's authority.
--   Brokers are deliberately NOT backfilled (cluster-level MQTT infra).
-- ---------------------------------------------------------------------------

-- 1. Management partner. ON CONFLICT: if an operator already created a
--    non-management partner named 'PlaceOS', leave it for a human rather
--    than promote it (this file only creates missing rows / fills NULLs).
INSERT INTO "partners" (name, description, management, created_at, updated_at)
SELECT 'PlaceOS', 'Platform operator (management partner)', true, now(), now()
WHERE NOT EXISTS (SELECT 1 FROM "partners" WHERE management = true)
ON CONFLICT DO NOTHING;

-- 2. One organisation-owned Organisation per unambiguous orphan Authority.
--    Duplicate domains remain quarantined for explicit operator reconciliation.
DO $$
DECLARE
  auth RECORD;
  new_org UUID;
BEGIN
  FOR auth IN
    SELECT a.id, a.name, a.domain FROM "authority" a
    WHERE a.organisation_id IS NULL
      AND NOT EXISTS (SELECT 1 FROM "authority" duplicate WHERE duplicate.domain = a.domain AND duplicate.id <> a.id)
  LOOP
    new_org := NULL;
    INSERT INTO "organisations" (name, description, partner_id, payer, created_at, updated_at)
    VALUES (
      COALESCE(NULLIF(auth.name, ''), auth.domain) || ' (' || auth.domain || ')',
      'Auto-created from authority ' || auth.id || ' during PPT-526 organisation backfill',
      NULL, 'organisation', now(), now()
    )
    ON CONFLICT DO NOTHING
    RETURNING id INTO new_org;

    -- If the name already existed (re-run against a partially-backfilled DB),
    -- reuse the existing row rather than leaving the authority orphaned.
    IF new_org IS NULL THEN
      SELECT id INTO new_org FROM "organisations"
      WHERE partner_id IS NULL
        AND name = COALESCE(NULLIF(auth.name, ''), auth.domain) || ' (' || auth.domain || ')';
    END IF;

    IF new_org IS NOT NULL THEN
      UPDATE "authority" SET organisation_id = new_org WHERE id = auth.id;
    END IF;
  END LOOP;
END $$;

-- 3. Zones via org_zone → root-zone walk (unambiguous owners only).
--    UNION (not UNION ALL) so accidental cycles in zone parentage terminate.
--    Ambiguity is judged per TREE, not per org_zone string: every authority's
--    org_zone claim is resolved to its tree root, a tree claimed by more than
--    one distinct organisation is vetoed, and ownership is only assigned when at
--    least one claim names the root itself (a claim on a sub-zone alone must
--    not annex the whole tree). Rows whose (organisation_id, name) would collide
--    with the partial unique indexes are skipped (left NULL for a human) —
--    duplicate names within one estate are legacy race artifacts.
WITH RECURSIVE zone_roots AS (
  SELECT id, id AS root_id
  FROM "zone"
  WHERE parent_id IS NULL OR parent_id = ''
  UNION
  SELECT z.id, r.root_id
  FROM "zone" z
  INNER JOIN zone_roots r ON z.parent_id = r.id
),
tree_claims AS (
  SELECT r.root_id,
         (a.config->>'org_zone' = r.root_id) AS names_root,
         a.organisation_id
  FROM "authority" a
  INNER JOIN zone_roots r ON r.id = a.config->>'org_zone'
  WHERE COALESCE(a.config->>'org_zone', '') <> ''
    AND a.organisation_id IS NOT NULL
  UNION ALL
  SELECT r.root_id, false AS names_root, z.organisation_id
  FROM "zone" z
  INNER JOIN zone_roots r ON r.id = z.id
  WHERE z.organisation_id IS NOT NULL
),
org_owner AS (
  SELECT root_id, MIN(organisation_id::text)::uuid AS organisation_id
  FROM tree_claims
  GROUP BY root_id
  HAVING COUNT(DISTINCT organisation_id) = 1
     AND bool_or(names_root)
),
candidates AS (
  SELECT z.id, o.organisation_id, z.name,
         ROW_NUMBER() OVER (
           PARTITION BY o.organisation_id, z.name
           ORDER BY z.created_at, z.id
         ) AS rn
  FROM "zone" z
  INNER JOIN zone_roots r ON z.id = r.id
  INNER JOIN org_owner o ON r.root_id = o.root_id
  WHERE z.organisation_id IS NULL
)
UPDATE "zone" z
SET organisation_id = c.organisation_id
FROM candidates c
WHERE z.id = c.id
  AND c.rn = 1
  AND NOT EXISTS (
    SELECT 1 FROM "zone" x
    WHERE x.organisation_id = c.organisation_id AND x.name = z.name AND x.id <> z.id
  );

-- 4. Systems: single distinct organisation across their zones. Same collision
--    skip as zones (sys carries a (organisation_id, name) partial unique index).
WITH sys_candidates AS (
  SELECT s2.id AS sys_id, s2.name,
         MIN(z.organisation_id::text)::uuid AS organisation_id
  FROM "sys" s2
  CROSS JOIN LATERAL unnest(s2.zones) AS reference(zone_id)
  LEFT JOIN "zone" z ON z.id = reference.zone_id
  WHERE s2.organisation_id IS NULL
  GROUP BY s2.id, s2.name
  HAVING COUNT(DISTINCT z.organisation_id) = 1
     AND bool_and(z.organisation_id IS NOT NULL)
),
ranked AS (
  SELECT sys_id, name, organisation_id,
         ROW_NUMBER() OVER (
           PARTITION BY organisation_id, name
           ORDER BY sys_id
         ) AS rn
  FROM sys_candidates
)
UPDATE "sys" s
SET organisation_id = r.organisation_id
FROM ranked r
WHERE s.id = r.sys_id
  AND r.rn = 1
  AND NOT EXISTS (
    SELECT 1 FROM "sys" x
    WHERE x.organisation_id = r.organisation_id AND x.name = s.name AND x.id <> s.id
  );

-- 5. All module ownership sources must agree, including references from systems
--    other than a logic module's parent. Unknown/missing owners veto inference.
WITH module_systems AS (
  SELECT id AS mod_id, control_system_id AS sys_id
  FROM "mod" WHERE control_system_id IS NOT NULL
  UNION
  SELECT m.id AS mod_id, s.id AS sys_id
  FROM "mod" m INNER JOIN "sys" s ON m.id = ANY(s.modules)
),
module_owners AS (
  SELECT links.mod_id, MIN(s.organisation_id::text)::uuid AS organisation_id
  FROM module_systems links
  LEFT JOIN "sys" s ON s.id = links.sys_id
  GROUP BY links.mod_id
  HAVING COUNT(DISTINCT s.organisation_id) = 1
     AND bool_and(s.organisation_id IS NOT NULL)
)
UPDATE "mod" m
SET organisation_id = owners.organisation_id
FROM module_owners owners
WHERE m.id = owners.mod_id AND m.organisation_id IS NULL
  AND (
    COALESCE(m.edge_id, '') = ''
    OR EXISTS (
      SELECT 1 FROM "edge" e
      WHERE e.id = m.edge_id AND e.organisation_id = owners.organisation_id
    )
  );

-- 6. System-scoped trigger definitions
UPDATE "trigger" t
SET organisation_id = s.organisation_id
FROM "sys" s
WHERE t.control_system_id = s.id
  AND s.organisation_id IS NOT NULL
  AND t.organisation_id IS NULL;

-- 7. Edges via their bound user's authority. Same collision skip (edge
--    carries a (organisation_id, name) partial unique index).
WITH edge_candidates AS (
  SELECT e.id, e.name, a.organisation_id,
         ROW_NUMBER() OVER (
           PARTITION BY a.organisation_id, e.name
           ORDER BY e.id
         ) AS rn
  FROM "edge" e
  INNER JOIN "user" u ON e.user_id = u.id
  INNER JOIN "authority" a ON u.authority_id = a.id
  WHERE a.organisation_id IS NOT NULL
    AND e.organisation_id IS NULL
)
UPDATE "edge" e
SET organisation_id = c.organisation_id
FROM edge_candidates c
WHERE e.id = c.id
  AND c.rn = 1
  AND NOT EXISTS (
    SELECT 1 FROM "edge" x
    WHERE x.organisation_id = c.organisation_id AND x.name = e.name AND x.id <> e.id
  );
END;
$tenancy_migration$;
-- +micrate StatementEnd

-- +micrate Down
-- Deliberate no-op: the backfill only fills NULLs and creates rows that
-- operators may since have adopted; unwinding it automatically could destroy
-- hand-made ownership assignments. Rolling back the schema migration removes the columns and tables on a fresh installation.
