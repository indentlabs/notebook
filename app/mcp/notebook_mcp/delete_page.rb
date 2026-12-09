module NotebookMcp
  class DeletePage < BaseTool
    tool_name 'delete_page'
    title 'Delete page'
    description "Delete one of the user's pages. It goes to their recently-deleted list and can be recovered " \
                "from the website for a limited time. Only do this when the user explicitly asks."
    input_schema(
      properties: { type: { type: 'string' }, id: { type: 'integer' } },
      required: %w[type id]
    )
    annotations(read_only_hint: false, destructive_hint: true, idempotent_hint: true, open_world_hint: false, title: 'Delete page')

    def self.run(user, type:, id:)
      page = readable_page!(user, type, id)
      raise UserError, "Only the owner of #{page.name} can delete it." unless user.can_delete?(page)

      page.destroy
      { deleted: true, type: page.class.name, id: page.id, name: page.name }
    end
  end
end
