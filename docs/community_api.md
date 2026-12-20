# Community API: profiles, the Stream and collections

The mobile app's version of the website's community pages: public profiles (`/@username`),
the Stream (`/stream`) and page collections (`/collections`). It's REST under
`/api/v1/community`, not synced: the app reads it online and keeps the last answers for
offline reading, like the forums (`docs/forum_api.md`).

It uses the website's own models, so the same rules apply everywhere: private profiles stay
hidden, blocking works both ways, sharing your own page publishes it, submissions to public
collections publish the page, and the same notifications go out.

- **Reading public things works signed out.** Following feeds, posting and anything personal
  need a signed-in user (`401 sign_in_required`).
- **Only the official app (or the site itself) can change anything.** Personal access tokens
  and third-party apps can read, and get `403 first_party_only` on changes.
- **Sharing, commenting and submitting to collections need a confirmed email**
  (`403 confirm_email_required`), as on the website.
- Errors look like the rest of the API: `{ "error": "...", "code": "..." }`.

Pages are named by code, as in link fields: `"Character-12"`, or `"Character-<uuid>"` for a
page the app knows by its sync uuid.

## Shapes

- **user**: `id`, `name`, `username`, `avatar_url`, `favorite_page_type`, `premium`,
  `profile_hidden`, `profile_url`.
- **page** (a card): `type`, `id`, `uuid`, `readable`, `name`, `description` (plain text,
  300 characters), `image_url` (public cover, card shape), `universe` (`id`, `name`),
  `user`, `url`. A page the viewer can't read (it went private after being shared or
  collected) is just `{ type, id, readable: false }`. `type` can also be `Timeline`,
  `Document`, `Collection` or `Topic` (a forum topic) in the Stream.
- **share**: `id`, `message`, `created_at`, `user`, `page`, `secondary_page` (the page added
  when a share is about a collection), `comments_count`, `comments`, `following`,
  `can_edit`, `can_delete`, `url`.
- **comment**: `id`, `message`, `created_at`, `user`, `from_op`, `can_edit`, `can_delete`.
  Comments from people the viewer blocks, or who block the viewer, are left out.
- **collection**: `id`, `title`, `subtitle`, `description`, `color`, `privacy`,
  `page_types`, `allow_submissions`, `auto_accept`, `header_image_url`, `user`,
  `created_at`, `updated_at`, `url`; with details also `followers_count`, `pages_count` and
  `viewer` (`owner`, `following`, `can_submit`, `pending_submissions`).
- **submission**: `id`, `page`, `explanation`, `user`, `submitted_at`, `accepted_at`,
  `editor_pick_position`.

## Profiles

| Request | What it does |
|---|---|
| `GET /users/:id` | A profile. `:id` is a user id or a username (with or without `@`). Returns `user` (the profile fields: `bio`, `favorite_author`, `favorite_genre`, `favorite_book`, `favorite_quote`, `location`, `age`, `gender`, `interests`, `inspirations`, `occupation`, `other_names`, `website`, `member_since`, `followers_count`, `following_count`, and `viewer`: `self`, `following`, `followed_by`, `blocked`, `blocked_by`), `page_counts` by type, `popular_tags`, `featured_universes`, `favorite_pages`, `collections` (their public ones), `published_in`, `total_public_pages`. Hidden profiles are `404 profile_hidden`. |
| `GET /users/:id/pages?type=Character&page=` | Their public pages of a type (or `Timeline`), by name, 20 a page, with `has_more`. |
| `GET /users/:id/activity` | Their public shares and forum posts, newest first (20): `{ type: "share", share }` or `{ type: "forum_post", forum_post: { id, topic_id, topic_slug, topic_title, excerpt } }`. |
| `GET /users/:id/followers?page=`, `GET /users/:id/following?page=` | 100 a page. |
| `GET /users/:id/tags/:slug` | Their public pages with a tag, grouped by type. |
| `POST` / `DELETE /users/:id/follow` | Follow their public updates (notifies them, as on the website). People who block you can't be followed. |
| `POST` / `DELETE /users/:id/block` | Block or unblock. Blocking unfollows both ways. Same list as the forums' block. |
| `GET /pages/:type/:id` | A public page in full: the same shape as `GET /api/v1/pages/:type/:id` plus `owner` and `image_url` (timelines: a card plus `events`). `:id` can be a uuid. Works signed out; private pages are `404` unless the viewer can read them. |

## The Stream

| Request | What it does |
|---|---|
| `GET /stream?scope=following&search=&before=` | `following` (signed in): shares by people you follow and you. `world`: everyone's. People you block, or who block you, are left out. 25 at a time, newest first: pass the returned `before` to get older ones while `has_more`. `search` matches the message or the sharer's name. |
| `GET /shares/:id` | One share with its comments. |
| `POST /shares` `{ page, message }` | Share a page, timeline or document. Your own page becomes public; someone else's must already be public. Notifies the page's owner. Password-protected documents can't be shared. |
| `PATCH /shares/:id` `{ message }`, `DELETE /shares/:id` | The sharer (or a site admin). |
| `POST` / `DELETE /shares/:id/follow` | Get notified about new comments. Sharers and commenters follow automatically. |
| `POST /shares/:id/report` | Report it to the site's moderators. |
| `POST /shares/:id/comments` `{ message }` | Comment (notifies the share's followers). |
| `PATCH /comments/:id` `{ message }` | The commenter. |
| `DELETE /comments/:id` | The commenter, the sharer or a site admin. |

## Collections

| Request | What it does |
|---|---|
| `GET /collections` | Signed in: `mine` (with `pending_submissions`), `followed`, `network` (public ones by people you follow) and `explore` (9 random others). Signed out: `explore` only. |
| `GET /collections/:id?type=&contributor=&sort=&page=` | The collection (details), `editor_picks`, accepted `pages` (25 a page, `has_more`), `contributors`, and `submittable`: the viewer's pages it would take, by type (`{ "Character": [{ id, uuid, name }] }`). `sort`: `recent` (default), `chronological`, `alphabetical`, `shuffle`. Private collections are `404` except for their owner. |
| `POST /collections` | Create one: `title` (required), `subtitle`, `description`, `color`, `privacy`, `allow_submissions`, `auto_accept`, `page_types` (a list), `header_image` (multipart; PNG/JPG/GIF up to 1 MB and 2000 px). Needs Premium (`403 premium_required`). A public one is shared to the Stream. |
| `PATCH /collections/:id` | The owner. Same fields, plus `remove_header_image: true`. |
| `DELETE /collections/:id` | The owner. |
| `POST` / `DELETE /collections/:id/follow`, `POST /collections/:id/report` | |
| `GET /collections/:id/submissions` | Waiting for review (the owner). |
| `POST /collections/:id/submissions` `{ page, explanation }` | Submit a page. The owner can add anything; others need a public collection taking submissions of that type (`403 not_accepting`). Submitting your page to a public collection publishes it. Answers `accepted: true` when it went straight in (the owner's, or auto-accept). |
| `POST /submissions/:id/approve`, `POST /submissions/:id/pass` | Review (the owner). Approving notifies the submitter and the collection's followers. |
| `DELETE /submissions/:id` | Take a page out (the owner). |
| `POST /collections/:id/editor_picks` `{ submission_id }` | Add an accepted page to the Editor's Picks (up to 6). |
| `PATCH /collections/:id/editor_picks/:submission_id` `{ position }` | Move it (1-6); a page already there swaps places. |
| `DELETE /collections/:id/editor_picks/:submission_id` | Remove it from the picks. |

All paths are under `/api/v1/community`.
