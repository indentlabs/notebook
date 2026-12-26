# Someone (referree) who signed up through someone else's (referrer's) referral link.
#
# A referral earns its referrer upload space once, when it's credited: as soon as the new account
# has confirmed its email address, or paid for Premium. `credited_at` is when that happened. Every
# calculation of an account's upload allowance counts User#referral_bonus_kb.
class Referral < ApplicationRecord
  BONUS_KB = 100_000 # 100 MB for each credited referral...
  MAX_REWARDED = 100 # ...up to 10 GB

  belongs_to :referrer, class_name: User.name
  belongs_to :referree, class_name: User.name, foreign_key: 'referred_id'

  scope :credited, -> { where.not(credited_at: nil) }

  # The upload space that this many credited referrals earn
  def self.bonus_kb_for(credited_count)
    [credited_count, MAX_REWARDED].min * BONUS_KB
  end

  # Records that a new account came from the owner of this referral code. Returns nil for a code
  # that doesn't belong to anyone, or an account that already has a referrer.
  def self.record(new_user, code)
    referral_code = ReferralCode.for_signup(code)
    return if referral_code.nil? || referral_code.user_id == new_user.id
    return if exists?(referred_id: new_user.id)

    referral = create!(
      referrer:           referral_code.user,
      referree:           new_user,
      associated_code_id: referral_code.id
    )
    referral.credit! if new_user.confirmed?
    referral
  rescue ActiveRecord::RecordNotUnique
    nil
  end

  # Gives the referrer their upload space. Only the first call for a referral does anything.
  def credit!
    transaction do
      # Locking the referrer keeps two referrals credited at once from both taking the last
      # rewarded place
      owner   = User.lock.find_by(id: referrer_id)
      claimed = owner && self.class.where(id: id, credited_at: nil).update_all(credited_at: Time.current) == 1

      if claimed && owner.referrals.credited.count <= MAX_REWARDED
        User.where(id: owner.id).update_all(['upload_bandwidth_kb = COALESCE(upload_bandwidth_kb, 0) + ?', BONUS_KB])
      end
    end

    reload
  end
end
