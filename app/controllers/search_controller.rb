class SearchController < ApplicationController
  before_action :authenticate_user!

  def results
    @query  = params[:q]&.strip
    @sort   = params[:sort] || 'relevance'
    @filter = params[:filter] || 'all'

    # Return early if query is empty or too short
    if @query.blank? || @query.length < 2
      @matched_attributes = Attribute.none
      @result_types = []
      @seen_result_pages = {}
      @result_pages = {}
      return
    end

    # Search both Attribute values AND entity names (for content still in old-style columns)
    
    # 1. Search Attribute values (new-style fields) with multi-word support
    @matched_attributes = Attribute
      .joins(:attribute_field)
      .where(user_id: current_user.id)
      .where.not(value: [nil, ''])
    
    # Build multi-word search conditions for attributes
    search_words = @query.split(/\s+/).reject(&:blank?)
    if search_words.length > 1
      # Multi-word search: all words must be present (AND logic)
      word_conditions = search_words.map { "LOWER(value) LIKE LOWER(?)" }.join(" AND ")
      word_values = search_words.map { |word| "%#{word}%" }
      @matched_attributes = @matched_attributes.where(word_conditions, *word_values)
    else
      # Single word search
      @matched_attributes = @matched_attributes.where("LOWER(value) LIKE LOWER(?)", "%#{@query}%")
    end

    # 2. Also search entity names (old-style name columns) with multi-word support
    # One UNION ALL query over every page table (plus documents) instead of one
    # query per type, so search doesn't get slower as page types are added.
    @matched_names = matching_page_names(search_words).map do |page_type, page_id, name, created_at, updated_at|
      # Create a virtual attribute-like object for the name match
      OpenStruct.new(
        id: "name_#{page_type}_#{page_id}",
        entity_type: page_type,
        entity_id: page_id,
        value: name,
        attribute_field: OpenStruct.new(label: 'Name', field_type: 'name'),
        created_at: created_at,
        updated_at: updated_at
      )
    end

    # Get result types for filtering (before pagination)
    @result_types = (@matched_attributes.pluck(:entity_type) + @matched_names.map(&:entity_type)).uniq

    # Apply content type filter to both attribute results and name results
    if @filter != 'all'
      @matched_attributes = @matched_attributes.where(entity_type: @filter)
      @matched_names.select! { |name_match| name_match.entity_type == @filter }
    end

    # Combine both result sets for sorting and pagination
    all_matches = @matched_attributes.to_a + @matched_names

    # Apply search refinement if provided
    if params[:refine].present?
      refine_query = params[:refine].strip
      all_matches.select! do |match|
        match.value.downcase.include?(refine_query.downcase)
      end
    end

    # Apply sorting to combined results
    case @sort
    when 'relevance'
      # Order by relevance: exact matches first, then by entity type and id
      all_matches.sort_by! do |match|
        exact_match = match.value.downcase == @query.downcase ? 0 : 1
        [exact_match, match.entity_type, match.entity_id]
      end
    when 'recent'
      all_matches.sort_by! { |match| -match.created_at.to_i }
    when 'oldest'
      all_matches.sort_by! { |match| match.created_at.to_i }
    end

    # Add pagination to prevent performance issues with large result sets
    page = [params[:page]&.to_i || 1, 1].max  # Ensure page is at least 1
    per_page = 100
    start_index = (page - 1) * per_page
    @matched_attributes = all_matches[start_index, per_page] || []

    # Load just the pages this page of results shows, not every page the user owns
    @result_pages = result_pages_for(@matched_attributes)

    # Debug: Log search info in development
    if Rails.env.development?
      Rails.logger.info "=== Search Debug ==="
      Rails.logger.info "Query: '#{@query}'"
      Rails.logger.info "Attribute matches: #{@matched_attributes.respond_to?(:count) ? @matched_attributes.count : @matched_attributes.size}"
      Rails.logger.info "Name matches: #{@matched_names.size}"
      Rails.logger.info "Total results: #{all_matches.size}"
      Rails.logger.info "Sample results: #{@matched_attributes.first(3).map { |m| "#{m.attribute_field.label}: '#{m.value}' (#{m.entity_type}##{m.entity_id})" }}"
    end

    @seen_result_pages = {}
  end

  def autocomplete
    @query = params[:q]&.strip
    
    # Return empty results for short or empty queries
    if @query.blank? || @query.length < 2
      render json: []
      return
    end

    results = []
    
    # Fast name-only search across all content types
    (Rails.application.config.content_types[:all] + [Document]).each do |content_type|
      begin
        model_class = content_type.name.constantize

        # Determine the name column (Document uses 'title', others use 'name')
        name_column = if model_class == Document
          'title' if model_class.column_names.include?('title')
        else
          'name' if model_class.column_names.include?('name')
        end

        if name_column
          # Fast query with limit to prevent slow searches
          # Select the appropriate column and use .name method for display
          select_columns = [:id, :created_at]
          select_columns << (model_class == Document ? :title : :name)

          matching_entities = model_class
            .where(user_id: current_user.id)
            .where("LOWER(#{name_column}) LIKE LOWER(?)", "%#{@query}%")
            .limit(5) # Limit per content type
            .select(*select_columns)

          matching_entities = matching_entities.to_a
          preload_cover_images(matching_entities)
          matching_entities.each do |entity|
            results << {
              id: entity.id,
              name: entity.respond_to?(:name) ? entity.name : entity.title,
              type: content_type.name,
              icon: content_type.icon,
              color: content_type.hex_color,
              url: main_app.polymorphic_path(entity),
              created_at: entity.created_at
            }
          end
        end
      rescue => e
        # Skip any content types that have issues
        Rails.logger.debug "Autocomplete: Skipping #{content_type.name}: #{e.message}"
      end
      
      # Stop if we have enough results
      break if results.size >= 15
    end
    
    # Sort by relevance: exact matches first, then by name
    results.sort_by! do |result|
      exact_match = result[:name].downcase == @query.downcase ? 0 : 1
      [exact_match, result[:name].downcase]
    end
    
    # Limit total results
    results = results.first(12)
    
    render json: results
  end

  helper_method :highlight_search_terms

  private

  def highlight_search_terms(text, query)
    return text if query.blank?
    
    words = query.split(/\s+/).reject(&:blank?)
    highlighted = text
    
    words.each do |word|
      highlighted = highlighted.gsub(
        /\b#{Regexp.escape(word)}\b/i,
        '<mark class="bg-yellow-200 px-1 py-0.5 rounded text-black font-medium">\0</mark>'
      )
    end
    
    highlighted.html_safe
  end

  def search_params
    params.permit(:q, :sort, :filter, :page, :refine)
  end

  # [[page_type, id, name, created_at, updated_at], ...] for the current user's pages
  # and documents whose name contains every search word.
  def matching_page_names(search_words)
    connection = ActiveRecord::Base.connection
    conditions = lambda do |column|
      search_words.map { |word| "LOWER(#{column}) LIKE LOWER(#{connection.quote("%#{word}%")})" }.join(' AND ')
    end

    selects = Rails.application.config.content_types[:all].map do |klass|
      "SELECT #{connection.quote(klass.name)} AS page_type, id, name, created_at, updated_at " \
        "FROM #{connection.quote_table_name(klass.table_name)} " \
        "WHERE user_id = #{current_user.id.to_i} AND deleted_at IS NULL AND #{conditions.call('name')}"
    end
    selects << "SELECT 'Document' AS page_type, id, title AS name, created_at, updated_at " \
               "FROM #{connection.quote_table_name(Document.table_name)} " \
               "WHERE user_id = #{current_user.id.to_i} AND deleted_at IS NULL AND #{conditions.call('title')}"

    connection.select_rows(selects.join(' UNION ALL ')).map do |page_type, page_id, name, created_at, updated_at|
      [page_type, page_id.to_i, name, cast_time(created_at), cast_time(updated_at)]
    end
  end

  def cast_time(value)
    ActiveRecord::Type::DateTime.new.cast(value)
  end

  # { [page_type, id] => page } for the results being shown, keeping the same rules
  # the full page list used: the user's own, unarchived pages of types they have
  # turned on (plus universes, timelines, documents and books), in the current
  # universe if one is selected.
  def result_pages_for(matches)
    cache_activated_content_types
    allowed_types = @activated_content_types + %w[Universe Timeline Document Book]
    pages = {}

    matches.group_by(&:entity_type).each do |page_type, typed_matches|
      next unless allowed_types.include?(page_type)

      klass = page_type.safe_constantize
      next unless klass && klass < ActiveRecord::Base

      relation = klass.where(id: typed_matches.map(&:entity_id).uniq, user_id: current_user.id)
      relation = relation.where(archived_at: nil) if page_type != 'Timeline' && klass.column_names.include?('archived_at')
      if @universe_scope && page_type != 'Universe' && klass.column_names.include?('universe_id')
        relation = relation.where(universe_id: @universe_scope.id)
      end
      relation = relation.includes(:universe) if klass.reflect_on_association(:universe)

      relation.each { |page| pages[[page_type, page.id]] = page }
    end

    preload_cover_images(pages.values)
    pages
  end
end
