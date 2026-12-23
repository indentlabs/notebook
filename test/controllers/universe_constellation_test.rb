require 'test_helper'

class UniverseConstellationTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @user = users(:one)
    @world = Universe.create!(user: @user, name: 'The islands', privacy: 'public')
    @a, @b, @archived = %w[First Second Archived].map do |name|
      Character.create!(user: @user, name: name, universe: @world, privacy: 'public')
    end
    @a.update_column(:created_at, 3.years.ago)
    @archived.update_column(:archived_at, Time.current)
    category = AttributeCategory.create!(user: @user, name: 'notes', label: 'Notes', entity_type: 'character')
    @field = AttributeField.create!(user: @user, attribute_category: category, name: 'note',
                                    label: 'Note', field_type: 'text_area', privacy: 'public')
    @note = Attribute.create!(user: @user, entity: @a, attribute_field: @field, privacy: 'public',
                              value: "Secret text [[Character-#{@b.id}]] [[Character-#{@archived.id}]]")
    UpdateTextAttributeReferencesJob.new.perform(@note.id)
  end

  def constellation
    get universe_contents_path(@world)
    assert_response :success
    JSON.parse(css_select('[data-constellation]').first['data-constellation'])
  end

  test 'visible pages can connect across years but not outside the hub' do
    graph = constellation
    assert_equal %w[First Second], graph['nodes'].map { |node| node['name'] }.sort
    assert_equal 1, graph['edges'].size
    refute_includes response.body, 'Secret text'
    @b.update_column(:universe_id, nil)
    assert_empty constellation['edges']
  end

  test 'private notes and owner-only fields do not reveal edges to visitors' do
    @note.update_column(:privacy, 'private')
    assert_empty constellation['edges']
    @note.update_column(:privacy, 'public')
    @field.update_column(:old_column_source, 'private_notes')
    assert_empty constellation['edges']
    sign_in @user
    assert_equal 1, constellation['edges'].size
  end
end
