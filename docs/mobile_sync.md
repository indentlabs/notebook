# Mobile app: sign-in and offline sync

The Notebook.ai mobile app keeps a copy of the user's notebook in a local database, works
offline, and syncs with these two endpoints. Everything else (images, documents, the Stream)
uses the regular `/api/v1` REST endpoints.

| | |
|---|---|
| `GET /api/v1/sync/pull` | Everything that changed after a cursor |
| `POST /api/v1/sync/push` | Apply the device's queued changes |
| Code | `Api::V1::SyncController`, `SyncFeed`, `SyncPush`, `SyncSerializer`, `Syncable` |
| Tests | `test/controllers/api/v1/sync_api_test.rb`, `test/integration/mobile_app_oauth_test.rb` |

## Signing in

The app is a first-party OAuth client (`oauth_applications.first_party`). Create it in each
environment with:

    rake oauth:mobile_app
    # options: MOBILE_APP_CLIENT_ID (default notebook-mobile),
    #          MOBILE_APP_REDIRECT_URIS (default notebookai://oauth/callback, space separated)

The app runs the normal authorization code flow with PKCE (S256) in a browser session:
`/oauth/authorize?client_id=notebook-mobile&scope=read+write&...`, then `POST /oauth/token`.
Because the client is first party, the user isn't shown a consent screen, the token always
reaches every universe, and the token can delete pages (to the trash) and template fields.
Personal access tokens and third-party apps (Claude, ChatGPT, ...) still can't delete anything
(`ApiCredential#can_delete?`). Access tokens last an hour; refresh tokens rotate.

Sync needs a token that reaches every universe (`403 insufficient_scope` otherwise). Pulling
needs `read`; pushing needs `write`.

## What syncs

A device syncs the user's own pages, every page in universes they own or contribute to, the
templates those pages use, and their field values. Four collections:

| Collection | Rows | Server tables |
|---|---|---|
| `pages` | Every page type, universes included (`type`: "Universe", "Character", ...) | `universes`, `characters`, ... |
| `categories` | Template categories (`entity_type`: "Character", ...) | `attribute_categories` |
| `fields` | Template fields, in a category (`category_uuid`) | `attribute_fields` |
| `values` | One per page per field (`page_type` + `page_uuid`, `field_uuid`) | `attributes` |

Templates of other people whose pages the user can see (universe owners and co-contributors)
are included, since their pages use their own templates.

Default template rows carry the key they have in `config/attributes/*.yml`: a category's `name`
(`"overview"`) and a field's `source` (`"role"`, null for fields the user added). Both stay the
same when the user renames the row, so a device can match its built-in default templates to the
user's. Deleted template rows come in the pull too (with `deleted_at`), so a device can tell a
field the user deleted from one they never had.

Rows refer to each other by `uuid`. Integer `id`s are included for the REST API. Link values
are stored as a JSON list of page codes with integer ids (`["Location-4"]`); match them to
local pages by `type` + `id`. Tag values are tags joined by `,,,|||,,,`. The universe field's
value is a universe id.

Not synced yet: documents, folders, books, timelines, images, tags with colors, mentions
("mentioned in" backlinks). Use REST for those.

## Pull

    GET /api/v1/sync/pull?cursor=0&limit=500

    {
      "changes": { "pages": [...], "categories": [...], "fields": [...], "values": [...] },
      "tombstones": [ { "collection": "pages", "type": "Universe", "uuid": "...", "id": 12, "reason": "access_lost", "version": 9001 } ],
      "cursor": 9001,
      "has_more": false
    }

Start at `cursor=0` and repeat with the returned `cursor` until `has_more` is false. Save the
cursor and send it next time. `limit` is 1 to 1000 rows (default 500) across all collections.

- Upsert every row by `uuid`. Rows with `deleted_at` set were moved to the trash: hide them
  (they can be restored on the website, and come back with `deleted_at: null`).
- Tombstones mean "drop this row":
  - `deleted`: permanently deleted.
  - `moved`: a page moved out of a universe the user only reached as a contributor.
  - `access_lost`: the user was removed from a universe (`type` "Universe"). Drop the
    universe and every page in it that the user doesn't own, with their values.
- The cursor never moves past rows changed in the last 10 seconds, so a device may see the
  same row twice. Upserts must be idempotent (they are, by uuid and `version`).
