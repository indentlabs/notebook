# Tells one user's devices to drop a synced row they can no longer see. Soft deletes don't
# need one (the row syncs with its deleted_at set); these cover rows that are gone for good
# or that the user lost access to.
#
# Reasons:
#   deleted      - the row was permanently deleted
#   moved        - a page moved out of a universe this user only reaches as a contributor
#   access_lost  - the user was removed from a universe (record is the Universe); devices drop
#                  the universe and every page in it that the user doesn't own
class SyncTombstone < ApplicationRecord
  belongs_to :user

  def self.record!(user_ids:, record:, collection:, reason:)
    return if record.try(:uuid).blank?

    Array(user_ids).compact.uniq.each do |user_id|
      create!(
        user_id:      user_id,
        collection:   collection,
        record_type:  record.class.name,
        record_id:    record.id,
        uuid:         record.uuid,
        reason:       reason,
        sync_version: SyncVersion.next
      )
    end
  end

  # Everyone who can see pages in a universe: its owner and its contributors
  def self.universe_viewer_ids(universe_id)
    return [] if universe_id.blank?

    owner_id = Universe.with_deleted.where(id: universe_id).pick(:user_id)
    ([owner_id] + Contributor.where(universe_id: universe_id).where.not(user_id: nil).pluck(:user_id)).compact.uniq
  end

  def as_sync_json
    {
      collection: collection,
      type:       record_type,
      uuid:       uuid,
      id:         record_id,
      reason:     reason,
      version:    sync_version
    }
  end
end
