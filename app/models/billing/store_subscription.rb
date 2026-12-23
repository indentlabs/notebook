# Premium bought through an app store, as RevenueCat reports it (RevenueCatService keeps these
# in step). Counts toward User#on_premium_plan? while it hasn't expired, including the store's
# grace period after a failed renewal.
class StoreSubscription < ApplicationRecord
  belongs_to :user

  scope :active, -> {
    now = Time.current
    where(expires_at: nil)
      .or(where('expires_at > ?', now))
      .or(where('grace_period_expires_at > ?', now))
  }

  def active?
    ends_at.nil? || ends_at > Time.current
  end

  # When Premium from this subscription stops (nil = never, e.g. a lifetime purchase).
  def ends_at
    return nil if expires_at.nil?

    [expires_at, grace_period_expires_at].compact.max
  end
end
