class SerendipitousService < Service
  # How many random pages to try for an unanswered question. Each try costs about five queries.
  CANDIDATES = 12

  # The first page (of up to CANDIDATES random ones) with an unanswered text field, and that field.
  # Returns [nil, nil] when every page tried is filled in.
  def self.question_from(pages)
    pages.to_a.sample(CANDIDATES).each do |content|
      field = question_for(content)
      return [content, field] if field.present?
    end

    [nil, nil]
  end

  # The question to ask about a field ("What is Mira's eye color?"). Keys in
  # serendipitous_questions.attributes are the label lowercased with spaces as underscores
  # ("eye_color", "condition(s)", "long-term_risks"), as the page editor's placeholders look them up.
  def self.question_text(content, field)
    I18n.t(
      "serendipitous_questions.attributes.#{content.page_type.downcase}.#{field.label.downcase.gsub(/\s/, '_')}",
      name:    content.name,
      default: "What is #{content.name}'s #{field.label.downcase}?"
    )
  end

  def self.question_for(content)
    return unless content.present?

    categories_for_this_type = AttributeCategory.where(
      user:        content.user,
      entity_type: content.page_type.downcase,
      hidden:      [nil, false]
    )

    fields_for_these_categories = AttributeField.where(
      user:        content.user,
      field_type:  "text_area",
      hidden:      [nil, false],
      attribute_category_id: categories_for_this_type.pluck(:id)
    )
    #raise fields_for_these_categories.pluck(:label).inspect
  
    attribute_fields_with_values = Attribute.where(
      entity_type: content.page_type,
      entity_id:   content.id,
      attribute_field_id: fields_for_these_categories.pluck(:id)
    ).where.not(
      value:       ["", nil]
    ).pluck(:attribute_field_id)
    # raise attribute_fields_with_values.inspect
    # raise attribute_fields_with_values.inspect
  
    if fields_for_these_categories.any?
      questionable_field_ids = fields_for_these_categories.pluck(:id) - attribute_fields_with_values
      attribute_field_to_question = AttributeField.find_by(id: questionable_field_ids.sample)
    end

    attribute_field_to_question
  end
end