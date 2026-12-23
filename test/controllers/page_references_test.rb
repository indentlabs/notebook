require 'test_helper'

class PageReferencesTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include ActiveJob::TestHelper

  setup do
    @owner = users(:one)
    sign_in @owner
    @target = Character.create!(user: @owner, name: 'Target')
    @source = Character.create!(user: @owner, name: 'Source')
    @code = "Character-#{@target.id}"
    category = AttributeCategory.create!(user: @owner, name: 'notes', label: 'Notes', entity_type: 'character')
    @field = AttributeField.create!(user: @owner, attribute_category: category,
      name: 'related', label: 'Related', field_type: 'link')
    @references = @source.outgoing_page_references.where(attribute_field: @field)
  end

  def assert_listed(expected)
    get "/plan/characters/#{@target.id}/references"
    assert_response :success
    assert_select 'tbody tr', text: /UniqueSourceLabel/, count: expected ? 1 : 0
  end

  test 'a missing value cannot borrow a different page type with the same id and field' do
    @references.create!(referenced_page: @target, reference_type: 'linked', cached_relation_title: 'UniqueSourceLabel')
    assert_listed(false)
    value = Attribute.create!(user: @owner, entity: @source, attribute_field: @field, value: [@code].to_json)
    assert_listed(true)
    value.update_column(:entity_type, 'Location')
    assert_listed(false)
  end

  test 'maintenance removes only missing values and preserves fieldless associations' do
    orphan = @references.create!(referenced_page: @target, reference_type: 'linked')
    legacy = PageReference.new(referencing_page: @source, referenced_page: @target)
    legacy.save!(validate: false)
    Attribute.create!(user: @owner, entity: @target, attribute_field: @field, value: 'malformed')
    recoverable = PageReference.create!(referencing_page: @target, referenced_page: @target,
      attribute_field: @field, reference_type: 'linked')

    PageReference.missing_source.in_batches.delete_all
    assert_not PageReference.exists?(orphan.id)
    assert PageReference.exists?(legacy.id)
    assert PageReference.exists?(recoverable.id)
  end

  test 'invalid or stale links are ignored and deleting the live value removes its index entry' do
    value = Attribute.create!(user: @owner, entity: @source, attribute_field: @field, value: [@code].to_json)
    @references.create!(referenced_page: @target, reference_type: 'linked', cached_relation_title: 'UniqueSourceLabel')
    [nil, '{', @code.to_json, ['Character-0'].to_json].each do |invalid|
      value.update_column(:value, invalid)
      assert_listed(false)
    end
    value.update_column(:value, [@code].to_json)
    assert_listed(true)
    value.destroy!
    assert_empty @references.reload
  end

  test 'removing the final mention hides replacement text immediately and prunes only that field' do
    @field.update!(field_type: 'text_area', label: 'UniqueSourceLabel')
    value = nil
    perform_enqueued_jobs(only: UpdateTextAttributeReferencesJob) do
      value = Attribute.create!(user: @owner, entity: @source, attribute_field: @field, value: "[[#{@code}]]")
    end
    assert_listed(true)
    other = PageReference.create!(referencing_page: @target, referenced_page: @target,
      attribute_field: @field, reference_type: 'mentioned')
    value.update!(value: 'UnrelatedReplacement')
    assert_listed(false)
    assert_not_includes response.body, 'UnrelatedReplacement'
    perform_enqueued_jobs(only: UpdateTextAttributeReferencesJob)
    assert_empty @references.reload
    assert PageReference.exists?(other.id)
  end
end
