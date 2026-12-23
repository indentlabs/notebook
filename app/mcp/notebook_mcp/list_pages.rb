module NotebookMcp
  class ListPages < BaseTool
    tool_name 'list_pages'
    title 'List pages'
    description "List the user's pages of one type, newest first, optionally within a universe or matching a name."
    input_schema(
      properties: {
        type:        { type: 'string', description: 'Page type, e.g. "Character", "Location", "Creature".' },
        universe_id: { type: 'integer', description: 'Only pages in this universe.' },
        query:       { type: 'string', description: 'Only pages whose name contains this text.' },
        page:        { type: 'integer', description: 'Page of results, starting at 1. 50 per page.' }
      },
      required: ['type']
    )
    annotations(**READ_ONLY)

    PER_PAGE = 50

    def self.run(credential, type:, universe_id: nil, query: nil, page: 1)
      user = credential.user
      klass = content_class!(type)
      scope = ApiPagePresenter.readable_scope(klass, credential)
      scope = scope.where(universe_id: universe_id.to_i) if universe_id.present? && klass != Universe
      scope = scope.where('LOWER(name) LIKE ?', "%#{ActiveRecord::Base.sanitize_sql_like(query.to_s.downcase)}%") if query.present?

      page  = [page.to_i, 1].max
      total = scope.count
      found = scope.order(updated_at: :desc, id: :desc).offset((page - 1) * PER_PAGE).limit(PER_PAGE)

      { type: klass.name, page: page, total: total, pages: found.map { |p| ApiPagePresenter.summary(p) } }
    end
  end
end
