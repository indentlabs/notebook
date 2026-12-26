require 'test_helper'

class FirstPremiumBonusesTest < ActiveSupport::TestCase
  setup do
    Referral.delete_all
    PaypalInvoice.delete_all
    Subscription.delete_all
    BillingPlan.where(stripe_plan_id: 'premium').delete_all
    BillingPlan.where(id: 4).delete_all
    BillingPlan.create!(id: 4, name: 'Premium', stripe_plan_id: 'premium', monthly_cents: 900, available: true, bonus_bandwidth_kb: 9_950_000)

    @referrer = User.create!(name: 'referrer', email: 'referrer@example.com', password: 'password')
    @buyer    = User.create!(name: 'buyer', email: 'buyer@example.com', password: 'password')
    Referral.record(@buyer, @referrer.referral_code.code)
  end

  def pay_invoice(order)
    invoice = PaypalInvoice.create!(user: @buyer, paypal_id: order, status: 'COMPLETED', months: 1, amount_cents: 900)
    SubscriptionService.add_first_premium_bonuses(@buyer.reload, 'premium', paid_invoice: invoice)
  end

  test "prepaying with PayPal more than once gives each bonus once" do
    referrer_before = @referrer.reload.upload_bandwidth_kb
    buyer_before    = @buyer.reload.upload_bandwidth_kb

    3.times { |i| pay_invoice("ORDER-#{i}") }

    assert_equal referrer_before + 100_000, @referrer.reload.upload_bandwidth_kb
    assert_equal buyer_before + 100_000, @buyer.reload.upload_bandwidth_kb
  end

  test "a referrer who was credited when the email was confirmed isn't paid again" do
    @buyer.confirm
    before = @referrer.reload.upload_bandwidth_kb

    pay_invoice('ORDER-1')
    assert_equal before, @referrer.reload.upload_bandwidth_kb
  end

  test "subscribing after a prepaid month isn't a first purchase" do
    pay_invoice('ORDER-1')
    before = @buyer.reload.upload_bandwidth_kb

    SubscriptionService.add_first_premium_bonuses(@buyer, 'premium')
    assert_equal before, @buyer.reload.upload_bandwidth_kb
  end
end
