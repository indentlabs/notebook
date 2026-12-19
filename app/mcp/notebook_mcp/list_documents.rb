module NotebookMcp
  class ListDocuments < BaseTool
    PER_PAGE = 50

    tool_name 'list_documents'
    title 'List documents'
    description "The user's documents (manuscripts, chapters, notes), newest first, optionally within a universe or matching a title."
    input_schema(
      properties: {
        universe_id: { type: 'integer' },
        query:       { type: 'string', description: 'Only documents whose title contains this text.' },
        page:        { type: 'integer', description: 'Page of results, starting at 1. 50 per page.' }
      }
    )
    annotations(**READ_ONLY)

    def self.run(credential, universe_id: nil, query: nil, page: 1)
      user = credential.user
      scope = ApiPagePresenter.readable_documents(credential).where(archived_at: nil)
      scope = scope.where(universe_id: universe_id.to_i) if universe_id.present?
      scope = scope.where('LOWER(title) LIKE ?', "%#{ActiveRecord::Base.sanitize_sql_like(query.to_s.downcase)}%") if query.present?

      page  = [page.to_i, 1].max
      total = scope.count
      found = scope.includes(:universe).order(updated_at: :desc, id: :desc).offset((page - 1) * PER_PAGE).limit(PER_PAGE)

      { page: page, total: total, documents: found.map { |d| ApiPagePresenter.document_summary(d) } }
    end
  end
end
