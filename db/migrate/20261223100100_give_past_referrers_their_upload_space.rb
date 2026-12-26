# The Referrals page has always said that each signup earns 100 MB, but the space was only added
# when the new account bought Premium. This gives past referrers what they're missing.
#
# Each referrer's space is compared with what their plan and referrals should leave them, and
# raised by the difference, never by more than their referrals earned. Nobody's space goes down,
# and anyone who already has it is left alone.
class GivePastReferrersTheirUploadSpace < ActiveRecord::Migration[6.1]
  disable_ddl_transaction!

  # Plain models, so this keeps working however the app's own ones change
  class User < ActiveRecord::Base
    self.table_name = 'users'
  end

  class Referral < ActiveRecord::Base
    self.table_name = 'referrals'
  end

  class ImageUpload < ActiveRecord::Base
    self.table_name = 'image_uploads'
  end

  class Promotion < ActiveRecord::Base
    self.table_name = 'promotions'
  end

  class StoreSubscription < ActiveRecord::Base
    self.table_name = 'store_subscriptions'
  end

  BATCH_SIZE       = 500
  BONUS_KB         = 100_000
  MAX_REWARDED     = 100
  FREE_KB          = 50_000
  FREE_FOR_LIFE_KB = 250_000
  PREMIUM_KB       = 10_000_000
  PREMIUM_PLANS    = [3, 4, 5, 6].freeze

  def up
    raised = 0

    Referral.where.not(credited_at: nil).distinct.pluck(:referrer_id).compact.each_slice(BATCH_SIZE) do |ids|
      raised += raise_allowances(ids)
    end

    say "Raised the upload space of #{raised} referrers"
  end

  def down
    # Nothing to undo: this is space people had already earned.
  end

  private

  def raise_allowances(ids)
    credited = Referral.where(referrer_id: ids).where.not(credited_at: nil).group(:referrer_id).count
    used     = ImageUpload.where(user_id: ids).group(:user_id).sum(:src_file_size)
    premium  = premium_without_a_plan(ids)

    User.where(id: ids, deleted_at: nil).pluck(:id, :selected_billing_plan_id, :upload_bandwidth_kb).count do |id, plan_id, current_kb|
      bonus_kb = [credited.fetch(id, 0), MAX_REWARDED].min * BONUS_KB
      expected = plan_kb(plan_id, premium.include?(id)) + bonus_kb - used.fetch(id, 0).to_i / 1000
      missing  = [expected - current_kb.to_i, bonus_kb].min
      next false unless missing.positive?

      User.where(id: id).update_all(['upload_bandwidth_kb = COALESCE(upload_bandwidth_kb, 0) + ?', missing])
      true
    end
  end

  def plan_kb(plan_id, premium)
    return PREMIUM_KB if premium || PREMIUM_PLANS.include?(plan_id)

    plan_id == 2 ? FREE_FOR_LIFE_KB : FREE_KB
  end

  # Accounts with Premium from a code or an app store, which their billing plan doesn't show
  def premium_without_a_plan(ids)
    now = Time.current
    (Promotion.where(user_id: ids).where('expires_at > ?', now).distinct.pluck(:user_id) +
      StoreSubscription.where(user_id: ids)
        .where('expires_at IS NULL OR expires_at > :now OR grace_period_expires_at > :now', now: now)
        .distinct.pluck(:user_id)).to_set
  end
end
