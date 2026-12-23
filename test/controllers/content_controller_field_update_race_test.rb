require 'test_helper'
require 'minitest/mock'

class ContentControllerFieldUpdateRaceTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @user = users(:one)
    @character = characters(:one)
    @category = AttributeCategory.create!(
      user:        @user,
      name:        'overview',
      label:       'Overview',
      entity_type: 'character'
    )
    @field = AttributeField.create!(
      user:               @user,
      attribute_category: @category,
      label:              'Role',
      name:               'role',
      field_type:         'text_area'
    )

    sign_in @user
  end

  test "text_field_update updates the existing value when a concurrent request created it first" do
    # Another autosave for the same field won the race and created the row after our lookup missed it
    Attribute.create!(user: @user, attribute_field: @field, entity: @character, value: 'Old value')

    real_values = @field.attribute_values
    lookups = 0
    racing_values = Object.new
    racing_values.define_singleton_method(:find_or_initialize_by) do |attrs|
      lookups += 1
      lookups == 1 ? Attribute.new(attrs) : real_values.find_or_initialize_by(attrs)
    end
    @field.define_singleton_method(:attribute_values) { racing_values }

    # Field autosaves (and the API) save values through PageWriter#save_value!
    PageWriter.new(@character, user: @user).save_value!(@field, 'Son of Mikhail')

    assert_equal 2, lookups
    values = Attribute.where(attribute_field_id: @field.id, entity: @character)
    assert_equal 1, values.count
    assert_equal 'Son of Mikhail', values.first.value
  end

  test "text_field_update updates the existing value when the unique index rejects a concurrent insert" do
    Attribute.create!(user: @user, attribute_field: @field, entity: @character, value: 'Old value')

    # Both requests passed validation at the same moment, so only the database index catches the duplicate
    real_values = @field.attribute_values
    lookups = 0
    racing_values = Object.new
    racing_values.define_singleton_method(:find_or_initialize_by) do |attrs|
      lookups += 1
      next real_values.find_or_initialize_by(attrs) unless lookups == 1

      Attribute.new(attrs).tap { |racer| racer.define_singleton_method(:valid?) { |*| true } }
    end
    @field.define_singleton_method(:attribute_values) { racing_values }

    # Field autosaves (and the API) save values through PageWriter#save_value!
    PageWriter.new(@character, user: @user).save_value!(@field, 'Son of Mikhail')

    assert_equal 2, lookups
    values = Attribute.where(attribute_field_id: @field.id, entity: @character)
    assert_equal 1, values.count
    assert_equal 'Son of Mikhail', values.first.value
  end

  test "resetting a universe template invalidates the old description form without overwriting its replacement" do
    universe = Universe.create!(user: @user, name: 'Test universe', privacy: 'private')
    original = PageWriter.new(universe, user: @user).find_field('Description')
    reset = TemplateResetService.new(@user, 'universe').reset_template!
    assert reset[:success], reset[:error]
    replacement = PageWriter.new(universe, user: @user).find_field('Description')
    assert_not_equal original.id, replacement.id

    params = { entity: { entity_id: universe.id, entity_type: 'Universe' },
               field: { name: original.name, value: 'Draft from the old tab' } }
    patch text_field_update_path(original.id), params: params, as: :json
    assert_response :unprocessable_entity
    assert_equal 'stale_field', JSON.parse(response.body)['code']
    assert_empty replacement.attribute_values

    params[:field] = { name: replacement.name, value: 'Fresh edit' }
    patch text_field_update_path(replacement.id), params: params, as: :json
    assert_response :success
    assert_equal 'Fresh edit', replacement.attribute_values.reload.first.value
  end

  test "a deleted field's ID never falls back to a matching label" do
    stale_id = @field.id
    @field.destroy!
    @category.attribute_fields.create!(user: @user, label: stale_id.to_s, field_type: 'text_area')

    assert_no_difference 'Attribute.count' do
      patch text_field_update_path(stale_id), params: {
        entity: { entity_id: @character.id, entity_type: 'Character' },
        field: { name: @field.name, value: 'Unsaved draft' }
      }, as: :json
    end
    assert_response :unprocessable_entity
    assert_equal 'stale_field', JSON.parse(response.body)['code']
  end

  test "text_field_update creates a value when none exists" do
    patch text_field_update_path(@field.id),
          params: {
            entity: { entity_id: @character.id, entity_type: 'Character' },
            field:  { name: @field.id.to_s, value: 'Son of Mikhail' }
          },
          headers: { 'Accept' => 'application/json' }

    assert_response :success
    values = Attribute.where(attribute_field_id: @field.id, entity: @character)
    assert_equal 1, values.count
    assert_equal 'Son of Mikhail', values.first.value
  end
end
