require 'test_helper'

# Creating pages with a promo code for a single page type.
class PromotionPageCreationTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @user = users(:one)
    @user.update_column(:selected_billing_plan_id, nil)
    @user.promotions.delete_all
    code = PageUnlockPromoCode.create!(code: 'CREATURES-ONLY', page_types: %w[Creature], uses_remaining: 1, days_active: 7)
    assert code.activate!(@user)
    sign_in @user
  end

  test "the code's page type can be created" do
    assert_difference -> { Creature.where(user_id: @user.id).count }, 1 do
      get new_creature_path
    end
    assert_redirected_to edit_creature_path(Creature.where(user_id: @user.id).last)
  end

  test "other Premium page types can't be created from the form" do
    assert_no_difference -> { Planet.where(user_id: @user.id).count } do
      get new_planet_path
    end
    assert_redirected_to subscription_path
  end

  test "other Premium page types can't be created by submitting directly" do
    assert_no_difference -> { Planet.where(user_id: @user.id).count } do
      post planets_path, params: { planet: { name: 'Not allowed' } }
    end
  end

  test "Collections stay a Premium feature" do
    refute CollectionAuthorizer.creatable_by?(@user.reload)
  end
end
