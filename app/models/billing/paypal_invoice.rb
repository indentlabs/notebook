class PaypalInvoice < ApplicationRecord
  acts_as_paranoid

  belongs_to :user
  belongs_to :page_unlock_promo_code, optional: true

  after_create :double_check_webhooks_for_24_hours

  def double_check_webhooks_for_24_hours
    # We queue up a job to manually check this invoice's status after 5 minutes
    # just in case Paypal never sends us a webhook, or the user never get redirected
    PayPalPrepayProcessingJob
      .set(wait: 5.minutes)
      .perform_later(self.paypal_id)
  end

  def capture_funds!
    SlackService.post('#subscriptions',
      "Capturing $#{self.amount_cents / 100.0} from a prepaid Paypal subscription"
    )

    PaypalService.capture_invoice_funds(self.paypal_id)
    PayPalPrepayProcessingJob.perform_now(self.paypal_id)
  end

  # Sets the status only if no other request has moved it to one of from_not
  # first. Returns true if this call made the change.
  def claim_status!(new_status, from_not:)
    claimed = self.class
      .where(id: id)
      .where('status IS NULL OR status NOT IN (?)', from_not)
      .update_all(status: new_status, updated_at: Time.current)
    reload
    claimed == 1
  end

  def generate_promo_code!
    self.page_unlock_promo_code = PageUnlockPromoCode.create!(
      code: 'PP-' + (0...8).map { (65 + rand(26)).chr }.join + '-' + (0...8).map { (65 + rand(26)).chr }.join,
      page_types: Rails.application.config.content_types[:premium].map(&:name),
      uses_remaining: 1,
      days_active: 31 * self.months.to_i,
      internal_description: "Prepaid with PayPal",
      description: "Prepaid Premium subscription"
    )
    self.save!
  end

  def activateable?
    self.status == 'COMPLETED' &&
      page_unlock_promo_code.present? &&
      page_unlock_promo_code.uses_remaining > 0
  end
end
