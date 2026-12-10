require 'test_helper'

class PageUnlockPromoCodeTest < ActiveSupport::TestCase
  setup do
    @code = page_unlock_promo_codes(:one) # one use, Creature + Flora
  end

  test "activating gives the user a promotion per page type and takes a use" do
    assert @code.activate!(users(:one))

    assert_equal 0, @code.uses_remaining
    assert_equal %w[Creature Flora], @code.promotions.where(user: users(:one)).pluck(:content_type).sort
  end

  test "a single-use code can't be activated twice from copies loaded before either activation" do
    first_copy  = PageUnlockPromoCode.find(@code.id)
    second_copy = PageUnlockPromoCode.find(@code.id)

    assert first_copy.activate!(users(:one))
    refute second_copy.activate!(users(:two))

    assert_equal 0, @code.reload.uses_remaining
    assert_equal [users(:one).id], @code.promotions.distinct.pluck(:user_id)
  end

  test "a user can't activate the same code twice" do
    @code.update!(uses_remaining: 5)

    assert @code.activate!(users(:one))
    refute @code.activate!(users(:one))

    assert_equal 4, @code.reload.uses_remaining
    assert_equal 2, @code.promotions.where(user: users(:one)).count
  end

  test "the database rejects a second promotion for the same user, code and page type" do
    @code.activate!(users(:one))

    assert_raises(ActiveRecord::RecordNotUnique) do
      Promotion.create!(user: users(:one), page_unlock_promo_code: @code,
                        content_type: 'Creature', expires_at: 1.day.from_now)
    end
  end

  test "a used-up code can't be activated" do
    @code.update!(uses_remaining: 0)

    refute @code.activate!(users(:one))
    assert_equal 0, @code.reload.uses_remaining
    assert_empty @code.promotions
  end

  test "promotions from a code last the code's days_active" do
    @code.update!(days_active: 31)
    travel_to Time.zone.local(2026, 12, 1, 12) do
      assert @code.activate!(users(:one))
    end

    @code.promotions.each do |promotion|
      assert_in_delta Time.zone.local(2027, 1, 1, 12).to_i, promotion.expires_at.to_i, 1
    end
  end

  test "two redemptions by the same user at once take only one use" do
    @code.update!(uses_remaining: 5)
    first_copy  = PageUnlockPromoCode.find(@code.id)
    second_copy = PageUnlockPromoCode.find(@code.id)

    assert first_copy.activate!(users(:one))

    # The second request checked for an earlier redemption before the first
    # one saved its promotions, so it gets as far as creating its own.
    not_redeemed_yet = Struct.new(:exists?).new(false)
    promotions = SimpleDelegator.new(second_copy.promotions)
    promotions.define_singleton_method(:where) { |*| not_redeemed_yet }
    second_copy.define_singleton_method(:promotions) { promotions }

    refute second_copy.activate!(users(:one))

    assert_equal 4, @code.reload.uses_remaining
    assert_equal %w[Creature Flora], @code.promotions.where(user: users(:one)).pluck(:content_type).sort
  end
end
