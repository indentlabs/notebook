class PageReference < ApplicationRecord
  belongs_to :referencing_page, polymorphic: true
  belongs_to :referenced_page, polymorphic: true
  belongs_to :attribute_field

  # Fields only the page's owner sees (see ContentSerializer)
  OWNER_ONLY_FIELD_SOURCES = %w(private_notes).freeze

  # Listing a reference names the page it came from, so only list ones the viewer can read.
  # References from owner-only fields are listed only to the owner of the referencing page.
  def self.visible_to(viewer)
    preload(:referencing_page, :attribute_field).select do |reference|
      page = reference.referencing_page
      next false unless page&.readable_by?(viewer)
      next true unless reference.from_owner_only_field?

      viewer.present? && viewer.id.present? && page.user_id == viewer.id
    end
  end

  def self.owner_only_field?(attribute_field)
    attribute_field.present? && OWNER_ONLY_FIELD_SOURCES.include?(attribute_field.old_column_source)
  end

  def from_owner_only_field?
    self.class.owner_only_field?(attribute_field)
  end
end
