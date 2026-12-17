require 'test_helper'

# What a promo code unlocks: codes for a few page types unlock just those page
# types, and only codes covering every Premium page type count as Premium.
class PromotionEntitlementTest < ActiveSupport::TestCase
  setup do
    @user = users(:one)
    @user.update_column(:selected_billing_plan_id, nil)
    @user.promotions.delete_all
    @premium_types = Rails.application.config.content_types[:premium].map(&:name)
  end

  def redeem(page_types, days_active: 7)
    code = PageUnlockPromoCode.create!(
      code: "CODE-#{SecureRandom.hex(4)}",
      page_types: page_types,
      uses_remaining: 1,
      days_active: days_active
    )
    assert code.activate!(@user)
    code
  end

  def fresh_user
    User.find(@user.id)
  end

  test "a free account without codes has no Premium" do
    refute fresh_user.on_premium_plan?
    refute fresh_user.can_create?(Creature)
    refute CollectionAuthorizer.creatable_by?(fresh_user)
  end

  test "a code for one page type unlocks only that page type" do
    code = redeem(%w[Creature])
    user = fresh_user

    refute code.grants_premium?
    assert user.can_create?(Creature)
    refute user.can_create?(Planet)
    refute user.can_create?(Timeline)
    refute user.on_premium_plan?
    refute CollectionAuthorizer.creatable_by?(user)
    assert user.can_create?(Character), 'free page types stay available'
  end

  test "a code covering every Premium page type counts as Premium" do
    code = redeem(@premium_types)
    user = fresh_user

    assert code.grants_premium?
    assert user.on_premium_plan?
    assert user.can_create?(Planet)
    assert user.can_create?(Timeline)
    assert CollectionAuthorizer.creatable_by?(user)
  end

  test "codes stop unlocking anything once they expire" do
    redeem(%w[Creature])
    redeem(@premium_types)
    @user.promotions.update_all(expires_at: 1.minute.ago)
    user = fresh_user

    refute user.on_premium_plan?
    refute user.can_create?(Creature)
    refute user.can_create?(Planet)
  end

  test "Premium plans unlock everything without codes" do
    @user.update_column(:selected_billing_plan_id, BillingPlan::PREMIUM_IDS.first)
    user = fresh_user

    assert user.on_premium_plan?
    assert user.can_create?(Creature)
    assert user.can_create?(Timeline)
  end
end
