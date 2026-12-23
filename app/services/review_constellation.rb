# Live links within the set of pages already authorized by the caller.
class ReviewConstellation
  attr_reader :nodes, :edges

  def initialize
    @pages = {}
  end

  def add_pages(type, rows)
    rows.each do |id, name, _, world_id|
      @pages[[type.name, id]] = { type: type.name, id: id, name: name.presence || 'Untitled', world: world_id }
    end
  end

  def self.for_universe(universe, pages, viewer)
    graph = new
    pages.group_by(&:class).each do |type, records|
      graph.add_pages(type, records.map { |page| [page.id, page.name, page.created_at, universe.id] })
    end
    owners = pages.to_h { |page| [[page.class.name, page.id], page.user_id] }
    graph.build(viewer, universe: universe, owners: owners)
    graph
  end

  def build(user, universe: nil, owners: {})
    @edges = Set.new
    @nodes = []
    return if !universe && @pages.size < 2

    # A mention in each direction or in multiple fields is one connection.
    @pages.keys.group_by(&:first).each do |type, keys|
      PageReference.where(referencing_page_type: type, referencing_page_id: keys.map(&:last))
                   .with_source_value.select('source_attributes.privacy AS source_privacy').preload(:attribute_field).find_each do |ref|
        from = [type, ref.referencing_page_id]
        to = [ref.referenced_page_type, ref.referenced_page_id]
        next if from == to || !@pages.key?(to) || !ref.current_source?

        if universe && (!user || owners[from] != user.id)
          next if ref.from_owner_only_field? || ref.source_privacy == 'private' || ref.attribute_field&.privacy == 'private'
        end

        @edges << [from, to].sort
      end
    end
    connected = universe ? @pages.keys : @edges.flat_map(&:itself).uniq
    worlds = if universe
               { universe.id => universe.name }
             else
               Universe.where(user_id: user.id, id: connected.map { |key| @pages[key][:world] }.compact)
                       .pluck(:id, :name).to_h
             end
    @nodes = connected.map do |key|
      page = @pages.fetch(key)
      page.merge(key: key.join('-'), world: worlds[page[:world]].presence || 'Other pages',
                 world_id: worlds.key?(page[:world]) ? page[:world] : 0)
    end
    @edges = @edges.map { |pair| pair.map { |key| key.join('-') } }
  end
end
