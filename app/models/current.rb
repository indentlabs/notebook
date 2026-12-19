# Per-request (and per-job) state that Rails resets automatically.
class Current < ActiveSupport::CurrentAttributes
  # Who is making this request, so models can credit an edit to the person who made it (say, a
  # collaborator writing on someone else's page) without threading it through every call.
  attribute :user
  # The site's address for this request, for turning stored paths into full URLs in API
  # responses (see SyncImages.absolute).
  attribute :request_base_url
end
