class PageReference < ApplicationRecord
  belongs_to :referencing_page, polymorphic: true
  belongs_to :referenced_page, polymorphic: true
  belongs_to :attribute_field

  # Fields only the page's owner sees (see ContentSerializer)
  OWNER_ONLY_FIELD_SOURCES = %w(private_notes).freeze

  # One live value per (page type, page id, field). A left join preserves
  # fieldless associations such as timelines.
  scope :with_source_value, -> {
    joins(<<~SQL).select('page_references.*, source_attributes.value AS source_value')
      LEFT JOIN attributes source_attributes
        ON source_attributes.entity_type = page_references.referencing_page_type
       AND source_attributes.entity_id = page_references.referencing_page_id
       AND source_attributes.attribute_field_id = page_references.attribute_field_id
       AND source_attributes.deleted_at IS NULL
    SQL
  }

  # Keep fieldless associations and malformed but recoverable values out of cleanup.
  scope :missing_source, -> {
    where(reference_type: %w[linked mentioned]).where(id: with_source_value
      .where('source_attributes.id IS NULL').reselect(:id))
  }

  # Listing a reference names the page it came from, so only list ones the viewer can read.
  # References from owner-only fields are listed only to the owner of the referencing page.
  def self.visible_to(viewer)
    with_source_value.preload(:referencing_page, :attribute_field).select do |reference|
      page = reference.referencing_page
      next false unless page&.readable_by?(viewer)
      next false unless reference.current_source?
      next true unless reference.from_owner_only_field?

      viewer.present? && viewer.id.present? && page.user_id == viewer.id
    end
  end

  # The index can lag behind edits, including removal of the last mention.
  # Never show unrelated replacement text or a link that no longer exists.
  def current_source?
    case reference_type
    when 'linked'
      attribute_field&.field_type == 'link' && link_codes.include?("#{referenced_page_type}-#{referenced_page_id}")
    when 'mentioned'
      attribute_field.present? && attribute_field.field_type != 'link' &&
        source_value.to_s.include?("[[#{referenced_page_type}-#{referenced_page_id}]]")
    else
      true
    end
  end

  def link_codes
    @link_codes ||= begin
      codes = JSON.parse(source_value.to_s)
      codes.is_a?(Array) ? codes : []
    rescue JSON::ParserError
      []
    end
  end

  def self.owner_only_field?(attribute_field)
    attribute_field.present? && OWNER_ONLY_FIELD_SOURCES.include?(attribute_field.old_column_source)
  end

  def from_owner_only_field?
    self.class.owner_only_field?(attribute_field)
  end
end
