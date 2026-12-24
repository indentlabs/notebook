# A YAML coder for `serialize` that reads columns the way Rails 7.0 did.
#
# Rails 7.1 YAML-loads every stored value and raises unless it comes back as
# the declared class. Rails 7.0 only YAML-loaded strings starting with "---"
# and handed anything else back untouched. Some of our serialized columns
# hold values the 7.0 rule let through: json columns whose value the database
# already decoded into an array or hash, and string columns with plain text
# in them from before they were serialized. Under the 7.1 rule, reading those
# rows would raise, so these columns keep the 7.0 rule.
#
#   serialize :page_types, coder: LegacyYamlColumn.new(Array)
class LegacyYamlColumn
  attr_reader :object_class

  def initialize(object_class = Object)
    @object_class = object_class
  end

  def dump(object)
    return if object.nil?

    assert_valid_value(object, action: 'dump')
    YAML.dump(object)
  end

  def load(yaml)
    return object_class.new if object_class != Object && yaml.nil?
    return yaml unless yaml.is_a?(String) && yaml.start_with?('---')

    object = yaml_load(yaml)
    assert_valid_value(object, action: 'load')
    object || (object_class.new if object_class != Object)
  end

  private

  def assert_valid_value(object, action:)
    return if object.nil? || object.is_a?(object_class)

    raise ActiveRecord::SerializationTypeMismatch,
          "can't #{action} `#{object_class}`: was supposed to be a #{object_class}, but was a #{object.class}. -- #{object.inspect}"
  end

  def yaml_load(yaml)
    if ActiveRecord.use_yaml_unsafe_load
      YAML.unsafe_load(yaml)
    else
      YAML.safe_load(yaml, permitted_classes: ActiveRecord.yaml_column_permitted_classes, aliases: true)
    end
  end
end
