# Mobile app: sign-in and offline sync

The Notebook.ai mobile app keeps a copy of the user's notebook in a local database, works
offline, and syncs with these two endpoints, plus `POST /api/v1/images` for uploading gallery
image files (see [Images](#images)). Everything else (books, the Stream) uses the regular
`/api/v1` REST endpoints.

| | |
|---|---|
| `GET /api/v1/sync/pull` | Everything that changed after a cursor |
| `POST /api/v1/sync/push` | Apply the device's queued changes |
| `POST /api/v1/images` | Upload a gallery image's file |
| Code | `Api::V1::SyncController`, `Api::V1::ImagesController`, `SyncFeed`, `SyncPush`, `SyncSerializer`, `SyncWriting`, `SyncImages`, `Syncable`, `SyncableImage` |
| Tests | `test/controllers/api/v1/sync_api_test.rb`, `test/controllers/api/v1/sync_writing_api_test.rb`, `test/controllers/api/v1/sync_images_api_test.rb`, `test/controllers/api/v1/sync_goals_api_test.rb`, `test/integration/mobile_app_oauth_test.rb` |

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
templates those pages use, and their field values. The same goes for documents, timelines
(with their events) and books (with their chapter lists); document folders are the user's own.
Gallery images come with the page, document, timeline or book they're on. Writing goals and
the words-written ledger are the user's own. Thirteen collections are pulled:

| Collection | Rows | Server tables |
|---|---|---|
| `pages` | Every page type, universes included (`type`: "Universe", "Character", ...) | `universes`, `characters`, ... |
| `categories` | Template categories (`entity_type`: "Character", ...) | `attribute_categories` |
| `fields` | Template fields, in a category (`category_uuid`) | `attribute_fields` |
| `values` | One per page per field (`page_type` + `page_uuid`, `field_uuid`) | `attributes` |
| `folders` | Document folders (`parent_folder_uuid`) | `folders` (context "Document") |
| `documents` | Documents, in a folder (`folder_uuid`) and universe (`universe_uuid`) | `documents` |
| `timelines` | Timelines (`universe_uuid`) | `timelines` |
| `timeline_events` | Events on a timeline (`timeline_uuid`), ordered by `position` | `timeline_events` |
| `books` | Books (`universe_uuid`, `status`, `blurb`, ...) | `books` |
| `book_documents` | A book's chapters: a document (`document_uuid`) in a book (`book_uuid`), ordered by `position` | `book_documents` |
| `images` | Gallery images on a page, document, timeline or book (`owner_type` + `owner_uuid`), ordered by `position` | `image_uploads`, `basil_commissions` (saved ones) |
| `writing_goals` | The user's writing goals | `writing_goals` |
| `word_counts` | The user's words-written ledger, the last 400 days (see [Writing goals and words written](#writing-goals-and-words-written)) | `word_count_updates` |

Documents, timelines, events and books carry their tags as a list (`tags: ["draft"]`); documents and
events carry their linked pages as a list of page codes (`linked_pages: ["Character-12"]`),
like link values. Changing a tag or a linked page on the website gives the row a new version.
Document bodies are HTML, as the website's editor writes them.

A pull's `collections` lists the collections the server syncs. An app that knows more than
that (talking to an older server) keeps its changes to the others in its outbox.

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

Document revisions go up through push (collection `document_revisions`) but aren't pulled; see
"History" below.

Not synced yet: document analyses, tag colors, mentions ("mentioned in" backlinks; devices work them out from the text).
Document passwords are set over REST (see "Document passwords"); a protected document syncs with
`privacy: "password"`.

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

Each mutation may also carry `edited_at` (when the change was made on the device; a time in the
future counts as now) and `count_words: false`; see
[Writing goals and words written](#writing-goals-and-words-written).

At most 100 mutations per push, applied in order, each in its own transaction. Create a page
before the values and links that refer to it. Every mutation needs a device-made `id` (up to
64 characters): pushes are idempotent by id, so retry freely after a dropped connection. Keep a
change in the outbox until its result comes back.

| collection | op | data |
|---|---|---|
| `pages` | upsert | `type` (required), `name`, `universe_uuid` (or `universe_id`, null for none), `favorite`, `archived`, `privacy` ("private"/"public", owner only), `deleted_at: null` (restores it from the trash, see below) |
| `pages` | delete | `type`. Moves the page to the trash. |
| `values` | upsert | `page_type`, `page_uuid`, `field_uuid`, `value`. Links: a list of codes, which may use uuids (`"Location-<uuid>"`) for pages created offline. Tags: a list or delimited string. |
| `values` | delete | Same as upsert; clears the value. |
| `categories` | upsert | `entity_type` (new only), `label`, `icon`, `description`, `hidden`, `position` |
| `categories` | delete | Not allowed for a category holding the name, universe or tags field. |
| `fields` | upsert | `category_uuid` (required when new; moves the field otherwise), `label`, `field_type` ("text_area" or "link", new only), `field_options` (`linkable_types` for link fields, `display_style` for link fields: "tags" / "list" / "cards", `input_size` for text fields: "small" / "medium" / "large"; only the options sent change, an empty string removes one), `description`, `hidden`, `position` |
| `fields` | delete | Not allowed for name, universe and tags fields. Deleting a category's last field deletes the category, as on the website. |
| `folders` | upsert | `title`, `parent_folder_uuid` (null for the top level) |
| `folders` | delete | Deletes for good (folders have no trash). Documents and folders in it move up to its parent, as on the website. Gives a `deleted` tombstone. |
| `documents` | upsert | `title`, `body` (HTML), `synopsis`, `notes_text`, `status` ("idea" ... "complete"), `folder_uuid`, `universe_uuid`, `favorite`, `archived`, `privacy` ("private"/"public"; a password is set with `PATCH /api/v1/documents/:id/password`, and pushing privacy removes one), `tags`, `linked_pages`. Owner only. |
| `documents` | delete | Moves the document to the trash. Owner only. |
| `timelines` | upsert | `name`, `subtitle`, `description`, `notes`, `private_notes`, `universe_uuid`, `favorite`, `archived`, `privacy` (owner only), `tags`. Creating one needs Premium, as on the website. A timeline made here gets no automatic first event: send it. |
| `timelines` | delete | Moves the timeline to the trash. Owner only. |
| `timeline_events` | upsert | `timeline_uuid` (new only), `title`, `time_label`, `end_time_label`, `description`, `notes`, `private_notes`, `event_type` (general, setup, exposition, inciting_incident, complication, obstacle, conflict, progress, revelation, transformation, climax, resolution, aftermath), `position` (1-based; moves the event and renumbers the rest), `tags`, `linked_pages` |
| `timeline_events` | delete | Moves the event to the trash. |
| `images` | upsert | `position` (1-based, across the whole gallery; renumbers the rest), `pinned` (default cover), `cover_for` (list of shapes), `focal_x`, `focal_y`, `crops` (a patch, see [Images](#images)), `notes`, `privacy` (uploads only). Only for an image that exists: upload new ones first. |
| `images` | delete | Uploads are deleted for good (tombstone) and give back their upload space; Basil images move to the trash. First-party app only. |
| `writing_goals` | upsert | `title`, `target_word_count`, `start_date`, `end_date` (dates, after the start), `active`, `archived`, `completed_at` |
| `writing_goals` | delete | Deletes for good (goals have no trash). Gives a `deleted` tombstone. |
| `word_counts` | upsert | Without `entity_uuid`: a manual adjustment, `for_date` + `word_count` (negative removes words). With `entity_type` + `entity_uuid`: words counted on the device before the account was linked (`for_date`, `starting_count`, `word_count`). Changing an existing row takes `for_date` and `word_count`. |
| `word_counts` | delete | Deletes the row for good (tombstone). |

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

### Restoring from the trash

Pages, documents, timelines, timeline events and books in the trash come back when a device
pushes an upsert with `deleted_at: null` (other fields in the same upsert are saved too), as the
website's "Recently deleted" page does. Only the official app can, and only someone who may
delete the row (pages: the owner or the universe's owner; documents, timelines and books: the
owner; events: anyone who can edit the timeline). Without `deleted_at: null`, an edit to a row in
the trash is still rejected as `deleted`. The website lists the trash for 48 hours (7 days with
Premium); rows it deleted for good come back as rejected `deleted`.

### @-links in text

Text (page text fields, document bodies, event descriptions, ...) links pages with the website's
`[[Character-12]]` tokens. A device linking a page it made offline may write the page's uuid
(`[[Character-<uuid>]]`): push swaps it for the id when the server has that page, so create the
page first. A uuid token for a page the server doesn't have yet is kept, and the website resolves
it by uuid once the page arrives.

## Account settings, templates and notifications

`GET /api/v1/me` lists every page type in `content_types` with `can_create` and `enabled`: whether
it's switched on in the person's notebook (the website's "Customize your notebook pages").
`PATCH /api/v1/me` with `enabled_page_types: ["Character", ...]` (the official app only) switches
on exactly those types; Universe is always on.

Resetting a template to the defaults (the template editor's reset button) is REST, since it
recreates the built-in fields: `GET /api/v1/templates/:content_type/reset` returns what would
change (custom categories and fields, values that would be lost); `POST` does it (official app
only). The deleted and recreated categories and fields reach devices in the next pull.

The website's notifications (new followers, shares, finished analyses, ...) are REST, official
app only: `GET /api/v1/notifications?page=` (newest first, 50 a page, with `unread_count` and
`has_more`; each has `message` as plain text, the site's `message_html`, `icon`, `icon_color`,
an absolute `url`, `happened_at` and `viewed_at`), `POST /api/v1/notifications/:id/read` and
`POST /api/v1/notifications/read_all`.

## Images

A page's gallery is the same on the website and in the app: uploaded images and saved Basil
images, in order, with a default cover, covers for particular shapes, notes, privacy and
framing (`docs/gallery_ux_plan.md`). The app creates an image by uploading its file; every
other change goes through push.

### Uploading

    POST /api/v1/images   (multipart/form-data)
      uuid        the image's uuid, made on the device (required)
      owner_type  "Character", ..., "Document" or "Timeline"
      owner_uuid  the owner's uuid (or owner_id)
      file        the image
      privacy     "public" (default) or "private"

    201 { "image": { ...an images row... }, "remaining_kb": 48210 }

The upload goes through the website's `ImageUploadService`: HEIC is converted to JPEG, files
must be under 25 MB, and the file's size is charged against the user's upload space (`upload_space`
in `GET /api/v1/me`). Uploading the same `uuid` again returns the stored image (`200`) without
charging, so retry freely. Errors are `422` with a `code`: `out_of_bandwidth` (with
`remaining_kb`), `too_large`, `not_an_image`, `invalid`; `404 owner_not_found`; `403 forbidden`.
Push changes for a new image only after its upload succeeds.

### The `images` row

    { "uuid": "...", "id": 42, "kind": "upload", "owner_type": "Character", "owner_uuid": "...", "owner_id": 12,
      "user_id": 1, "position": 1, "pinned": true, "cover_for": ["banner"],
      "focal_x": 0.5, "focal_y": 0.3, "crops": { "banner": { "x": 0, "y": 0.1, "w": 1, "h": 0.33 } },
      "notes": "At the docks", "privacy": "public", "width": 3024, "height": 4032, "byte_size": 912345,
      "urls": { "square_sm": "...", "square": "...", "card": "...", "banner_sm": "...", "banner": "...",
                "social": "...", "large": "...", "xlarge": "...", "original": "..." },
      "framed_at": "2026-12-19T10:00:00Z", "created_at": "...", "updated_at": "...", "deleted_at": null, "version": 9100 }

- `kind` is `upload` or `basil`. Basil images can be reordered, framed, covered and deleted, not created.
- Shapes (`ImagePresets`): `banner` 3:1, `card` 3:2, `square` 1:1, `social` 40:21. A crop is a
  rectangle in fractions of the original image and must have its shape's aspect ratio (2%
  tolerance). A shape without a crop uses the largest rectangle of that shape centred on the
  focal point.
- `urls` are full URLs. The shape URLs are cut on the server after an upload or reframe; they're
  `null` until then, and cut to the old framing while a reframe is processing (`framed_at`
  changes when it's done, with a new version). Meanwhile draw the shape from `xlarge` yourself.
- Cover resolution, as on the website: the image whose `cover_for` holds the shape, else the
  `pinned` image, else the first image by `position`.
- Private images are synced to everyone who can edit the page (owner and universe contributors).

### Push rules

- `crops` is a patch: listed shapes are set, `null` removes a shape's crop, shapes not listed
  are kept. Send only the shapes the person changed, so crops made on two devices both survive.
- `pinned: true` or a shape in `cover_for` takes that role from the page's other images, like
  the website's cover buttons; those images get new versions. `pinned: false` clears the default cover.
- `position` moves the image and renumbers the whole gallery 1..n; the others get new versions.
- Notes, privacy and the focal point are last write wins.

## History

A page's changelog and a document's revision history work as on the website. Both are read over
REST while online. Edits a device pushes are recorded like edits on the website, credited to
the signed-in user.

### Page changelog

    GET /api/v1/pages/:content_type/:id/changes?page=1      :id is the page's uuid or integer id

    { "page": { "uuid": "...", "id": 12, "type": "Character", "created_at": "...",
                "created_by": { "id": 1, "name": "@andrew", "avatar_url": null } },
      "stats": { "total_changes": 14, "active_days": 3, "biggest_edit_session": 5, "days_since_creation": 40,
                 "weeks": [{ "week_start": "2026-12-14", "change_count": 4 }, ...],
                 "longest_streak": { "length": 2, "start_date": "...", "end_date": "..." } },
      "changes": [
        { "id": 9, "kind": "field", "action": "updated", "created_at": "...", "change_count": 1, "user": { ... },
          "field": { "uuid": "...", "label": "Role", "field_type": "text_area", "category_label": "Overview",
                     "category_icon": "info", "hidden": false, "old_value": "Smuggler", "new_value": "Captain" } },
        { "id": 8, "kind": "image", "action": "image_added", "created_at": "...", "change_count": 1, "user": { ... },
          "image": { "uuid": "...", "type": "ImageUpload", "privacy": "public", "thumb_url": "...",
                     "changes": { "notes": ["", "At the docks"] } } }
      ],
      "current_page": 1, "total_pages": 1, "total_entries": 2 }

Newest first, 50 a page; `stats` (the website's changelog header) only on page 1. Only people
who can edit the page see it. Values are stored text (link codes, tags joined by `,,,|||,,,`,
`[[Character-12]]` mentions), so render them like field values. Fields labeled "Private ..."
come with `hidden: true` and "(hidden)" values for everyone but the universe's owner. Image
actions: `image_added`, `image_removed`, `image_updated`, `cover_changed`; `changes` keys are
`notes`, `privacy`, `framing`, `cover` and `cover:<shape>`.

### Document revisions

A revision is a version of a document kept just before a save replaced it, and never changed
afterwards. The website keeps one on the first save after five minutes without one (so the end
of every writing session is kept) and whenever a save removes at least 50 words (or a quarter
of the text, if less). A device keeps revisions by the same rules while it edits, and pushes them:

    { "collection": "document_revisions", "op": "upsert", "uuid": "...",
      "data": { "document_uuid": "...", "title": "Chapter 1", "body": "<p>...</p>", "synopsis": null,
                "notes_text": null, "saved_at": "<when the text was written>", "kept_at": "<when the revision was made>" } }

- Push a revision before the document change that replaced its text. The server skips a
  revision with the same text as the one before it (result `applied` with `duplicate_of`, and no
  `record`), so the website's own revision of the same save isn't kept twice.
- Revisions can't be changed: pushing an existing uuid again returns it unchanged.
- `op: "delete"` moves a revision to the trash. Deleting one anywhere sends devices a tombstone
  (collection `document_revisions`).
- Restoring: push the document with the revision's text and `"restored_from_revision": "<uuid>"`.
  The server keeps the text being replaced first (as the website's restore does) and doesn't
  count the restored words as written today.
- Result rows never include the text: `{ uuid, id, document_uuid, document_id, title, cached_word_count, saved_at, kept_at, deleted_at, version: null }`.

Revisions aren't pulled, since a document can have thousands. List and open them over REST:

    GET    /api/v1/documents/:document_id/revisions?page=1     newest first (by kept_at), 60 a page, without text
    GET    /api/v1/documents/:document_id/revisions/:id        one revision with body, synopsis and notes_text
    DELETE /api/v1/documents/:document_id/revisions/:id

The list also returns `document` (its current word count and `updated_at`), `revision_before_page`
(to compare the page's oldest revision with), `first_backup_at` and `total_entries`. Ids are
uuids or integer ids. Only people who can edit the document see its revisions, even when the
document is public.

## Writing goals and words written

The website's writing goals, words written today, streaks, Writing Activity and word count log
all come from two tables, which sync as `writing_goals` and `word_counts`.

A `word_counts` row is one tracked thing (`entity_type` + `entity_uuid`: a page, document, timeline
event or book) on one day (`for_date`, in the account's time zone) that the person changed it:
`word_count` is its words after their last change that day and `starting_count` what it had when
the day began, so the day's words are `word_count - starting_count` (at least 0). Manual
adjustments have `entity_type: "ManualAdjustment"`, no `entity_uuid`, `starting_count: 0`, and
`word_count` is the words added (negative removes). Totals over a range add up each thing's days
and never go below 0 for one thing. Words are counted with `WordCountService` (the app has a port
tested on `test/fixtures/files/word_count_cases.json`). Counted: prose page fields (not link,
universe or tags fields), a document's body, a timeline event's title and description, a book's
description and blurb.

The server writes the ledger: pushing a change to any of those credits its words to the person
who pushed it, as editing on the website does. The device doesn't push its own counts, except:

- **`edited_at`**: the day a change counts towards is the day of `edited_at` in the account's time
  zone, so writing done offline counts on the day it was written, not the day it synced. A dated
  change is counted during the push, so the pull right after it has the rows. Without it, the
  change counts on the day it's pushed, in the background.
- **Before the account was linked**: a device that counted writing on its own sends those days as
  `word_counts` upserts with `entity_uuid`, and marks the rebuilt mutations `count_words: false`
  so the same words aren't counted twice. A day the server already has for that thing keeps
  whichever credits more (the result has `client_uuid`).
- **Restoring a revision** with a dated push doesn't count the restored words.

`GET /api/v1/me` gives `time_zone` (IANA, like "America/Denver") and `time_zone_chosen` (whether
the person picked it on the website). While it isn't chosen, the app sends the phone's zone with
`PATCH /api/v1/me {"time_zone": "America/Denver"}` (first-party app only), which, like the website's
automatic time zone, only changes an account still on the UTC default.

## Books

A book is a list of documents (its chapters) with a name, subtitle, blurb, description, status
(`writing`, `revising`, `submitting`, `published`), privacy, universe and tags, like the
website's book pages. Collaborators on its universe pull it; only its owner changes it, as on
the website.

- `books` upsert: `name` (a blank name becomes "Untitled book"), `subtitle`, `description`,
  `blurb`, `status`, `privacy`, `universe_uuid`, `favorite`, `archived`, `tags`. Delete moves the
  book to the trash (first-party app only).
- `book_documents` upsert with `book_uuid` and `document_uuid` adds a chapter (your own
  documents only; a document already in the book is `rejected` as `duplicate` with the existing
  chapter as `record`). `position` (1-based) moves it; the other chapters get new versions.
  Delete takes the chapter out of the book (the document stays); devices get a `deleted`
  tombstone, since chapter rows have no trash.

## Document passwords

A document can be password protected, as on the website's privacy menu. It syncs with
`privacy: "password"`; the password and its digest never sync. Only the owner can protect a
document, from the official app (first-party token), online:

    PATCH  /api/v1/documents/:document_id/password   {"password": "..."}     protect, or change the password
    DELETE /api/v1/documents/:document_id/password   {"privacy": "private"}  remove it ("private" or "public")

`:document_id` is a uuid or an integer id. Both answer `{"privacy": ..., "document": {...}}`, the
document as pull sends it. Passwords are 5 to 72 characters (`invalid_password` otherwise).
Pushing a document's `privacy` ("private"/"public") also removes a password, like choosing
another option in the website's menu; pushing `"password"` is rejected.

Making anything public needs a confirmed email address, as on the website; `GET /api/v1/me`
says so with `can_publish`. A push that makes something public without it is rejected
(`invalid`), so the app offers Public only when `can_publish` is true.

Who can read a protected document doesn't change for synced devices: the owner and the
contributors to its universe read it without the password (DocumentAuthorizer), and those are
the only people whose devices pull it. Everyone else opens its link on the website and enters the
password there. Setting a new password locks out website readers who entered the old one.

## Premium

Premium is decided by the server: `/api/v1/me` sends `premium` and each content type's
`can_create`. `GET /api/v1/premium` adds what the account has: `source` (`"subscription"`,
paid on the website; `"store"`, bought in the app; or `"code"`), `plan` (`name`,
`monthly_cents`), `store` (`store`, `product_id`, `expires_at`, `will_renew`, `billing_issue`,
`management_url`), `codes` (active Premium codes: `content_types`, `expires_at`) and
`premium_until` (when the last code ends; null otherwise).

`POST /api/v1/premium/redeem` with `{code}` redeems a Premium code, as the website's billing
page does (first-party app only). It answers the same status plus `redeemed` (`content_types`,
`days`), or 422 with `code` `invalid`, `used_up`, `already_redeemed` or `not_activated` and the
website's message.

### Google Play subscriptions (RevenueCat)

The app sells Premium through Google Play with RevenueCat's SDK, logged in as the Notebook.ai
user id (`Purchases.logIn("<user id>")`). The server never trusts the app's word for a purchase:
after a purchase or restore the app calls `POST /api/v1/premium/refresh` (first-party only), and
RevenueCat calls `POST /webhooks/revenuecat` on every purchase event. Both fetch the customer from
RevenueCat's API (`GET /v1/subscribers/:id`) and store the `premium` entitlement as a
`StoreSubscription` (`RevenueCatService`), which counts toward `on_premium_plan?`, Premium page
types, unlimited universes and Premium upload space until it expires (grace periods included).
Refresh answers the status above, or 503 `store_not_configured` / 502 `store_unreachable`.

Server settings: `REVENUECAT_SECRET_KEY` (secret API key), `REVENUECAT_WEBHOOK_AUTH` (the exact
Authorization header set on the webhook), `REVENUECAT_ENTITLEMENT` (default `premium`) and
`REVENUECAT_ALLOW_SANDBOX=1` to let test purchases grant Premium (test servers only).

## Collaboration

Universes can have contributors, as on the website's contributors panel. Contributors see,
create and edit everything in the universe, but can't delete other people's pages, change a
page's universe or privacy, or invite people; push refuses those. Shared universes and their
pages sync like any others (see "A universe that newly appears" under Pull, and the
`access_lost` tombstone). Pages render from their owner's template, which the pull includes.

Who is in a universe comes over REST (online only):

    GET /api/v1/collaboration
    { "universes": [ { "uuid": "...", "id": 12, "name": "Eldoria", "role": "owner",
                       "owner": { "id": 1, "name": "@andrew", "avatar_url": null },
                       "contributors": [ { "id": 5, "pending": false, "user": { ... }, "email": null,
                                           "you": false, "created_at": "..." } ] } ] }

Universes the user owns that have contributors or invites, and universes they contribute to
(owned first, then by name). Pending invites (`user: null`) carry their `email` for the owner
only, and are left out of universes the user only contributes to.

- `POST /api/v1/universes/:universe_id/contributors {email}`: the owner invites someone
  (`:universe_id` is a uuid or id). An address with an account is added at once and notified;
  any other gets an emailed link and stays `pending`. Errors: `invalid_email`, `own_universe`,
  `already_contributor` (422), `forbidden` (not the owner).
- `POST /api/v1/contributors/:id/resend`: the owner sends a pending invite's email again
  (`already_accepted` once it's used).
- `DELETE /api/v1/contributors/:id`: the owner removes someone, or a contributor leaves
  (`{removed: true, left: true}`). Both get a notification; the removed person's devices get
  an `access_lost` tombstone.
- `GET /api/v1/universe_invite?token=...` and `POST /api/v1/universe_invite/accept {token}`:
  an invite link (`https://www.notebook.ai/universe_invite?token=...`) opened in the app.
  `invite.status` is `pending` (can be accepted), `accepted`, `own_universe` or
  `already_contributor`; a used or expired token is a 404 `invite_invalid`. After accepting,
  the universe arrives with the next pull.

Inviting, resending, removing and accepting are for the official app only (third-party tokens
get `first_party_only`); listing works for any token, limited to the universes it covers.

Invite links open the app on Android through App Links: `/.well-known/assetlinks.json` names
the app's package and its signing certificate fingerprints (the EAS key is built in; add Google
Play's app signing key later with `ANDROID_APP_CERT_FINGERPRINTS`, comma separated).

## How versions work (server side)

`Syncable` (included in every page type, `Attribute`, `AttributeCategory`, `AttributeField`,
`Document`, `Folder`, `Timeline`, `TimelineEvent`, `ImageUpload`, `BasilCommission`)
sets `uuid` on create and gives a row a new `sync_version` on every save, soft delete and
restore. Versions come from the `sync_version_seq` Postgres sequence (`SyncVersion`).

Writes that skip callbacks (`update_all`, `update_column`, `delete_all`, `insert_all`) don't
change the version, so devices won't see them until the row changes again. After a bulk
update of synced rows, call `SyncVersion.bump_all!(relation)`. Template list reordering
(acts_as_list) already does this (`sync_list_siblings`). Gallery cover changes and reordering
(`ContentCoverService`, `GalleryImagesController#sort`) and finished crop regeneration
(`ImageDerivativeService`) bump the images they touch (`SyncImages.bump_gallery!`).

Tombstones (`SyncTombstone`) are written for permanent deletes, contributor removal and pages
moved out of a shared universe. Applied pushes are remembered in `sync_mutations` for 30 days
(`SyncMutation.prune!`).
