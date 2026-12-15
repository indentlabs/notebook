module AttributesHelper
  # Resolves a linked page the current user owns, for link chips and cards.
  # Returns nil for anything else, which the view lazy-loads with JS.
  #
  # Uses the full page list when this request already loaded it (editors), and
  # otherwise looks up just this page, so a show page with a few links doesn't
  # load every page the user owns.
  def resolve_link_content(klass, id)
    return nil unless user_signed_in?
    return nil unless Rails.application.config.content_type_names[:all].include?(klass)

    @resolved_link_content ||= {}
    key = [klass, id.to_i]
    return @resolved_link_content[key] if @resolved_link_content.key?(key)

    @resolved_link_content[key] = if current_user_content_loaded?
      current_user_content.fetch(klass, []).detect { |page| page.id == id.to_i }
    else
      klass.constantize.find_by(id: id.to_i, user_id: current_user.id, deleted_at: nil)
    end
  end

  #todo this might not actually be used anymore
  def attribute_category_tab(content, category)
    is_disabled = category.attribute_fields.any? do |field|
      if AttributeField.page_column?(content, field.name)
        AttributeField.page_column_value(content, field.name).present?
      else
        field.attribute_values.where(entity: content).any?
      end
    end

    link = content_tag(:a, category.label, href: "##{category.name.gsub("'", '')}_panel")
    # todo: revisit logic for is_disabled -- doesn't disable empty tabs
    content_tag(:li, link, class: "tab #{'disabled' if false}")
  end
  
  # Helper method to resolve linkable content types for link fields
  def get_linkable_content_types(linkable_types_array)
    return [] if linkable_types_array.blank?
    
    # Get all available content types
    all_content_types = Rails.application.config.content_types[:all]
    
    # Filter to only include the types that are linkable for this field
    all_content_types.select do |content_type|
      linkable_types_array.include?(content_type.name)
    end.compact
  rescue => e
    # Graceful degradation if there are any issues resolving content types
    Rails.logger.warn "Error resolving linkable content types: #{e.message}"
    []
  end
end
