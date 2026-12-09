module NotebookMcp
  class ListUniverses < BaseTool
    tool_name 'list_universes'
    title 'List universes'
    description "The user's universes and the ones they contribute to. Most pages and documents belong to a universe."
    input_schema(properties: {})
    annotations(**READ_ONLY)

    def self.run(credential)
      user = credential.user
      universes = ApiPagePresenter.readable_scope(Universe, credential).order(updated_at: :desc).limit(200)
      {
        universes: universes.map { |universe|
          ApiPagePresenter.summary(universe).merge(owned: universe.user_id == user.id)
        }
      }
    end
  end
end
