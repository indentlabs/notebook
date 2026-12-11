# Full notebook export (zip)

A complete, lossless copy of one user's notebook, made for backups and for
importing into other apps (first of all Notebook 2, the desktop app). It is a
raw dump of our data, not a finished file format for any one app: importers
own the mapping. Keep it that way, so a change to an importer never needs a
deploy here, and a change here never needs a change in an importer unless the
`version` goes up.

Built by `NotebookExportJob` (Sidekiq, `export` queue) through
`NotebookExportService`; the result is stored as a `NotebookExport` attachment
and offered on the Export page. Pages are read in batches, and the zip is
streamed to a temp file, so memory use doesn't grow with the account.

## Compatibility rules

- `manifest.json` carries `format: "notebook.ai-export"` and an integer
  `version` (currently **1**).
- Adding keys, files or page types is **not** a version change. Importers
  must ignore what they don't know.
- Renaming or removing a key, or changing what a value means, **is** a
  version change. Update this file and the test in
  `test/services/notebook_export_service_test.rb` together.
- All ids are Notebook.ai database ids (integers). They are stable, so an
  importer can use `"<Type>-<id>"` to recognise a page it imported before.
- Times are ISO 8601 in UTC. Absent values are `null` or left out.

## Layout

```text
manifest.json
templates.json
pages/<Type>.jsonl          one line per page, e.g. pages/Character.jsonl
documents.jsonl             document metadata, one line per document
documents/<id>.html         document body (HTML from the editor)
folders.json
books.jsonl
timelines.jsonl
images.jsonl                image metadata
images/<image key>.<ext>    original image files (unless left out)
```

`.jsonl` files hold one JSON object per line, so they can be read one page at
a time.

### manifest.json

```json
{
  "format": "notebook.ai-export", "version": 1,
  "exported_at": "2026-12-11T09:00:00Z",
  "user": { "id": 1, "username": "andrew", "name": "Andrew" },
  "page_types": ["Universe", "Character", "..."],
  "includes_images": true,
  "counts": { "Character": 12, "documents": 3, "images": 9, "...": 0 },
  "skipped": [ { "kind": "image", "key": "upload-12", "reason": "missing file" } ]
}
```

### templates.json

Every page type's template, including hidden categories and fields (they
still hold answers). Deleted ones are left out.

```json
{ "Character": { "categories": [ {
    "id": 10, "name": "overview", "label": "Overview", "icon": "info",
    "description": null, "hidden": false, "position": 1,
    "fields": [ {
      "id": 100, "name": "name", "old_column_source": "name",
      "label": "Name", "field_type": "name", "description": null,
      "hidden": false, "position": 1, "privacy": "public",
      "field_options": null
    } ] } ] } }
```

`old_column_source` is the stock field key from `config/attributes/*.yml`
(`role`, `eyecolor`, ...) and is `null` for fields the user added.
`field_type` is one of `name`, `universe`, `tags`, `text_area` (also seen as
`textarea`) and `link`; `field_options.linkable_types` (when present) lists
the page types a link field accepts.

### pages/&lt;Type&gt;.jsonl

```json
{ "type": "Character", "id": 42, "name": "Aria", "universe_id": 3,
  "privacy": "private", "favorite": false, "archived_at": null,
  "created_at": "...", "updated_at": "...",
  "values": { "100": "Aria", "101": "[\"Location-7\",\"Item-2\"]" },
  "columns": { "role": "Protagonist" },
  "tags": [ { "tag": "main cast", "color": "blue" } ] }
```

- `values` is keyed by template field id and holds the raw stored text.
  Link fields hold a JSON array of link codes, `"<Type>-<id>"`. A stock link
  field that was never edited since the old relation tables is filled from
  that relation (as the site shows it). Any text can contain mention tokens,
  `[[Character-42]]`.
- `columns` holds the page's non-empty legacy table columns. Older pages may
  keep an answer only there; when `values` has nothing for a field, use the
  column named by the field's `old_column_source`.
- Universe pages have `universe_id: null`.

### documents.jsonl

```json
{ "id": 5, "title": "Chapter 1", "universe_id": 3, "folder_id": 2,
  "synopsis": "...", "notes": "...", "status": 2, "favorite": false,
  "privacy": "private", "password_protected": false, "archived_at": null,
  "word_count": 2300, "created_at": "...", "updated_at": "...",
  "body": "documents/5.html" }
```

The body file is the HTML the document editor saved and can contain mention
tokens and `https://www.notebook.ai/plan/<types>/<id>` links.

### folders.json

`[ { "id": 2, "title": "Drafts", "context": "Document", "parent_folder_id": null } ]`

### books.jsonl

`{ "id": 1, "name": "...", "subtitle": "...", "description": "...", "blurb": "...",
"status": 0, "universe_id": 3, "privacy": "private", "favorite": false,
"archived_at": null, "created_at": "...", "updated_at": "...", "document_ids": [5, 6] }`

`document_ids` is the book's chapter order.

### timelines.jsonl

A timeline with its events in order. Each event's `entities` are link codes.

```json
{ "id": 1, "name": "...", "subtitle": "...", "description": "...", "notes": "...",
  "private_notes": "...", "universe_id": 3, "privacy": "private", "favorite": false,
  "archived_at": null, "created_at": "...", "updated_at": "...",
  "events": [ { "id": 9, "title": "...", "time_label": "...", "end_time_label": "...",
    "description": "...", "notes": "...", "private_notes": "...", "event_type": "general",
    "importance_level": "minor", "status": "completed", "position": 1,
    "entities": ["Character-42"] } ] }
```

### images.jsonl

Uploaded images (`upload-<id>`) and saved Basil images (`basil-<id>`).

```json
{ "key": "upload-12", "page": "Character-42", "file": "images/upload-12.jpg",
  "filename": "aria.jpg", "content_type": "image/jpeg", "byte_size": 81234,
  "width": 1200, "height": 1600, "pinned": true, "position": 1,
  "privacy": "public", "notes": null, "focal_x": 0.5, "focal_y": 0.4,
  "crops": {}, "cover_for": null, "created_at": "..." }
```

`file` is `null` when the export was made without images. An image whose file
couldn't be read is left out and listed in the manifest's `skipped`.
