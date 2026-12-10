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
end
