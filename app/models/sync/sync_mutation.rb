# A pushed change that was already handled, keyed by the device's mutation id, so a retried
# push returns the first answer instead of applying the change twice. Kept for 30 days.
class SyncMutation < ApplicationRecord
  RETENTION = 30.days

  belongs_to :user

  serialize :result, coder: JSON

  def self.prune!
    where('created_at < ?', RETENTION.ago).delete_all
  end
end
