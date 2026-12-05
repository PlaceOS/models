# PlaceOS Models

[![CI](https://github.com/PlaceOS/models/actions/workflows/ci.yml/badge.svg)](https://github.com/PlaceOS/models/actions/workflows/ci.yml)
[![Documentation](https://img.shields.io/badge/Documentation-available-github.svg)](https://placeos.github.io/models)
[![Changelog](https://img.shields.io/badge/Changelog-available-github.svg)](/CHANGELOG.md)

The database models for [PlaceOS](https://place.technology/) in [crystal](https://crystal-lang.org/).

PlaceOS is a distributed application, with many concurrent event sources that require persistence.
The models are stored in [PostgreSQL](https://www.postgresql.org/) using [pg-orm](https://github.com/spider-gazelle/pg-orm). PostgreSQL also serves as the event bus and search index:

- **Changefeeds:** changes to models are captured by PostgreSQL triggers, so services can react to them with `Model.changes` (see [Runtime changefeed notifications](#runtime-changefeed-notifications)).
- **Search:** text search uses PostgreSQL full-text search over generated `search_vector` columns.
- **Schema:** the schema is managed by the SQL migrations in [`migration/db/migrations`](./migration/db/migrations), which are run with [micrate](https://github.com/amberframework/micrate).

## Configuration

### Environment

| Key                     | Description                                                | Default                       |
| ----------------------- | ---------------------------------------------------------- | ----------------------------- |
| `PG_HOST`               | PostgreSQL host                                            | `localhost`                   |
| `PG_PORT`               | PostgreSQL port                                            | `5432`                        |
| `PG_DB`                 | Database name (or `PG_DATABASE`)                           | `test`                        |
| `PG_USER`               | Database user                                              | `postgres`                    |
| `PG_PASSWORD`           | Database password                                          | `""`                          |
| `PG_QUERY`              | Connection query string, e.g. to configure pooling         | `""`                          |
| `PG_RO_HOST`            | Optional read-only replica host                            |                               |
| `PG_RO_QUERY`           | Connection query string for the read-only replica          | `PG_QUERY`                    |
| `PG_LOCK_TIMEOUT`       | Timeout on retrying an advisory lock, in seconds           | `5`                           |
| `PLACE_MAX_VERSIONS`    | Number of versions to keep of versioned models             | `20`                          |
| `PLACE_SERVER_SECRET`   | Secret used to encrypt sensitive fields (e.g. settings)    | insecure default, logs a warning |
| `JWT_PUBLIC`            | Base64 encoded public key used to verify JWTs              |                               |
| `JWT_SECRET`            | Base64 encoded private key used to sign JWTs               | insecure default, logs a warning |
| `SIGNAGE_AI_CLEANUP_DAYS` | Days to keep signage AI job records (`0` keeps them forever) | `0`                           |

Alternatively, services can configure the connection from a DSN, for example `PgORM::Database.parse(ENV["PG_DATABASE_URL"])`, which is how the specs connect.

## Runtime changefeed notifications

These models declare the fields that can change without notifying running services:

| Model | Ignored update columns |
| --- | --- |
| `Module` | `updated_at`, `has_runtime_error`, `error_timestamp` |
| `Driver` | `name`, `description`, `update_available`, `update_info`, `compilation_output`, `updated_at`, `search_vector` |
| `Zone` | `name`, `description`, `display_name`, `playlists`, `images`, `updated_at`, `search_vector` |
| `ControlSystem` | `signage_last_seen`, `playlist_item_id`, `name`, `description`, `version`, `updated_at`, `playlists`, `orientation`, `search_vector` |

The SQL trigger skips CDC rows and notifications when an update changes only ignored fields; the values still persist. Automatic `updated_at` and generated `search_vector` changes are included so ordinary metadata saves stay silent. Changes to other columns still notify, even when the same write changes ignored fields. Inserts and deletes are unchanged. Driver saves also skip saving associated modules whose copied name and role already match, preventing redundant module events; `Driver.module_name` and role changes still synchronize associated modules and emit their events. `Driver.module_name`, `Module.name` and `ControlSystem.display_name` are not ignored. Setting or clearing ControlSystem display_name emits an update.

Policies apply to every writer once the model's changefeed is registered. No-op updates on these tables are also silent. Consumers that need current metadata or signage configuration should read PostgreSQL rather than rely on these changefeeds. `created_at` and other unlisted fields remain notification-producing.

Deploy EventBus 1.1.0 or newer to every service that installs CDC triggers before enabling filtering. Older installers can restore the combined trigger and produce unwanted or duplicate events. pg-orm 2.4.1 or newer passes the model declaration, including explicit database-only columns, to EventBus; no core-side filter is required.

Module, Driver and Zone acquire their policies on first registration without a schema migration. For an existing ControlSystem policy, coordinate upgrading its subscribers and explicitly replace the installed policy before they register the new declaration. Old declarations conflict with the new policy, so avoid overlapping registration by the two versions. With the current models loaded, upgrade from the previous ten-column policy using:

```crystal
EventBus.new(ENV["PG_DATABASE_URL"]).replace_cdc_update_policy(
  "sys",
  ignore_update_columns: PlaceOS::Model::ControlSystem.changefeed_ignored_update_columns.not_nil!,
  expected_ignore_update_columns: ["signage_last_seen", "playlist_item_id", "name", "description", "display_name", "version", "updated_at", "playlists", "orientation", "search_vector"]
)
```

For the earlier eight-column policy, omit `playlists` and `orientation` from the expected list. If only the original two-column policy was installed, use `["signage_last_seen", "playlist_item_id"]` as the expected list instead. Fresh installations need no replacement. Do not guess the installed policy or suppress a mismatch error. For rollback, use `replace_cdc_update_policy` with the expected current columns; merely removing a declaration preserves the installed policy.

## Testing

```shell
# prune docker images if you have new migrations that need to run
# since the last time migrations image was built
docker system prune --all

# builds migrations and runs tests in a containerised env
./test
```

## Organisation name validation

`PLACE_TENANCY_ENFORCE` defaults to false, preserving global name uniqueness for
zones, systems, edges and brokers. Enable it consistently across model consumers
to validate names within each organisation instead. Specs can override the shared
setting with `PlaceOS::Model::OrganisationScopedName.enforce = true` or `false`;
assign `nil` to restore the environment default.

After allowing duplicate names across organisations, resolve those duplicates
before disabling enforcement or rolling back to binaries with global validation.
Changing validation mode never renames existing records.

### Upgrading existing ownership

The additive ownership migrations retry only unassigned rows. Assigned ownership
is retained and suspicious references are exposed through
`tenancy_ownership_conflicts` for explicit reconciliation. Unowned brokers and
unscoped trigger definitions remain intentional platform resources.

The eight tenancy migrations follow the December 2 camera-feed migration.
On pre-release databases that already applied a corresponding November version,
Micrate records the new version without replaying that step or undoing it on
rollback. This preserves ownership decisions and reconciliation receipts.

Legacy duplicate authority domains are preserved. Their unique index is deferred
until duplicates are resolved; the report identifies `duplicate_domain` rows and
domains renamed by an older migration as `quarantined_domain`. Resolve these
before enabling tenancy enforcement. The guarded index SQL in
[`20261205101100000_guard_authority_domains.sql`](migration/db/migrations/20261205101100000_guard_authority_domains.sql)
shows how to install the index after explicit resolution. Migrations never merge
domains or organisations automatically.

## Contributing

See [`CONTRIBUTING.md`](./CONTRIBUTING.md).
