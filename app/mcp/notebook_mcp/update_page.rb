module NotebookMcp
  class UpdatePage < BaseTool
    tool_name 'update_page'
    title 'Update page'
    description "Change a page's name, universe, or field values (by label). Only the fields you pass are " \
                "changed; a link or tag field is replaced by the list you send."
    input_schema(
      properties: {
        type:        { type: 'string', description: 'Page type, e.g. "Character".' },
        id:          { type: 'integer' },
        name:        { type: 'string', description: 'New name.' },
        universe_id: { type: 'integer', description: 'Move to this universe (owner only). 0 removes it from its universe.' },
        fields:      { type: 'object', description: 'Field label => new value.', additionalProperties: true }
      },
      required: %w[type id]
    )
    annotations(**WRITE, idempotent_hint: true, title: 'Update page')

    def self.run(credential, type:, id:, name: nil, universe_id: nil, fields: {})
      user = credential.user
      page = readable_page!(credential, type, id)
      raise UserError, "You can view #{page.name} but not edit it." unless page.updatable_by?(user)

      writer = PageWriter.new(page, user: user, scope: credential.universe_scope)
      values = (fields || {}).to_h.transform_keys(&:to_s)
      values[writer.name_field.id] = name if name.present? && writer.name_field
      values[writer.universe_field.id] = universe_id if !universe_id.nil? && writer.universe_field
      raise UserError, 'Nothing to change: pass name, universe_id or fields.' if values.empty?

      writer.write!(values)
      record!(credential, :update_page, page)
      ApiPagePresenter.full(page.reload, credential)
    end
  end
end
