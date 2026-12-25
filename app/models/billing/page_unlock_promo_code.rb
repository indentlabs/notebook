class PageUnlockPromoCode < ApplicationRecord
  has_many :promotions, dependent: :destroy
  has_many :users, -> { distinct }, through: :promotions

  serialize :page_types, Array

  # Checks for codes an admin types in by hand (AdminController#create_promo).
  # They only run in that context, so they can never get in the way of a code
  # being made for a completed PayPal payment or a use being taken from one.
  with_options on: :admin_form do
    # Codes are also used in gift links, so keep them to characters that work in a URL.
    validates :code, length: { maximum: 100 }, uniqueness: true,
                     format: { with: /\A[A-Za-z0-9_-]+\z/, message: 'can only use letters, numbers, dashes and underscores' }
    validates :page_types, presence: { message: 'need at least one page type selected' }
    validates :uses_remaining, numericality: { only_integer: true, greater_than: 0, less_than_or_equal_to: 1_000_000 }
    validates :days_active, numericality: { only_integer: true, greater_than: 0, less_than_or_equal_to: 3650 }
    validates :internal_description, :description, length: { maximum: 255 }
  end

  # A random code that's hard to guess, without look-alike characters (0/O, 1/I/L).
  def self.generate_code
    letters = [*'A'..'Z', *'2'..'9'] - %w[I L O]
    Array.new(3) { Array.new(4) { letters.sample(random: SecureRandom) }.join }.join('-')
  end

  before_save do
    # Whitelist page types to ensure we're only saving promo codes for actual pages :)
    self.page_types = page_types & Rails.application.config.content_types[:all].map(&:name)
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