- **A universe that newly appears** (the user was just added as a contributor) arrives as an
  updated universe row, but its pages are older than the device's cursor. When a pull brings a
  universe the device didn't have, pull that universe on its own from the start, with a
  separate cursor: `GET /api/v1/sync/pull?universe_uuid=<uuid>&cursor=0`, until `has_more`
  is false.

Existing rows get their `uuid` and first `version` the first time they're pulled, so a first
sync of a large account may be slower.

## Push

    POST /api/v1/sync/push
    { "mutations": [
      { "id": "m-001", "collection": "pages", "op": "upsert", "uuid": "<new uuid>",
        "data": { "type": "Character", "name": "Mira", "universe_uuid": "<uuid>", "favorite": true } },
      { "id": "m-002", "collection": "values", "op": "upsert", "uuid": "<new uuid>", "base_version": null,
        "data": { "page_type": "Character", "page_uuid": "<uuid>", "field_uuid": "<uuid>", "value": "Smuggler" } }
    ] }

At most 100 mutations per push, applied in order, each in its own transaction. Create a page
before the values and links that refer to it. Every mutation needs a device-made `id` (up to
64 characters): pushes are idempotent by id, so retry freely after a dropped connection. Keep a
change in the outbox until its result comes back.

| collection | op | data |
|---|---|---|
| `pages` | upsert | `type` (required), `name`, `universe_uuid` (or `universe_id`, null for none), `favorite`, `archived`, `privacy` ("private"/"public", owner only) |
| `pages` | delete | `type`. Moves the page to the trash. |
| `values` | upsert | `page_type`, `page_uuid`, `field_uuid`, `value`. Links: a list of codes, which may use uuids (`"Location-<uuid>"`) for pages created offline. Tags: a list or delimited string. |
| `values` | delete | Same as upsert; clears the value. |
| `categories` | upsert | `entity_type` (new only), `label`, `icon`, `description`, `hidden`, `position` |
| `categories` | delete | Not allowed for a category holding the name, universe or tags field. |
| `fields` | upsert | `category_uuid` (required when new; moves the field otherwise), `label`, `field_type` ("text_area" or "link", new only), `field_options` (`linkable_types`), `description`, `hidden`, `position` |
| `fields` | delete | Not allowed for name, universe and tags fields. Deleting a category's last field deletes the category, as on the website. |

Results, in the same order:

    { "results": [
      { "id": "m-001", "status": "applied", "uuid": "...", "version": 9002, "record": { ...the row now... } },
      { "id": "m-002", "status": "conflict", "uuid": "...", "client_uuid": "...", "overwritten_value": "Pilot", "record": {...} },
      { "id": "m-003", "status": "rejected", "code": "page_deleted", "message": "...", "record": {...} }
    ] }

- `applied`: saved. Replace the local row with `record`.
- `conflict`: saved, but someone changed this value after `base_version` (the version the
  device last saw). Their value is in `overwritten_value` and in the page's changelog; show
  "Edited on another device" with a way to view it.
- `rejected`: not saved. Roll back the local change. `record` is the server's row when there is
  one. Codes include `page_deleted` / `deleted` (delete wins: offer to keep the text in a
  "Recovered" list), `forbidden`, `page_not_found`, `field_deleted`, `invalid_field`,
  `invalid`. Rejected mutations aren't remembered, so a retry tries again.
- `client_uuid` is set when the server already had a row for this (two devices both filled in
  the same empty field offline). Re-key the local row from `client_uuid` to `uuid`.
- `duplicate: true` marks a result replayed for a mutation id that was already applied.

Pull again after pushing to pick up side effects (page names from the name field, links).

## How versions work (server side)

`Syncable` (included in every page type, `Attribute`, `AttributeCategory`, `AttributeField`)
sets `uuid` on create and gives a row a new `sync_version` on every save, soft delete and
restore. Versions come from the `sync_version_seq` Postgres sequence (`SyncVersion`).

Writes that skip callbacks (`update_all`, `update_column`, `delete_all`, `insert_all`) don't
change the version, so devices won't see them until the row changes again. After a bulk
update of synced rows, call `SyncVersion.bump_all!(relation)`. Template list reordering
(acts_as_list) already does this (`sync_list_siblings`).

Tombstones (`SyncTombstone`) are written for permanent deletes, contributor removal and pages
moved out of a shared universe. Applied pushes are remembered in `sync_mutations` for 30 days
(`SyncMutation.prune!`).
