require 'test_helper'
require 'minitest/mock'
require 'webmock/minitest'

# Runs the prepay job through the real PayPal SDK client, with PayPal's HTTP
# API stubbed by order responses shaped like PayPal's published Orders v2
# examples (test/fixtures/files/paypal), so the response parsing is covered.
class PayPalPrepayOrderResponseTest < ActiveJob::TestCase
  PAYPAL_API = PayPal::SANDBOXAPI

  setup do
    @invoice = paypal_invoices(:one)
    @invoice.update_columns(user_id: users(:one).id, paypal_id: 'ORDER-1', status: 'APPROVED',
                            amount_cents: 900, months: 1, created_at: 1.hour.ago)

    stub_request(:post, "#{PAYPAL_API}/v1/oauth2/token")
      .to_return(status: 200, headers: { 'Content-Type' => 'application/json' },
                 body: { access_token: 'test-token', token_type: 'Bearer', expires_in: 32400 }.to_json)
  end

  def stub_order(fixture, value: nil)
    body = file_fixture("paypal/#{fixture}.json").read
    body = body.gsub('"9.00"', %("#{value}")) if value
    stub_request(:get, "#{PAYPAL_API}/v2/checkout/orders/ORDER-1")
      .to_return(status: 200, headers: { 'Content-Type' => 'application/json' }, body: body)
  end

  def perform
    SubscriptionService.stub(:add_first_premium_bonuses, nil) do
      PayPalPrepayProcessingJob.perform_now('ORDER-1')
    end
  end

  test "reads the captured amount from a completed order" do
    stub_order('order_completed')

    info = PaypalService.order_info('ORDER-1')

    assert_equal 'COMPLETED', info[:status]
    assert_equal 900, info[:captured_cents]
    refute info[:capture_pending]
  end

  test "a completed order for the invoice amount generates the code" do
    stub_order('order_completed')

    assert_difference -> { PageUnlockPromoCode.count }, 1 do
      perform
    end
    assert_equal 'COMPLETED', @invoice.reload.status
  end

  test "a completed order for less than the invoice amount is held back" do
    stub_order('order_completed', value: '1.00')

    assert_no_difference -> { PageUnlockPromoCode.count } do
      perform
    end
    assert_equal 'CAPTURE_AMOUNT_MISMATCH', @invoice.reload.status
  end

  test "a pending capture is checked again later and generates the code once it clears" do
    stub_order('order_capture_pending')

    assert_no_difference -> { PageUnlockPromoCode.count } do
      perform
    end
    assert_equal 'APPROVED', @invoice.reload.status
    assert_enqueued_with(job: PayPalPrepayProcessingJob, args: ['ORDER-1'])

    stub_order('order_completed')
    assert_difference -> { PageUnlockPromoCode.count }, 1 do
      perform
    end
    assert_equal 'COMPLETED', @invoice.reload.status
  end

  test "a capture still pending after the re-check window is held back" do
    @invoice.update_columns(created_at: 31.days.ago)
    stub_order('order_capture_pending')

    assert_no_difference -> { PageUnlockPromoCode.count } do
      perform
    end
    assert_equal 'CAPTURE_AMOUNT_MISMATCH', @invoice.reload.status
  end
end
