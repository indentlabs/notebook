# Per-request (and per-job) state that Rails resets automatically.
class Current < ActiveSupport::CurrentAttributes
  # Who is making this request, so models can credit an edit to the person who made it (say, a
  # collaborator writing on someone else's page) without threading it through every call.
  attribute :user
  # The site's address for this request, for turning stored paths into full URLs in API
  # responses (see SyncImages.absolute).
  attribute :request_base_url
  # For a change pushed by the mobile app (SyncPush): when it was made on the device, so the words
  # count towards that day rather than the day it synced, and whether to leave its words uncounted
  # (changes the app already counted before the account was linked; see docs/mobile_sync.md).
  # Word counts for these changes are recorded in the request, so the app's next pull has them.
  attribute :edited_at
  attribute :skip_word_counts
end
