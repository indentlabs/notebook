# Returns a user's upload space to the free allowance once the Premium they got
# from a promo code (including prepaid Premium) or an app store subscription has ended.
#
# Queued when a code is redeemed (to run when its promotions end) and by the
# PayPal prepay flow. It sets the allowance from scratch rather than subtracting,
# so running it more than once, or for a code that never added space, is harmless.
class PremiumDowngradeJob < ApplicationJob
  queue_as :low_priority

  FREE_PLAN_IDS = [nil, 1].freeze
  REFERRAL_BONUS_KB = 100_000

  def perform(*args)
    user_id = args.shift

    user = User.find_by(id: user_id)
    return if user.nil?

    # Still has a code running: check again when the last one ends.
    last_promotion_end = user.promotions.active.maximum(:expires_at)
    if last_promotion_end
      self.class.set(wait_until: last_promotion_end + 1.minute).perform_later(user.id)
      return
    end

    # Premium bought in the app (Google Play) still running: check again when it ends.
    store_end = user.store_subscriptions.active.to_a.map(&:ends_at)
    unless store_end.empty?
      self.class.set(wait_until: store_end.compact.max + 1.minute).perform_later(user.id) if store_end.all?
      return
    end

    # Subscribers and free-for-life accounts keep the space their plan gives.
    return unless FREE_PLAN_IDS.include?(user.selected_billing_plan_id)

    free_allowance = self.class.free_allowance_kb_for(user)
    user.update!(upload_bandwidth_kb: free_allowance) if user.upload_bandwidth_kb > free_allowance
  end

  # The free plan's space plus referral bonuses, minus what's already uploaded,
  # the same way SubscriptionService.recalculate_bandwidth_for counts it.
  def self.free_allowance_kb_for(user)
    User.new.upload_bandwidth_kb \
      + user.referrals.count * REFERRAL_BONUS_KB \
      - user.image_uploads.sum(:src_file_size) / 1000
  end
end
