module NotebookMcp
  class CreatePage < BaseTool
    tool_name 'create_page'
    title 'Create page'
    description "Create a page (character, location, ...) owned by the user, optionally in a universe and with " \
                "field values set by label. Call get_page_schema first to see the available fields."
    input_schema(
      properties: {
        type:        { type: 'string', description: 'Page type, e.g. "Character".' },
        name:        { type: 'string' },
        universe_id: { type: 'integer', description: 'Universe to put it in.' },
        fields:      {
          type: 'object',
          description: 'Field label => value. Text fields take a string, link fields a list of page codes ' \
                       'like ["Location-12"], tag fields a list of tags.',
          additionalProperties: true
        }
      },
      required: %w[type name]
    )
    annotations(**WRITE, title: 'Create page')

    def self.run(credential, type:, name:, universe_id: nil, fields: {})
      user = credential.user
      page = PageWriter.create!(
        content_class: content_class!(type),
        user:          user,
        name:          name,
        universe_id:   universe_id.presence && usable_universe_id!(credential, universe_id),
        fields:        fields || {},
        scope:         credential.universe_scope
      )
      credential.grant_universe!(page) if page.is_a?(Universe)
      record!(credential, :create_page, page)
      ApiPagePresenter.full(page, credential)
    end
  end
end
