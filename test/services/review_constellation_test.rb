require 'test_helper'

class ReviewConstellationTest < ActiveSupport::TestCase
  test 'the graph deduplicates live connections and only includes owned pages from the year' do
    user = users(:one)
    a, b, old = %w[North South Yesterday].map { |name| Character.create!(user: user, name: name) }
    old.update_column(:created_at, 1.year.ago)
    outside = Character.create!(user: users(:two), name: 'Other writer')
    category = AttributeCategory.create!(user: user, name: 'notes', label: 'Notes', entity_type: 'character')
    field = AttributeField.create!(user: user, attribute_category: category, name: 'note', label: 'Note', field_type: 'text_area')
    [a, b].each do |source|
      targets = [a, b, old, outside]
      value = targets.map { |target| "[[Character-#{target.id}]]" }.join(' ')
      attr = Attribute.create!(entity: source, user: user, attribute_field: field, value: value)
      UpdateTextAttributeReferencesJob.new.perform(attr.id)
    end
    graph = YearInReview.new(user, Date.current.year).constellation
    assert_equal %w[North South], graph.nodes.map { |node| node[:name] }.sort
    assert_equal 1, graph.edges.size
    Attribute.where(attribute_field_id: field.id).update_all(value: 'No more mentions')
    assert_empty YearInReview.new(user, Date.current.year).constellation.nodes
  end
end
