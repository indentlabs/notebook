require 'test_helper'

# HasAttributes.attribute_categories runs on every page show, edit and list view,
# so once a user's template exists it should only read it back.
class AttributeCategoriesTemplateTest < ActiveSupport::TestCase
  def setup
    @user = User.first
  end

  test 'the first call creates the default template from the YAML file' do
    Character.attribute_categories(@user)

    yaml = YAML.load_file(Rails.root.join('config', 'attributes', 'character.yml'))
    persisted = AttributeCategory.where(user: @user, entity_type: 'character').pluck(:name)
    assert_equal yaml.keys.map(&:to_s).sort, persisted.sort
    assert AttributeField.where(user: @user, attribute_category_id: AttributeCategory.where(user: @user, entity_type: 'character')).exists?
  end

  test 'later calls read the template without writing or reloading the user' do
    first = Character.attribute_categories(@user).map { |c| [c.name, c.attribute_fields.map(&:id).sort] }

    statements = []
    counter = ->(*, payload) { statements << payload[:sql] unless payload[:name] == 'SCHEMA' || payload[:cached] }
    second = nil
    ActiveSupport::Notifications.subscribed(counter, 'sql.active_record') do
      second = Character.attribute_categories(@user).map { |c| [c.name, c.attribute_fields.map(&:id).sort] }
    end

    assert_equal first, second
    assert_empty statements.grep(/\A\s*(INSERT|UPDATE|DELETE|BEGIN|COMMIT|SAVEPOINT)/i), statements.join("\n")
    assert_empty statements.grep(/FROM "users"/), statements.join("\n")
    assert_operator statements.size, :<=, 3, statements.join("\n")
  end

  test 'a template without a user is built in memory with its fields attached' do
    categories = Character.attribute_categories(nil)

    assert categories.any?
    assert categories.none?(&:persisted?)
    assert categories.any? { |c| c.attribute_fields.any? }
  end
end
