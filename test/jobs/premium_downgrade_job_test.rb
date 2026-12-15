require 'test_helper'

# Upload space returns to the free allowance once Premium from a promo code ends.
class PremiumDowngradeJobTest < ActiveJob::TestCase
  setup do
    @user = users(:one)
    @user.update_columns(selected_billing_plan_id: nil, upload_bandwidth_kb: 10_000_000)
    @user.promotions.delete_all
    @free_allowance = PremiumDowngradeJob.free_allowance_kb_for(@user)
  end

  def promotion(expires_at:)
    code = PageUnlockPromoCode.create!(code: "CODE-#{SecureRandom.hex(4)}", page_types: %w[Creature], uses_remaining: 1, days_active: 1)
    Promotion.create!(user: @user, page_unlock_promo_code: code, content_type: 'Creature', expires_at: expires_at)
  end

  test "space goes back to the free allowance when no code is running" do
    promotion(expires_at: 1.minute.ago)

    PremiumDowngradeJob.perform_now(@user.id)

    assert_equal @free_allowance, @user.reload.upload_bandwidth_kb
  end

  test "running it again changes nothing" do
    PremiumDowngradeJob.perform_now(@user.id)
    PremiumDowngradeJob.perform_now(@user.id)

    assert_equal @free_allowance, @user.reload.upload_bandwidth_kb
  end

  test "space is never raised" do
    @user.update_column(:upload_bandwidth_kb, 10)

    PremiumDowngradeJob.perform_now(@user.id)

    assert_equal 10, @user.reload.upload_bandwidth_kb
  end

  test "while a code is still running, it checks again when the code ends" do
    ends_at = 3.days.from_now.change(usec: 0)
    promotion(expires_at: ends_at)

    assert_enqueued_with(job: PremiumDowngradeJob, args: [@user.id], at: ends_at + 1.minute) do
      PremiumDowngradeJob.perform_now(@user.id)
    end
    assert_equal 10_000_000, @user.reload.upload_bandwidth_kb
  end

  test "subscribers keep their plan's space" do
    @user.update_column(:selected_billing_plan_id, 4)

    PremiumDowngradeJob.perform_now(@user.id)

    assert_equal 10_000_000, @user.reload.upload_bandwidth_kb
  end

  test "a missing user is skipped" do
    assert_nothing_raised { PremiumDowngradeJob.perform_now(0) }
  end
end
