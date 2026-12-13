# Per-request (and per-job) state that Rails resets automatically.
class Current < ActiveSupport::CurrentAttributes
  # Who is making this request, so models can credit an edit to the person who made it (say, a
  # collaborator writing on someone else's page) without threading it through every call.
  attribute :user
end
