require 'test_helper'

# Private notes are only shown to the page's owner, so a mention inside them mustn't
# surface on the mentioned page's references view or associations tab.
class PrivateNotesReferencesTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include ActiveJob::TestHelper

  SECRET = 'SECRETPLANTEXT'
  PUBLIC = 'PUBLICNOTETEXT'

  setup do
    @owner    = users(:one)
    @stranger = users(:two)
    @page     = Character.create!(user: @owner, name: 'Public character', privacy: 'public')
    @category = AttributeCategory.create!(user: @owner, name: 'notes', label: 'Notes', entity_type: 'character')
    @private_field = AttributeField.create!(user: @owner, attribute_category: @category, label: 'Private Notes',
      name: 'private_notes', old_column_source: 'private_notes', field_type: 'text_area')
    @public_field  = AttributeField.create!(user: @owner, attribute_category: @category, label: 'Notes',
      name: 'notes', old_column_source: 'notes', field_type: 'text_area')
  end

  def mention
    "[[Character-#{@page.id}]]"
  end

  def save_field(field, value)
    sign_in @owner
    perform_enqueued_jobs(only: UpdateTextAttributeReferencesJob) do
      patch "/internal/text_field_update/#{field.id}",
        params: { entity: { entity_type: 'Character', entity_id: @page.id }, field: { value: value } },
        as: :json
    end
    assert_response :success
    sign_out @owner
  end

  # A reference indexed before private notes were skipped
  def legacy_private_reference
    Attribute.create!(user: @owner, attribute_field: @private_field, entity: @page, value: "#{SECRET} #{mention}")
    PageReference.create!(referencing_page: @page, referenced_page: @page, attribute_field: @private_field,
      reference_type: 'mentioned', cached_relation_title: 'Private Notes')
  end

  test "mentions in private notes don't create references" do
    save_field(@private_field, "#{SECRET} #{mention}")

    assert_equal 0, PageReference.where(attribute_field: @private_field).count

    sign_in @stranger
    get "/plan/characters/#{@page.id}/references"
    assert_response :success
    assert_not_includes response.body, SECRET
  end

  test "mentions in other text fields still show on the references view" do
    save_field(@public_field, "#{PUBLIC} #{mention}")

    assert_equal 1, PageReference.where(attribute_field: @public_field).count

    sign_in @stranger
    get "/plan/characters/#{@page.id}/references"
    assert_response :success
    assert_includes response.body, PUBLIC
  end

  test "existing private note references are hidden from other readers" do
    legacy_private_reference

    sign_in @stranger
    get "/plan/characters/#{@page.id}/references"
    assert_response :success
    assert_not_includes response.body, SECRET

    sign_out @stranger
    get "/plan/characters/#{@page.id}/references"
    assert_not_includes response.body, SECRET

    assert_empty PageReference.where(attribute_field: @private_field).visible_to(@stranger)
    assert_empty PageReference.where(attribute_field: @private_field).visible_to(User.new)
  end

  test "the owner can still see their own existing private note references" do
    reference = legacy_private_reference

    assert_equal [reference], PageReference.where(attribute_field: @private_field).visible_to(@owner)

    sign_in @owner
    get "/plan/characters/#{@page.id}/references"
    assert_response :success
    assert_includes response.body, SECRET
  end

  test "saving private notes clears references made before" do
    legacy_private_reference

    save_field(@private_field, "#{SECRET} #{mention} edited")

    assert_equal 0, PageReference.where(attribute_field: @private_field).count
  end

  test "the cleanup migration removes private note references only" do
    legacy_private_reference
    save_field(@public_field, "#{PUBLIC} #{mention}")

    require Rails.root.join('db/migrate/20261215090000_remove_private_notes_page_references')
    ActiveRecord::Migration.suppress_messages { RemovePrivateNotesPageReferences.new.up }

    assert_equal 0, PageReference.where(attribute_field: @private_field).count
    assert_equal 1, PageReference.where(attribute_field: @public_field).count
  end
end
