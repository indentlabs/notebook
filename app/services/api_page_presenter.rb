# JSON shapes for pages and documents, shared by the REST API (Api::V1) and the MCP server.
module ApiPagePresenter
  module_function

  # Pages of a type the credential's user owns or can reach through a universe they contribute
  # to, narrowed to the universes the credential may use.
  def readable_scope(content_class, credential)
    user         = credential.user
    universe_ids = user.contributable_universe_ids
    own          = content_class.where(user_id: user.id)
    scope = if content_class == Universe
      own.or(content_class.where(id: universe_ids))
    else
      own.or(content_class.where(universe_id: universe_ids))
    end
    credential.apply_scope(scope)
  end

  def readable_documents(credential)
    user = credential.user
    credential.apply_scope(Document.where(user_id: user.id).or(Document.where(universe_id: user.contributable_universe_ids)))
  end

  def summary(content)
    universe = content.is_a?(Universe) ? nil : content.try(:universe)
    {
      id:          content.id,
      uuid:        content.try(:uuid),
      type:        content.class.name,
      name:        content.name,
      description: content.try(:description).presence,
      universe:    universe && { id: universe.id, name: universe.name },
      updated_at:  content.updated_at
    }.compact
  end

  # The full page, with link fields expanded to { code:, name: } so readers don't need a
  # lookup per link. Codes are what you send back when setting a link field.
  def full(content, credential, include_blank_fields: false)
    data = ApiContentSerializer.new(content, include_blank_fields: include_blank_fields).data
    data = { id: content.id, uuid: content.try(:uuid), type: content.class.name }.merge(data)

    link_fields = data[:categories].flat_map { |category| category[:fields] }.select { |field| field[:type] == 'link' }
    names = names_for(link_fields.flat_map { |field| Array(field[:value]) }, credential)
    link_fields.each do |field|
      field[:value] = Array(field[:value]).map { |code| { code: code, name: names[code] } }
    end

    data
  end

  # { "Location-4" => "Port Kessel", ... } for linked pages that still exist. Pages outside the
  # credential's universes are left unnamed.
  def names_for(codes, credential)
    codes.map(&:to_s).uniq.group_by { |code| code.split('-', 2).first }.each_with_object({}) do |(type, type_codes), names|
      klass = PageWriter.content_class(type) || ([Timeline, Document].detect { |k| k.name == type })
      next unless klass

      ids = type_codes.map { |code| code.split('-', 2).last.to_i }
      klass.where(id: ids).each do |linked|
        next unless credential.covers?(linked) && linked.readable_by?(credential.user)

        names["#{type}-#{linked.id}"] = klass == Document ? linked.title : linked.name
      end
    end
  end

  def document_summary(document)
    {
      id:         document.id,
      type:       'Document',
      title:      document.title,
      synopsis:   document.synopsis.presence,
      universe:   document.universe && { id: document.universe.id, name: document.universe.name },
      word_count: document.cached_word_count,
      updated_at: document.updated_at
    }.compact
  end

  def document_text(document)
    DocumentText.to_text(document.body)
  end
end
