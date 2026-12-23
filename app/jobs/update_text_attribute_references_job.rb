class UpdateTextAttributeReferencesJob < ApplicationJob
  queue_as :mentions

  def perform(attribute_id)
    # Serialize competing jobs and edits on the live value.
    Attribute.transaction do
      attribute = Attribute.lock.find_by(id: attribute_id)
      field = attribute&.attribute_field
      next unless field && field.field_type != 'link' && attribute.entity

      references = attribute.entity.outgoing_page_references
        .where(attribute_field_id: field.id, reference_type: 'mentioned')

      valid_ids = ContentFormatterService.tokens_to_replace(attribute.value.to_s).uniq.map do |token|
        reference = references.find_or_initialize_by(
          referenced_page_type: token[:content_type],
          referenced_page_id: token[:content_id]
        )
        reference.cached_relation_title = field.label
        reference.save!
        reference.id
      end

      # An empty set means the last mention was removed.
      references.where.not(id: valid_ids).delete_all
    end
  end
end
