class PageUnlockPromoCode < ApplicationRecord
  has_many :promotions, dependent: :destroy
  has_many :users, -> { distinct }, through: :promotions

  serialize :page_types, Array

  before_save do
    # Whitelist page types to ensure we're only saving promo codes for actual pages :)
    self.page_types = page_types & Rails.application.config.content_types[:all].map(&:name)
  end

  # Whether this code unlocks every Premium page type, and so counts as Premium
  # itself (see User#premium_via_promotions?).
  def grants_premium?
    (Rails.application.config.content_types[:premium].map(&:name) - Array(page_types)).empty?
  end

  # Redeems one use of this code for the user. Returns true if the user now has
  # the code's promotions, false if the code is used up or they already had it.
  def activate!(user)
    return false unless user.present?
    return false if promotions.where(user_id: user.id).exists?

    activated = transaction do
      # Take a use in the database, only if one is left, so concurrent
      # redemptions can't take more uses than the code has.
      claimed = self.class
        .where(id: id)
        .where('uses_remaining > 0')
        .update_all(['uses_remaining = uses_remaining - 1, updated_at = ?', Time.current])

      if claimed == 1
        expires_at = DateTime.current + days_active.days
        page_types.each do |page_type|
          promotions.create!(user: user, content_type: page_type, expires_at: expires_at)
        end
      end

      claimed == 1
    end

    reload
    activated
  rescue ActiveRecord::RecordNotUnique
    # The same user redeemed this code in a concurrent request; the transaction
    # rolled back, so this attempt took no use.
    reload
    false
  end
end
