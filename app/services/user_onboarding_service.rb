##
# Post-signup housekeeping shared by every account-creation path
# (email/password registration and OAuth signups alike). Pending universe
# contributor invites are deliberately not claimed here by email address: the
# invite email links to ContributorInvitesController instead.
class UserOnboardingService < Service
  # Credit the referrer when the new user signed up through a referral link
  def self.record_referral(user, code)
    return unless user.persisted? && code.present?

    referral_code = ReferralCode.where(code: code).first
    return if referral_code.nil?

    Referral.create(
      referrer_id: referral_code.user.id,
      referred_id: user.id,
      associated_code_id: referral_code.id
    )
  end
end
