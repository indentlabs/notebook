require 'test_helper'

# Contributors without Premium of their own can make Premium pages in a Premium
# universe they contribute to, and nowhere else.
class SharedUniversePremiumPagesTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @owner = users(:one)
    @owner.update_column(:selected_billing_plan_id, BillingPlan::PREMIUM_IDS.first)
    @owner.promotions.delete_all

    @contributor = users(:two)
    @contributor.update_column(:selected_billing_plan_id, nil)
    @contributor.promotions.delete_all

    @shared_universe = Universe.create!(user: @owner, name: 'Shared', privacy: 'private')
    Contributor.create!(universe: @shared_universe, user: @contributor)
    @own_universe = Universe.create!(user: @contributor, name: 'Mine', privacy: 'private')

    sign_in @contributor
  end

  def contributor_creatures
    Creature.where(user_id: @contributor.id)
  end

  test "the new page form puts the page in the shared Premium universe" do
    assert_difference -> { contributor_creatures.count }, 1 do
      get new_creature_path
    end

    assert_equal @shared_universe.id, contributor_creatures.last.universe_id
  end

  test "submitting a page into the shared Premium universe works" do
    assert_difference -> { contributor_creatures.where(universe_id: @shared_universe.id).count }, 1 do
      post creatures_path, params: { creature: { name: 'Shared creature', universe_id: @shared_universe.id } }
    end
  end

  test "submitting a page into the contributor's own universe is refused" do
    assert_no_difference -> { contributor_creatures.count } do
      post creatures_path, params: { creature: { name: 'Own creature', universe_id: @own_universe.id } }
    end
  end

  test "submitting a page with no universe is refused" do
    assert_no_difference -> { contributor_creatures.count } do
      post creatures_path, params: { creature: { name: 'Loose creature' } }
    end
  end

  test "a universe whose owner lost Premium no longer counts" do
    @owner.update_column(:selected_billing_plan_id, nil)

    assert_no_difference -> { contributor_creatures.count } do
      get new_creature_path
      post creatures_path, params: { creature: { name: 'Shared creature', universe_id: @shared_universe.id } }
    end
  end

  test "a page made in the shared universe can't be moved to the contributor's own universe" do
    creature = Creature.create!(user: @contributor, name: 'Shared creature', universe: @shared_universe)

    patch creature_path(creature), params: { creature: { universe_id: @own_universe.id } }
    assert_equal @shared_universe.id, creature.reload.universe_id

    patch creature_path(creature), params: { creature: { universe_id: '' } }
    assert_equal @shared_universe.id, creature.reload.universe_id
  end

  test "a page made in the shared universe can't be moved out through its universe field" do
    creature = Creature.create!(user: @contributor, name: 'Shared creature', universe: @shared_universe)
    Creature.attribute_categories(@contributor)
    universe_field = AttributeField.where(user_id: @contributor.id, field_type: 'universe').first
    skip 'no universe field in the default template' if universe_field.nil?

    patch universe_field_update_path(field_id: universe_field.id), params: {
      entity: { entity_type: 'Creature', entity_id: creature.id },
      field:  { value: @own_universe.id }
    }, as: :json

    assert_response :forbidden
    assert_equal @shared_universe.id, creature.reload.universe_id
  end

  test "Premium accounts can still put Premium pages anywhere" do
    @contributor.update_column(:selected_billing_plan_id, BillingPlan::PREMIUM_IDS.first)

    assert_difference -> { contributor_creatures.where(universe_id: @own_universe.id).count }, 1 do
      post creatures_path, params: { creature: { name: 'Own creature', universe_id: @own_universe.id } }
    end
  end

  test "free page types aren't affected" do
    assert_difference -> { Character.where(user_id: @contributor.id, universe_id: @own_universe.id).count }, 1 do
      post characters_path, params: { character: { name: 'Own character', universe_id: @own_universe.id } }
    end
  end
end
