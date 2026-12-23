class ReferralCode < ApplicationRecord
  belongs_to :user

  # The code a visitor arrived with, if it belongs to an account that still exists
  def self.for_signup(code)
    return unless code.is_a?(String) && code.present?

    referral_code = find_by(code: code)
    referral_code if referral_code&.user
  end
end
