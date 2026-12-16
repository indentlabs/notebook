class TimelineEventEntity < ApplicationRecord
  belongs_to :entity, polymorphic: true
  belongs_to :timeline_event

  # Linked pages sync as part of the event (docs/mobile_sync.md)
  after_commit { TimelineEvent.unscoped.find_by(id: timeline_event_id)&.bump_sync_version_without_callbacks }
end
