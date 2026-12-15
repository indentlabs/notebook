class Contributor < ApplicationRecord
  belongs_to :universe
  belongs_to :user, optional: true

  # Offline sync: a new contributor's devices need the universe, and a removed contributor's
  # devices need to drop it (see docs/mobile_sync.md).
  after_save    :announce_universe_to_sync, if: -> { saved_change_to_user_id? || saved_change_to_id? }
  after_destroy :revoke_universe_from_sync

  private

  # Giving the universe a new version sends it to every device that can see it, including the
  # new contributor's; the app then pulls the rest of that universe with a scoped pull.
  def announce_universe_to_sync
    universe&.bump_sync_version_without_callbacks
  end

  def revoke_universe_from_sync
    return if user_id.nil? || universe.nil? || universe.user_id == user_id

    SyncTombstone.record!(user_ids: [user_id], record: universe, collection: 'pages', reason: 'access_lost')
  end
end
