# Forum API (mobile app)

The Notebook.ai mobile app shows the forums natively through `/api/v1/forum`. The endpoints wrap
Thredded's own models, Pundit policies and forms (`Api::V1::Forums::*`), so every rule the website
enforces applies to the app too: who can read and post in a board, locked topics, the moderation
queue and automoderation (`lib/extensions/thredded/post.rb`), confirmed emails, and blocking.

Responses use Notebook's names (board, topic, post, conversation, message) and never expose
Thredded's tables, so the engine behind the forums can change without changing the app.
JSON is built by `ForumApiPresenter`.

## Access

- **Reading is public**, as on the website: GET requests work without a token. Signed-out
  readers see what a signed-out visitor sees. They're rate limited per visitor
  (`api/forum_anonymous` in `config/initializers/rack_attack.rb`).
- **Changes** (posting, following, blocking...) need the signed-in user, through the official
  app (a first-party OAuth client) or the site's own session. Personal access tokens and
  third-party apps can read the forums but get `403 first_party_only` for changes.
- The official app's forum requests don't count toward the daily API limit for tokens.
- **Posting** needs a confirmed email (`403 confirm_email_required`, as on the website) and, from
  the app, agreeing once to the community guidelines (`403 guidelines_required`; see below).

Errors are `{ "error": "message", "code": "code" }`, as in the rest of `/api/v1`.

## Shapes

An **author**:

```json
{ "id": 7, "name": "@quill", "username": "quill", "avatar_url": "https://...",
  "favorite_page_type": "Character", "moderator": false, "badge": "Worldsmith",
  "profile_url": "https://www.notebook.ai/users/7", "blocked": false }
```

`badge` is a Premium member's forum badge text. `profile_url` is null for private profiles.
`blocked` says whether the reader blocked this person.

A **post** carries `content` (the Markdown as written, for quoting and editing) and `body_html`
(rendered as the website shows it: Thredded's Kramdown filters, then `ForumReplacementService`
for page links, `{@reader}` and spam phrases; links made absolute). Its `can` says what the reader
may do (`edit`, `delete`, `report`). `pending` is true while it waits for a moderator.

A **topic** carries its board, author, last poster, `posts_count`, `sticky`, `locked`,
`categories`, read state (`unread`, `unread_posts_count`, `first_unread_page`), `followed`,
`pending` and `can` (`reply`, `edit`, `delete`, `moderate`).

Lists are paged like the website: 50 topics or 25 posts per page, with
`pagination: { page, total_pages, per_page }`.

## Boards and topics

| Request | Does |
| --- | --- |
| `GET /forum/boards` | Board groups and boards with topic and post counts, unread counts and the latest topic, as the forum's front page. Boards that are a page type's discussions have `page_type`. |
| `GET /forum/boards/:board_id/topics?page&category_id` | A board's topics, pinned first (except when filtered by category), plus its `categories` and `can_post`. |
| `POST /forum/boards/:board_id/topics` | Start a topic: `{ title, content, category_ids }`. Answers `{ topic, post, held_for_moderation }`. |
| `GET /forum/topics/unread?page` | Unread topics in every board, followed ones first (signed in). |
| `GET /forum/topics/followed?page` | Topics this person follows, latest first (signed in). |
| `GET /forum/search?q&board_id&page` | Topic search, everywhere or in one board. |
| `GET /forum/topics/:id?page` | A topic and a page of its posts. `page` is a number, `first_unread` (where the reader left off) or `last`. Opening a page marks it read, as on the website. Posts by people the reader blocked are left out. |
| `PATCH /forum/topics/:id` | Rename or recategorize `{ title, category_ids }`; moderators can also set `locked` and `sticky`. |
| `DELETE /forum/topics/:id` | Delete (its author or an admin). |
| `POST /forum/topics/:id/follow`, `DELETE` | Follow or unfollow. |
| `POST /forum/topics/:id/read` | Mark read up to `{ post_id }`. |
| `POST /forum/topics/:id/save_to_document` | Save the topic as one of the person's documents (as the website's "Save to document"). The document then arrives through sync. |

`:board_id` and topic ids accept the slug or the numeric id.

## Posts

