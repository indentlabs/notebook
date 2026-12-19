module NotebookMcp
  class GetPage < BaseTool
    tool_name 'get_page'
    title 'Get page'
    description "One page with all its filled-in fields, grouped by category. Link fields list linked pages as " \
                "{ code, name }; pass a code like \"Location-12\" to get_page's type and id to follow it."
    input_schema(
      properties: {
        type:                 { type: 'string', description: 'Page type, e.g. "Character".' },
        id:                   { type: 'integer' },
        include_blank_fields: { type: 'boolean', description: 'Also list empty fields. Default false.' }
      },
      required: %w[type id]
    )
    annotations(**READ_ONLY)

    def self.run(credential, type:, id:, include_blank_fields: false)
      user = credential.user
      page = readable_page!(credential, type, id)
      record!(credential, :get_page, page)
      ApiPagePresenter.full(page, credential, include_blank_fields: include_blank_fields)
    end
  end
end
