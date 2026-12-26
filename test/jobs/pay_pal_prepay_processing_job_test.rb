require 'test_helper'
require 'minitest/mock'
require 'ostruct'

class PayPalPrepayProcessingJobTest < ActiveJob::TestCase
  setup do
    @invoice = paypal_invoices(:one)
    @invoice.update_columns(user_id: users(:one).id, paypal_id: 'ORDER-1', status: 'APPROVED', amount_cents: 900, months: 1)
  end

  # Counts the one-time Premium bonuses instead of applying them.
  def counting_bonuses(&block)
    @bonuses = 0
    SubscriptionService.stub(:add_first_premium_bonuses, ->(*) { @bonuses += 1 }, &block)
  end

  def completed_info(captured_cents: 900)
    { order_id: 'ORDER-1', status: 'COMPLETED', captured_cents: captured_cents }
  end

  # Runs the job once per given copy of the invoice, each loaded before any
  # run changed it, the way concurrent requests see it.
  def run_with_stale_copies(copies, info)
    lookups = copies.dup
    PaypalInvoice.stub(:find_by, ->(*) { lookups.shift || PaypalInvoice.find(@invoice.id) }) do
      PaypalService.stub(:order_info, info) do
        copies.size.times { PayPalPrepayProcessingJob.perform_now('ORDER-1') }
      end
    end
  end

  test "concurrent completions of one payment generate a single code" do
    counting_bonuses do
      copies = Array.new(3) { PaypalInvoice.find(@invoice.id) }

      assert_difference -> { PageUnlockPromoCode.count }, 1 do
        run_with_stale_copies(copies, completed_info)
      end

      @invoice.reload
      assert_equal 'COMPLETED', @invoice.status
      assert @invoice.page_unlock_promo_code.present?
      assert_equal 1, @bonuses
      assert_enqueued_jobs 1, only: PremiumDowngradeJob
    end
  end

  test "a capture for less than the invoice amount generates no code" do
    counting_bonuses do
      assert_no_difference -> { PageUnlockPromoCode.count } do
        run_with_stale_copies([PaypalInvoice.find(@invoice.id)], completed_info(captured_cents: 100))
      end

      assert_equal 'CAPTURE_AMOUNT_MISMATCH', @invoice.reload.status
      assert_nil @invoice.page_unlock_promo_code
      assert_equal 0, @bonuses
    end
  end

  test "concurrent approvals capture the payment once" do
    counting_bonuses do
      @invoice.update_columns(status: 'CREATED')
      copies = Array.new(2) { PaypalInvoice.find(@invoice.id) }

      captures = 0
      capture = ->(*) { captures += 1 }
      # The first lookup of each run sees APPROVED; the capture's follow-up run sees COMPLETED.
      infos = [{ status: 'APPROVED' }, completed_info, { status: 'APPROVED' }]
      # The second run gets a copy loaded before the first run changed anything.
      lookups = [copies[0], nil, copies[1]]

      PaypalInvoice.stub(:find_by, ->(*) { lookups.shift || PaypalInvoice.find(@invoice.id) }) do
        PaypalService.stub(:order_info, ->(*) { infos.shift }) do
          PaypalService.stub(:capture_invoice_funds, capture) do
            # First run claims, captures and completes; second run finds it already claimed.
            PayPalPrepayProcessingJob.perform_now('ORDER-1')
            PayPalPrepayProcessingJob.perform_now('ORDER-1')
          end
        end
      end

      assert_equal 1, captures
      assert_equal 1, @bonuses
      assert_equal 1, PageUnlockPromoCode.where(id: @invoice.reload.page_unlock_promo_code_id).count
    end
  end

  test "captured_cents sums completed captures in the order's currency" do
    capture = ->(status, currency, value) {
      OpenStruct.new(status: status, amount: OpenStruct.new(currency_code: currency, value: value))
    }
    order = OpenStruct.new(purchase_units: [
      OpenStruct.new(payments: OpenStruct.new(captures: [
        capture.call('COMPLETED', 'USD', '84.00'),
        capture.call('DECLINED',  'USD', '84.00'),
        capture.call('COMPLETED', 'EUR', '84.00'),
      ]))
    ])

    assert_equal 8400, PaypalService.captured_cents(order, currency: 'USD')
    assert_equal 0, PaypalService.captured_cents(OpenStruct.new(purchase_units: [OpenStruct.new]), currency: 'USD')
  end
end