| Request | Does |
| --- | --- |
| `POST /forum/topics/:topic_id/posts` | Reply `{ content, quote_post_id }`. Answers `{ post, page, held_for_moderation }`. `403 topic_locked` for locked topics. |
| `GET /forum/posts/:id` | Where a post is: `{ post_id, topic: { id, slug, title }, page }`, for links to posts. |
| `PATCH /forum/posts/:id` | Edit `{ content }`. |
| `DELETE /forum/posts/:id` | Delete (not a topic's first post: delete the topic instead). |
| `POST /forum/posts/:id/report` | Report `{ reason }`: the post goes to the moderation queue (it stays visible while it waits, as on the website), and the reason goes to the moderators' Discord channel (`ForumReport`, `NotifyDiscordOfForumReportJob`). |
| `POST /forum/preview` | `{ content }` to `{ html }`, rendered as a post would be. |

A new post is held for a moderator (`held_for_moderation: true`) when it trips automoderation: a
new account's first post with a link, or a word from `config/forum_word_filter.yml` in the post or
a new topic's title (`ForumWordFilter`). The word filter applies to the website too.

## Private messages

Thredded's private topics, called conversations here.

| Request | Does |
| --- | --- |
| `GET /forum/conversations?page` | This person's conversations, latest first, with `unread`. |
| `POST /forum/conversations` | Start one `{ title, content, user_ids }`. |
| `GET /forum/conversations/:id?page` | A page of messages; by default the last page. Marks it read. |
| `POST /forum/conversations/:id/posts` | Reply `{ content }`. |
| `PATCH /forum/messages/:id`, `DELETE` | Edit or delete your own message (not the first). |
| `POST /forum/messages/:id/report` | Report a message `{ reason }` to the moderators. |

Blocking covers messages, on the website and in the app: you can't start a conversation with
someone who blocked you, or reply in one they're in, and messages from people you blocked are
hidden.

## People

| Request | Does |
| --- | --- |
| `GET /forum/users?q` | Up to 10 people whose username starts with `q` (2+ characters), for @-mentions and new conversations. |
| `GET /forum/blocked` | The people this person blocks. |
| `POST /forum/users/:id/block`, `DELETE` | Block or unblock (the website's `UserBlocking`). |

## You, guidelines and settings

`GET /forum/me` answers `{ signed_in: false }` signed out, otherwise: the person as an author,
`can_post` (and `cant_post_reason`), `guidelines_accepted`, `moderator` (and `moderation_url`: the
moderation queue stays on the website), `unread: { topics, messages }` (the website sidebar's
badge: followed topics with new replies, and unread conversations) and `settings`.

`PATCH /forum/settings` changes `follow_on_mention`, `auto_follow_topics`, `push_replies` and
`push_messages` (Thredded's user preferences and its per-notifier settings, the same ones the
website's forum preferences page shows).

`GET /forum/guidelines` returns the community guidelines (`ForumGuidelines`, also shown at
`/help/community-guidelines`) and whether this person accepted them. `POST
/forum/guidelines/accept` records it (`users.forum_guidelines_accepted_at`). App store rules for
apps with user-generated content ask for terms people agree to before posting, a way to filter
objectionable posts, reporting, blocking and published contact details; the guidelines, the word
filter, reports and blocking cover them.

## Notifications

`POST /forum/devices { token, platform }` registers an Expo push token (`PushDevice`);
`DELETE /forum/devices?token=` forgets it (the app calls it on sign-out).

`ForumPushNotifier` (`lib/forum_push_notifier.rb`) is a Thredded notifier, so Thredded decides who
to tell, as it would for email: followers of a topic get its replies (posting in a topic follows
it, and so does being @-mentioned, unless `follow_on_mention` is off), and the people in a
conversation get its messages. `ForumPushJob` sends them through Expo's push service
(`https://exp.host/--/api/v2/push/send`), says "mentioned you" when the post @-mentions the person,
skips posts by people they blocked, and forgets tokens Expo reports as `DeviceNotRegistered`. The
notification's `data` is `{ type: "reply", topic_id, post_id }` or
`{ type: "message", conversation_id, post_id }`.

Sending to Android phones needs the app's Firebase (FCM) credentials uploaded to Expo; iOS needs
the Apple push key. Both are set up in the Expo project, not here.
