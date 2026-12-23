module NotebookMcp
  # Suggestions for prompt arguments (completion/complete): as the user types a universe, character,
  # location or page name, offer matching names from what this connection can see.
  module Completions
    MAX = 20

    module_function

    def complete(params, credential)
      argument = params[:argument] || {}
      prefix   = argument[:value].to_s.downcase
      values   = case argument[:name].to_s
                 when 'universe'  then names(Universe, credential, prefix)
                 when 'character' then names(Character, credential, prefix)
                 when 'location'  then names(Location, credential, prefix)
                 when 'page'      then %w[Character Location Item].flat_map { |type| names(type.constantize, credential, prefix) }.uniq.first(MAX)
                 when 'type'      then Rails.application.config.content_types[:all].map(&:name).select { |n| n.downcase.start_with?(prefix) }
                 else []
                 end
      { completion: { values: values, hasMore: false } }
    end

    def names(klass, credential, prefix)
      scope = ApiPagePresenter.readable_scope(klass, credential)
      scope = scope.where('LOWER(name) LIKE ?', "#{ActiveRecord::Base.sanitize_sql_like(prefix)}%") if prefix.present?
      scope.order(updated_at: :desc).limit(MAX).pluck(:name).compact.uniq
    end
  end
end
