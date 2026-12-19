module NotebookMcp
  class GetPageSchema < BaseTool
    tool_name 'get_page_schema'
    title 'Get page fields'
    description "The categories and fields this user has for a page type, with each field's type " \
                "(name, text_area, link, tags, universe). Use the labels when creating or updating pages."
    input_schema(
      properties: { type: { type: 'string', description: 'Page type, e.g. "Character".' } },
      required: ['type']
    )
    annotations(**READ_ONLY)

    def self.run(credential, type:)
      user = credential.user
      klass      = content_class!(type)
      categories = klass.attribute_categories(user).to_a
      fields     = AttributeField.where(attribute_category_id: categories.map(&:id), hidden: [false, nil])
                                 .order(:position, :id).group_by(&:attribute_category_id)
      {
        type: klass.name,
        categories: categories.map { |category|
          { label: category.label, fields: Array(fields[category.id]).map { |f| { label: f.label, type: f.field_type } } }
        }
      }
    end
  end
end
