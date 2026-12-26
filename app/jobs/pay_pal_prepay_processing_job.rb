class PayPalPrepayProcessingJob < ApplicationJob
  queue_as :paypal

  # How often, and for how long, to re-check a payment PayPal reports as
  # pending. eChecks usually clear within a week.
  PENDING_CAPTURE_RECHECK = 12.hours
  PENDING_CAPTURE_WINDOW  = 30.days

  def perform(*args)
    invoice_id = args.shift
    invoice = PaypalInvoice.find_by(paypal_id: invoice_id)

    info = PaypalService.order_info(invoice_id)
    if info[:status] == 'CREATED'
      # If we're still in a CREATED state, requeue once after 8 hours, just in case
      # Paypal's webhook didn't hit our servers.
      if DateTime.current < invoice.created_at + 12.hours
        PayPalPrepayProcessingJob
          .set(wait: 8.hours)
          .perform_later(invoice.paypal_id)
      end

    elsif info[:status] == 'APPROVED'
      # Once a user has approved a payment, we need to capture that payment.
      # Move the invoice to APPROVED in one statement so only one request or
      # job captures it, even if several run at once.
      if invoice.claim_status!('APPROVED', from_not: %w[APPROVED COMPLETED])
        invoice.capture_funds!
      end

    elsif info[:status] == 'COMPLETED'
      # Once a payment has been captured, generate the code for use!
      # The row lock makes concurrent runs wait, and the status check inside it
      # means only the first one generates a code.
      completed_now = false
      invoice.with_lock do
        next if invoice.status == 'COMPLETED' || invoice.page_unlock_promo_code_id.present?

        unless info[:captured_cents].to_i >= invoice.amount_cents.to_i
          if info[:capture_pending] && DateTime.current < invoice.created_at + PENDING_CAPTURE_WINDOW
            # The payment hasn't cleared yet. Check again later; the code is
            # generated once PayPal marks the capture completed.
            PayPalPrepayProcessingJob
              .set(wait: PENDING_CAPTURE_RECHECK)
              .perform_later(invoice.paypal_id)
            next
          end

          invoice.update!(status: 'CAPTURE_AMOUNT_MISMATCH')
          SlackService.post('#subscriptions',
            "Prepaid Paypal invoice #{invoice.id} needs a look: captured #{info[:captured_cents].to_i} cents, expected #{invoice.amount_cents}"
          )
          next
        end

        invoice.update!(status: 'COMPLETED')
        invoice.generate_promo_code!
        completed_now = true
      end

      if completed_now
        # Add the extra Premium space
        SubscriptionService.add_first_premium_bonuses(invoice.user, 'premium', paid_invoice: invoice)
        PremiumDowngradeJob.set(wait: (invoice.months).months).perform_later(invoice.user_id)
      end

    else
      # Something unexpected happened! Wow!
      invoice.update(status: info[:status])
      raise info.inspect
    
    end

  end
end
