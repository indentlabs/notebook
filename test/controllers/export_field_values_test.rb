require 'test_helper'
require 'csv'

# Exports read each field's stored value. A field's internal name is only ever
# looked up as one of the page's own columns, never run as a method.
class ExportFieldValuesTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @user     = users(:one)
    @universe = Universe.create!(user: @user, name: 'Exported Universe')
    @category = AttributeCategory.create!(user: @user, name: 'export_probe', label: 'Export Probe', entity_type: 'character')
    @page     = Character.create!(user: @user, universe: @universe, name: 'Exported Character')
    AttributeField.create!(user: @user, attribute_category: @category, label: 'Name', name: 'name-1734000000', field_type: 'name')
    sign_in @user
  end

  def add_field(label, name, field_type: 'text_area')
    AttributeField.create!(user: @user, attribute_category: @category, label: label, name: name, field_type: field_type)
  end

  def exported_row
    get notebook_csv_path(model: 'characters', format: :csv)
    assert_response :success

    rows = CSV.parse(response.body, headers: true)
    assert_equal Character.where(user: @user).count, rows.size, "one row per page, with no blank extra row"

    matching = rows.select { |row| row['Name'] == 'Exported Character' }
    assert_equal 1, matching.size
    matching.first
  end

  test "a field named after a method doesn't run it" do
    add_field 'Object id', 'object_id'
    add_field 'Destroy', 'destroy'
    add_field 'Touch', 'touch'
    updated_at = @page.reload.updated_at

    row = exported_row

    assert Character.exists?(@page.id), "the page should not have been destroyed"
    assert_equal updated_at, @page.reload.updated_at
    assert_nil row['Object id']
    assert_nil row['Destroy']
  end

  test "a field named after a method exports its stored value" do
    field = add_field 'Object id', 'object_id'
    Attribute.create!(user: @user, attribute_field: field, entity: @page, value: 'typed by the writer')

    assert_equal 'typed by the writer', exported_row['Object id']
  end

  test "fields export their stored values" do
    field = add_field 'Motto', 'motto-1734000000'
    Attribute.create!(user: @user, attribute_field: field, entity: @page, value: 'Onward')

    assert_equal 'Onward', exported_row['Motto']
  end

  test "a stored value wins over an old column of the same name" do
    @page.update_columns(role: 'Old column role')
    field = add_field 'Role', 'role'
    Attribute.create!(user: @user, attribute_field: field, entity: @page, value: 'Current role')

    assert_equal 'Current role', exported_row['Role']
  end

  test "old built-in fields without a stored value still export their column" do
    @page.update_columns(role: 'Legacy role')
    add_field 'Role', 'role'

    assert_equal 'Legacy role', exported_row['Role']
  end

  test "old-style links export the linked pages' names" do
    race = Race.create!(user: @user, universe: @universe, name: 'Elves')
    @page.races << race
    add_field 'Races', 'races', field_type: 'link'

    assert_equal 'Elves', exported_row['Races']
  end

  test "universe fields export the universe's name" do
    field = add_field 'Universe', 'universe-1734000000', field_type: 'universe'
    Attribute.create!(user: @user, attribute_field: field, entity: @page, value: @universe.id.to_s)

    assert_equal 'Exported Universe', exported_row['Universe']
  end

  test "universe fields don't reveal the name of someone else's universe" do
    theirs = Universe.create!(user: users(:two), name: 'Someone Else Universe')
    field  = add_field 'Universe', 'universe-1734000000', field_type: 'universe'
    Attribute.create!(user: @user, attribute_field: field, entity: @page, value: theirs.id.to_s)

    assert_equal theirs.id.to_s, exported_row['Universe']
  end

  test "the XML and YAML exports use stored values without running field names" do
    add_field 'Destroy', 'destroy'
    field = add_field 'Object id', 'object_id'
    Attribute.create!(user: @user, attribute_field: field, entity: @page, value: 'stored text')

    get notebook_xml_path
    assert_response :success
    assert_includes response.body, 'stored text'

    get notebook_yml_path
    assert_response :success
    assert_includes response.body, 'stored text'

    assert Character.exists?(@page.id)
  end

  test "new fields get their internal name from the label" do
    post attribute_fields_path, params: { entity_type: 'character', attribute_field: {
      attribute_category_id: @category.id, label: 'Probe', name: 'object_id', field_type: 'text_area'
    } }, as: :json

    field = AttributeField.find_by!(attribute_category: @category, label: 'Probe')
    assert_not_equal 'object_id', field.name
    assert field.name.start_with?('probe')
  end

  test "a field can't be renamed internally" do
    field = add_field 'Motto', 'motto-1734000000'

    patch attribute_field_path(field), params: { attribute_field: { name: 'exit!', label: 'Motto' } }, as: :json

    assert_equal 'motto-1734000000', field.reload.name
  end
end
