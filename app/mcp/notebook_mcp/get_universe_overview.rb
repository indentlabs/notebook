module NotebookMcp
  class GetUniverseOverview < BaseTool
    MAX_PER_TYPE = 200

    tool_name 'get_universe_overview'
    title 'Get universe overview'
    description "Everything in one universe at a glance: every page grouped by type (id, name, short description), " \
                "plus its documents and timelines. Use this to load a world's context before answering questions about it."
    input_schema(
      properties: { universe_id: { type: 'integer', description: 'The universe id, from list_universes.' } },
      required: ['universe_id']
    )
    annotations(**READ_ONLY)

    def self.run(credential, universe_id:)
      user = credential.user
      universe = readable_universe!(credential, universe_id)
      record!(credential, :get_universe_overview, universe)

      pages = Rails.application.config.content_types[:all_non_universe].each_with_object({}) do |klass, grouped|
        found = klass.where(universe_id: universe.id).order(:name).limit(MAX_PER_TYPE).to_a
        found.select! { |page| page.readable_by?(user) } unless universe.user_id == user.id
        next if found.empty?

        grouped[klass.name] = found.map { |page|
          { id: page.id, name: page.name, description: page.try(:description).to_s.truncate(200).presence }.compact
        }
      end

      documents = Document.where(universe_id: universe.id).order(updated_at: :desc).limit(MAX_PER_TYPE).select { |d| d.readable_by?(user) }
      timelines = Timeline.where(universe_id: universe.id).order(:name).limit(MAX_PER_TYPE).select { |t| t.readable_by?(user) }

      {
        universe:  ApiPagePresenter.summary(universe).merge(owned: universe.user_id == user.id),
        pages:     pages,
        documents: documents.map { |d| ApiPagePresenter.document_summary(d).except(:universe) },
        timelines: timelines.map { |t| { id: t.id, name: t.name } }
      }
    end
  end
end
