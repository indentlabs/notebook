# Creates content pages and saves their field values, with the same side effects as editing
# a page on the site: the cached name and universe, tags, page references for links and
# mentions, and content-type activation. Used by the content editor's field autosaves, the
# JSON API and the MCP server, so all three write pages the same way.
class PageWriter
  class Error < StandardError; end
  class Forbidden < Error; end
  class InvalidField < Error; end

  attr_reader :page, :user, :scope

  def self.content_class(type_name)
    name = type_name.to_s.singularize.camelize
    Rails.application.config.content_types_by_name[name]
  end

  # Creates a page owned by `user`. `fields` is a hash of field label (or id) => value.
  # `scope` (a UniverseScope) limits which universes an API client may put pages in or link to.
  # `uuid` is the id a device minted when it created the page offline (see Syncable).
  def self.create!(content_class:, user:, name: nil, universe_id: nil, fields: {}, scope: UniverseScope.everything, uuid: nil)
    # A new universe is always allowed; the caller adds it to a limited connection's universes
    # (ApiCredential#grant_universe!).
    if content_class != Universe && !scope.covers?(universe_id.presence)
      raise Forbidden, universe_id.present? ? "This connection can't use universe #{universe_id}." :
                                              "This connection can only create pages inside its universes. Pass a universe_id."
    end

    unless user.can_create?(content_class) ||
           PermissionService.user_has_active_promotion_for_this_content_type(user: user, content_type: content_class.name)
      raise Forbidden, "Creating #{content_class.name.downcase.pluralize} requires an active Premium subscription."
    end

    page = content_class.new(user: user)
    page.uuid = uuid if uuid.present?
    page.name = name.presence || "Untitled #{content_class.name.downcase}"
    page.universe_id = universe_id.presence if page.respond_to?(:universe_id=) && universe_id.present?

    page.transaction do
      page.save!
      user.user_content_type_activators.find_or_create_by(content_type: content_class.name)

      writer = new(page, user: user, scope: scope)
      fields_to_write = fields.to_h.dup
      fields_to_write[writer.name_field.id] = page.name if writer.name_field && name.present?
      fields_to_write[writer.universe_field.id] = page.universe_id if writer.universe_field && page.try(:universe_id)
      writer.write!(fields_to_write) if fields_to_write.any?
    end

    page.reload
  end

  def initialize(page, user:, scope: UniverseScope.everything)
    @page  = page
    @user  = user
    @scope = scope
  end

  # Visible fields on this page's template, which belongs to the page's owner.
  def fields
    @fields ||= begin
      categories = page.class.attribute_categories(page.user).to_a
      AttributeField.where(attribute_category_id: categories.map(&:id), hidden: [false, nil])
                    .includes(:attribute_category)
                    .order(:position, :id)
                    .to_a
    end
  end

  def name_field
    fields.detect { |field| field.field_type == 'name' }
  end

  def universe_field
    fields.detect { |field| field.field_type == 'universe' }
  end

  # A field by id, or by label (case-insensitive, ignoring surrounding spaces).
  def find_field(key)
    return key if key.is_a?(AttributeField) && fields.include?(key)

    key_string = key.to_s.strip
    fields.detect { |field| field.id.to_s == key_string } ||
      fields.detect { |field| field.label.to_s.strip.casecmp?(key_string) } ||
      raise(InvalidField, "#{page.class.name} has no field called \"#{key}\". Fields: #{fields.map(&:label).join(', ')}")
  end

  # Saves several fields at once from a hash of label (or id) => value. Checks every field
  # name before saving any.
  def write!(values)
    resolved = values.to_h.map { |key, value| [find_field(key), value] }
    page.transaction do
      resolved.each { |field, value| write_field!(field, value) }
    end
    resolved.map(&:first)
  end

  # Saves one field's value and runs its side effects. Returns the saved Attribute.
  # `value_uuid` is used if this creates the value's row (an offline device's id for it).
  def write_field!(field, value, value_uuid: nil)
    field = find_field(field)
    raise Forbidden, "You don't have permission to edit that." unless page.updatable_by?(user)

    @value_uuid = value_uuid
    case field.field_type
    when 'name'     then write_name!(field, value)
    when 'universe' then write_universe!(field, value)
    when 'tags'     then write_tags!(field, value)
    when 'link'     then write_links!(field, value)
    else                 write_text!(field, value)
    end
  ensure
    @value_uuid = nil
  end

  # Finds or creates the Attribute for `field` on this page and saves `value` to it.
  # Concurrent autosaves on a field with no value yet can both miss the existing-row lookup and try to
  # create it. The loser fails either the uniqueness validation or, if both passed validation at once,
  # the unique index on live attributes; either way we retry once and update the winner's row.
  def save_value!(field, value, value_uuid: @value_uuid)
    retried = false
    begin
      attribute_value = field.attribute_values.find_or_initialize_by(
        entity_type: page.class.name, entity_id: page.id, attribute_field_id: field.id
      )
      attribute_value.user_id ||= user.id
      attribute_value.uuid = value_uuid if attribute_value.new_record? && value_uuid.present?
      attribute_value.value = value
      attribute_value.save!
      attribute_value
    rescue ActiveRecord::RecordInvalid => e
      raise if retried || !attribute_value.new_record? || !e.record.errors.of_kind?(:attribute_field_id, :taken)
      retried = true
      retry
    rescue ActiveRecord::RecordNotUnique
      raise if retried || !attribute_value.new_record?
      retried = true
      retry
    end
  end

  private

  def write_name!(field, value)
    attribute_value = save_value!(field, value.to_s)
    page.update(name: value.to_s)
    attribute_value
  end

  def write_text!(field, value)
    attribute_value = save_value!(field, value.to_s)

    begin
      UpdateTextAttributeReferencesJob.perform_later(attribute_value.id)
    rescue RedisClient::CannotConnectError, Redis::CannotConnectError => e
      Rails.logger.error "[Mentions] Redis unavailable - mention jobs not enqueued for Attribute##{attribute_value.id}: #{e.message}"
    end

    attribute_value
  end

  def write_tags!(field, value)
    tags = value.is_a?(Array) ? value.map(&:to_s).join(PageTag::SUBMISSION_DELIMITER) : value.to_s
    attribute_value = save_value!(field, tags)
    page.update_tags(tags) if page.respond_to?(:update_tags)
    attribute_value
  end

  # Only the owner can move a page, and only into a universe they own or contribute to.
  def write_universe!(field, value)
    new_universe_id = value.to_i
    new_universe_id = nil if new_universe_id.zero?

    unless page.user_id == user.id && page.try(:can_move_to_universe?, new_universe_id)
      raise Forbidden, "Only the page's owner can move it, and only into one of their universes."
    end
    raise Forbidden, "This connection can't move pages there." unless scope.covers?(new_universe_id)

    attribute_value = save_value!(field, new_universe_id)
    page.update!(universe_id: attribute_value.value)
    attribute_value
  end

  # `value` is a list of page codes like "Character-12". Unknown or unreadable pages are rejected.
  def write_links!(field, value)
    codes = Array(value).map(&:to_s).map(&:strip).reject(&:blank?).uniq
    codes.each do |code|
      page_type, page_id = code.split('-', 2)
      linked_class = self.class.content_class(page_type) || ([Timeline, Document].detect { |k| k.name == page_type })
      linked_page  = linked_class&.find_by(id: page_id.to_i)
      raise InvalidField, "Can't link to #{code}: no such page you can see." unless linked_page&.readable_by?(user) && scope.covers_record?(linked_page)
    end

    attribute_value = save_value!(field, codes.to_json)
    update_link_references!(field, codes)
    attribute_value
  end

  def update_link_references!(field, codes)
    valid_reference_ids = []

    existing_references = page.outgoing_page_references
      .where(attribute_field_id: field.id, reference_type: 'linked')
      .index_by { |ref| "#{ref.referenced_page_type}-#{ref.referenced_page_id}" }

    codes.each do |page_code|
      page_type, page_id = page_code.split('-')

      reference = existing_references[page_code] || page.outgoing_page_references.build(
        referenced_page_type: page_type,
        referenced_page_id:   page_id,
        attribute_field_id:   field.id,
        reference_type:       'linked'
      )
      reference.cached_relation_title = field.label
      reference.save!

      valid_reference_ids << reference.id
    end

    # Delete all other references still attached to this field, but not present in this request
    page.outgoing_page_references
      .where(attribute_field_id: field.id)
      .where.not(id: valid_reference_ids)
      .delete_all
  end
end
