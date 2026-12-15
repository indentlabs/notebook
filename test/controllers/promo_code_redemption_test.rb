require 'test_helper'
require 'minitest/mock'

# Redeeming a promo code from the billing page, start to finish.
class PromoCodeRedemptionTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @user = users(:one)
    @code = page_unlock_promo_codes(:one) # one use, Creature + Flora, 1 day
    sign_in @user
  end

  def redeem(code)
    post redeem_path, params: { promotional_code: { promo_code: code } }
  end

  test "a valid code gives its page types, takes a use and tells the user" do
    assert_difference -> { @user.notifications.where(reference_code: 'premium-activation').count }, 1 do
      redeem @code.code
    end

    assert_redirected_to subscription_path
    assert_equal 'Promo code successfully activated!', flash[:notice]
    assert_equal 0, @code.reload.uses_remaining
    assert_equal %w[Creature Flora], @user.promotions.where(page_unlock_promo_code: @code).pluck(:content_type).sort
  end

  test "a code for a few page types leaves upload space alone" do
    assert_no_changes -> { @user.reload.upload_bandwidth_kb } do
      redeem @code.code
    end
  end

  test "a code covering all of Premium also gives Premium upload space" do
    premium_code = PageUnlockPromoCode.create!(
      code: 'ALL-PREMIUM',
      page_types: Rails.application.config.content_types[:premium].map(&:name),
      uses_remaining: 1,
      days_active: 31
    )

    redeem premium_code.code

    assert_equal 'Promo code successfully activated!', flash[:notice]
    expected_kb = 10_000_000 - @user.image_uploads.sum(:src_file_size) / 1000 + @user.referrals.count * 100_000
    assert_equal expected_kb, @user.reload.upload_bandwidth_kb
  end

  test "redeeming a Premium code queues the upload space check for when it ends" do
    premium_code = PageUnlockPromoCode.create!(
      code: 'ALL-PREMIUM-CHECK',
      page_types: Rails.application.config.content_types[:premium].map(&:name),
      uses_remaining: 1,
      days_active: 31
    )

    redeem premium_code.code

    ends_at = @user.promotions.where(page_unlock_promo_code: premium_code).maximum(:expires_at)
    assert_enqueued_with(job: PremiumDowngradeJob, args: [@user.id], at: ends_at + 1.minute)
  end

  test "a code for a few page types queues no upload space check" do
    assert_no_enqueued_jobs(only: PremiumDowngradeJob) do
      redeem @code.code
    end
  end

  test "an unknown code is refused" do
    redeem 'NOT-A-CODE'

    assert_redirected_to subscription_path
    assert_equal "This isn't a valid promo code.", flash[:alert]
    assert_empty @user.promotions
  end

  test "a used-up code is refused" do
    @code.update!(uses_remaining: 0)

    redeem @code.code

    assert_equal 'This promo code has expired!', flash[:alert]
    assert_empty @user.promotions
  end

  test "a code the user already redeemed is refused and takes no use" do
    @code.update!(uses_remaining: 3)
    redeem @code.code

    assert_no_difference -> { @user.notifications.count } do
      redeem @code.code
    end

    assert_equal "You've already activated this promo code!", flash[:alert]
    assert_equal 2, @code.reload.uses_remaining
    assert_equal 2, @user.promotions.count
  end

  test "a code used up by someone else mid-request gives nothing and says so" do
    bandwidth_before = @user.upload_bandwidth_kb
    # This request loaded the code with a use left; another redemption takes it
    # before this one activates.
    loaded = PageUnlockPromoCode.find(@code.id)
    PageUnlockPromoCode.where(id: @code.id).update_all(uses_remaining: 0)

    PageUnlockPromoCode.stub(:find_by, loaded) do
      assert_no_difference -> { @user.notifications.count } do
        redeem @code.code
      end
    end

    assert_redirected_to subscription_path
    assert_match "couldn't be activated", flash[:alert]
    assert_empty @user.promotions
    assert_equal bandwidth_before, @user.reload.upload_bandwidth_kb
  end

  test "a code bought with PayPal can be redeemed once by the buyer for the months paid" do
    invoice = paypal_invoices(:one)
    invoice.update_columns(user_id: @user.id, paypal_id: 'ORDER-PP', status: 'APPROVED', amount_cents: 2400, months: 3)
    completed = { order_id: 'ORDER-PP', status: 'COMPLETED', captured_cents: 2400 }

    PaypalService.stub(:order_info, completed) do
      SubscriptionService.stub(:add_any_referral_bonuses, nil) do
        PayPalPrepayProcessingJob.perform_now('ORDER-PP')
      end
    end
    code = invoice.reload.page_unlock_promo_code
    assert code, 'the payment should have produced a code'

    travel_to Time.current do
      redeem code.code
      premium_types = Rails.application.config.content_types[:premium].map(&:name).sort
      assert_equal premium_types, @user.promotions.where(page_unlock_promo_code: code).pluck(:content_type).sort
      @user.promotions.where(page_unlock_promo_code: code).each do |promotion|
        assert_in_delta (Time.current + 93.days).to_i, promotion.expires_at.to_i, 1
      end
    end

    sign_in users(:two)
    redeem code.code
    assert_equal 'This promo code has expired!', flash[:alert]
    assert_empty users(:two).promotions.where(page_unlock_promo_code: code)
  end
end
