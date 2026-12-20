# Redeeming a Premium code (PageUnlockPromoCode) for a user, from the billing
# page or the mobile app. Returns a Result: ok, or an error code with the
# message to show.
class PremiumCodeService < Service
  Result = Struct.new(:error, :message, :code, keyword_init: true) do
    def ok?
      error.nil?
    end
  end

  MESSAGES = {
    invalid:          "This isn't a valid promo code.",
    used_up:          'This promo code has expired!',
    already_redeemed: "You've already activated this promo code!",
    not_activated:    "This promo code couldn't be activated. It may have just been used up."
  }.freeze

  def self.redeem(user, code_text)
    code = PageUnlockPromoCode.find_by(code: code_text.to_s.strip)

    return failure(:invalid)          if code.nil?
    return failure(:used_up)          if code.uses_remaining < 1
    return failure(:already_redeemed) if code.users.include?(user)

    # If it looks like a valid code and quacks like a valid code, it's probably a valid code
    return failure(:not_activated) unless code.activate!(user)

    grant_premium_bandwidth(user, code)

    user.notifications.create(
      message_html:     "<div class='yellow-text text-darken-4'>You activated a Premium Code!</div><div>Click here to turn on your Premium pages.</div>",
      icon:             'star',
      icon_color:       'text-darken-3 yellow',
      happened_at:      DateTime.current,
      passthrough_link: Rails.application.routes.url_helpers.customization_content_types_path,
      reference_code:   'premium-activation'
    )

    Result.new(code: code)
  end

  def self.failure(error)
    Result.new(error: error, message: MESSAGES.fetch(error))
  end

  # Also give the user the Premium upload bandwidth
  # TODO we should probably use SubscriptionService#recalculate_bandwidth_for() here so we can reduce
  #      code reuse
  def self.grant_premium_bandwidth(user, code)
    premium_bandwidth = 10_000_000 # skipping a lookup to BillingPlan.find(4).bonus_bandwidth_kb
    bandwidth_remaining = premium_bandwidth - user.image_uploads.sum(:src_file_size) / 1000

    # Also add referral bandwidth bonus to total (100MB per referral)
    bandwidth_remaining += user.referrals.count * 100_000

    user.update(upload_bandwidth_kb: bandwidth_remaining)

    # Take the extra space back once the code's promotions end
    promotions_end = code.promotions.where(user_id: user.id).maximum(:expires_at)
    PremiumDowngradeJob.set(wait_until: promotions_end + 1.minute).perform_later(user.id) if promotions_end
  end
end
