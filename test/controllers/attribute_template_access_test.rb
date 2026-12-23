require 'test_helper'

# Categories and fields make up a person's template, so only they can change them.
class AttributeTemplateAccessTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @victim   = users(:one)
    @attacker = users(:two)
    @category = AttributeCategory.create!(user: @victim, name: 'overview', label: 'Overview', entity_type: 'character')
    @field    = AttributeField.create!(user: @victim, attribute_category: @category, label: 'Description', name: 'description', field_type: 'text_area')
    sign_in @attacker
  end

  test "nobody can take over a field by creating a matching one" do
    post attribute_fields_path, params: { attribute_field: {
      user_id: @victim.id, attribute_category_id: @category.id, label: 'Description', name: 'description', field_type: 'text_area'
    }, entity_type: 'character' }, as: :json

    assert_equal @victim.id, @field.reload.user_id
  end

  test "nobody can add a field to someone else's category" do
    assert_no_difference ['AttributeCategory.count', 'AttributeField.count'] do
      post attribute_fields_path, params: { attribute_field: {
        attribute_category_id: @category.id, label: 'Planted', name: 'planted', field_type: 'text_area'
      }, entity_type: 'character' }, as: :json
    end

    assert_response :unprocessable_entity
    assert_equal [@field.id], @category.attribute_fields.pluck(:id)
  end

  test "missing and stale category IDs never create categories or retag a matching label" do
    mine = @attacker.attribute_categories.create!(label: 'Overview', entity_type: 'location')
    stale = @attacker.attribute_categories.create!(label: 'Old', entity_type: 'character')
    stale.destroy!

    assert_no_difference ['AttributeCategory.count', 'AttributeField.count'] do
      [{}, { attribute_category_id: '' }, { attribute_category_id: stale.id }].each do |attributes|
        post attribute_fields_path, params: { attribute_field: attributes.merge(label: 'Overview', field_type: 'text_area') }, as: :json

        assert_response :unprocessable_entity
        assert_equal false, response.parsed_body['success']
        assert_equal 'location', mine.reload.entity_type
      end
    end
  end

  test "legacy categories without a valid type reject field writes before saving" do
    sign_in @victim
    [nil, '', 'User'].each do |type|
      @category.update_column(:entity_type, type)
      assert_no_difference 'AttributeField.count' do
        post attribute_fields_path, params: { entity_type: 'character', attribute_field: {
          attribute_category_id: @category.id, label: 'New', field_type: 'text_area'
        } }, as: :json
        assert_response :unprocessable_entity
      end
      patch attribute_field_path(@field), params: { attribute_field: { label: 'Changed' } }, as: :json
      assert_response :unprocessable_entity
      assert_equal 'Description', @field.reload.label
      assert_equal [type], [@category.reload.entity_type]
    end
  end

  test "categories need a supported type and edits cannot erase it" do
    assert_no_difference 'AttributeCategory.count' do
      [nil, '', 'User'].each do |type|
        post attribute_categories_path, params: { attribute_category: { label: 'New', entity_type: type } }, as: :json
        assert_response :unprocessable_entity
      end
    end

    assert_not @category.update(entity_type: nil)
    assert_not @attacker.attribute_categories.build(label: 'New').valid?
    sign_in @victim
    patch attribute_category_path(@category), params: { attribute_category: { label: 'Updated', entity_type: '' } }, as: :json
    assert_response :success
    assert_equal 'character', @category.reload.entity_type
    assert_equal 'Updated', @category.label
  end

  test "a missing type cannot match an existing category by label alone" do
    sign_in @victim
    post attribute_categories_path, params: { attribute_category: { label: @category.label } }, as: :json
    assert_response :unprocessable_entity
  end

  test "a field cannot be moved into a malformed category" do
    sign_in @victim
    broken = @victim.attribute_categories.create!(label: 'Old', entity_type: 'character')
    broken.update_column(:entity_type, nil)
    patch sort_fields_internal_path, params: { content_id: @field.id, attribute_category_id: broken.id, intended_position: 0 }, as: :json
    assert_response :unprocessable_entity
    assert_equal @category.id, @field.reload.attribute_category_id
  end

  test "a newly created category accepts links and returns rendered HTML" do
    post attribute_categories_path, params: { attribute_category: { label: 'New', entity_type: 'location' } }, as: :json
    assert_response :success
    category_id = response.parsed_body.fetch('category').fetch('id')
    post attribute_fields_path, params: { attribute_field: {
      attribute_category_id: category_id, label: 'Residents', field_type: 'link',
      field_options: { linkable_types: ['', 'Character'] }
    } }, as: :json

    assert_response :success
    assert_includes response.parsed_body.fetch('html'), 'Residents'
    field = @attacker.attribute_fields.find_by!(attribute_category_id: category_id, label: 'Residents')
    assert_equal ['Character'], field.field_options['linkable_types']
  end

  test "people can still add fields to their own categories" do
    mine = AttributeCategory.create!(user: @attacker, name: 'mine', label: 'Mine', entity_type: 'character')

    post attribute_fields_path, params: { attribute_field: {
      attribute_category_id: mine.id, label: 'New', name: 'new', field_type: 'text_area'
    } }, as: :json

    assert AttributeField.exists?(attribute_category: mine, label: 'New', user: @attacker)
  end

  test "nobody can push their field into someone else's template" do
    mine  = AttributeCategory.create!(user: @attacker, name: 'mine', label: 'Mine', entity_type: 'character')
    field = AttributeField.create!(user: @attacker, attribute_category: mine, label: 'Mine', name: 'mine', field_type: 'text_area')

    patch attribute_field_path(field), params: { attribute_field: { user_id: @victim.id, attribute_category_id: @category.id } }, as: :json

    field.reload
    assert_equal @attacker.id, field.user_id
    assert_equal mine.id, field.attribute_category_id
  end

  test "nobody can push their category into someone else's template" do
    mine = AttributeCategory.create!(user: @attacker, name: 'mine', label: 'Mine', entity_type: 'character')

    patch attribute_category_path(mine), params: { attribute_category: { user_id: @victim.id } }, as: :json

    assert_equal @attacker.id, mine.reload.user_id
  end
end
