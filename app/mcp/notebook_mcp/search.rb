module NotebookMcp
  class Search < BaseTool
    LIMIT = 50

    tool_name 'search'
    title 'Search'
    description 'Find pages of any type, and documents, whose name or title contains the given text.'
    input_schema(
      properties: {
        query:       { type: 'string' },
        universe_id: { type: 'integer', description: 'Only search this universe.' }
      },
      required: ['query']
    )
    annotations(**READ_ONLY)

    def self.run(credential, query:, universe_id: nil)
      user = credential.user
      raise UserError, 'Search for at least 2 characters.' if query.to_s.strip.length < 2

      pattern = "%#{ActiveRecord::Base.sanitize_sql_like(query.to_s.strip.downcase)}%"
      results = []

      Rails.application.config.content_types[:all].each do |klass|
        scope = ApiPagePresenter.readable_scope(klass, credential).where('LOWER(name) LIKE ?', pattern)
        scope = scope.where(universe_id: universe_id.to_i) if universe_id.present? && klass != Universe
        results.concat(scope.order(updated_at: :desc).limit(LIMIT).map { |page| ApiPagePresenter.summary(page) })
      end

      documents = ApiPagePresenter.readable_documents(credential).where('LOWER(title) LIKE ?', pattern)
      documents = documents.where(universe_id: universe_id.to_i) if universe_id.present?
      results.concat(documents.order(updated_at: :desc).limit(LIMIT).map { |d| ApiPagePresenter.document_summary(d) })

      { query: query, results: results.sort_by { |r| r[:updated_at] }.reverse.first(LIMIT) }
    end
  end
end
