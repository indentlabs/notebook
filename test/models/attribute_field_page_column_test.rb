require 'test_helper'

class AttributeFieldPageColumnTest < ActiveSupport::TestCase
  setup do
    @page = Character.create!(user: users(:one), name: 'Column Reader', role: 'Lead')
  end

  test "reads a page's own columns" do
    assert AttributeField.page_column?(@page, 'role')
    assert_equal 'Lead', AttributeField.page_column_value(@page, 'role')
    assert_equal 'Column Reader', AttributeField.page_column_value(@page, :name)
  end

  test "never reads anything that isn't a column" do
    %w(object_id destroy sleep exit! instance_variable_get races user).each do |name|
      assert_not AttributeField.page_column?(@page, name), "#{name} should not be readable"
      assert_nil AttributeField.page_column_value(@page, name)
    end
    assert Character.exists?(@page.id)
  end

  test "reads through a serializer only where the serializer has the same column" do
    serializer = ContentSerializer.new(@page)

    assert_equal 'Column Reader', AttributeField.page_column_value(serializer, 'name')
    assert_not AttributeField.page_column?(serializer, 'role')
    assert_not AttributeField.page_column?(serializer, 'data')
  end

  test "reads ContentPage rows" do
    row = users(:one).content(content_types: ['Character'])['Character'].detect { |p| p.id == @page.id }

    assert_equal 'Column Reader', AttributeField.page_column_value(row, 'name')
    assert_not AttributeField.page_column?(row, 'object_id')
  end
end
