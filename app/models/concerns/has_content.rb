require 'active_support/concern'

module HasContent
  extend ActiveSupport::Concern

  included do
    Rails.application.config.content_types[:all].each do |content_type|
      content_type_sym = content_type.name.downcase.pluralize.to_sym # :characters

      #has_many :characters, :locations, etc
      has_many content_type_sym, dependent: :destroy
    end
    has_many :timelines

    has_many :attribute_fields
    has_many :attribute_categories
    has_many :attribute_values, class_name: 'Attribute', dependent: :destroy

    # Alternative approach to #content for benchmarking in prod
    def content_with_multiple_queries(
      content_types: Rails.application.config.content_type_names[:all],
      page_scoping:  { user_id: self.id },
      universe_id:   nil
    )
      @content_by_page_type = {}
      content_types.each do |content_type|
        type_specific_fields = ContentPage.polymorphic_content_fields
        type_specific_fields.push 'universe_id' unless content_type == 'Universe'

        pages_of_this_type = content_type.constantize
                                         .where(page_scoping)
                                         .select(type_specific_fields)

        if content_type != 'Universe' && universe_id.present?
          pages_of_this_type = pages_of_this_type.where(universe_id: universe_id)
        end

        @content_by_page_type[content_type] = []
        pages_of_this_type.each do |page_data|
          @content_by_page_type[content_type].push ContentPage.new(page_data.attributes)
        end
      end

      @content_by_page_type
    end

    # {
    #   characters: [...],
    #   locations:  [...]
    # }
    def content(
      content_types: Rails.application.config.content_type_names[:all],
      page_scoping:  { user_id: self.id },
      universe_id:   nil
    )
      # return content_with_multiple_queries(content_types: content_types, page_scoping: page_scoping, universe_id: universe_id)

      return {} if content_types.empty?
      # TODO: we should return early if we already have @content_by_page_type!!!

      polymorphic_content_fields = ContentPage.polymorphic_content_fields
      where_conditions = page_scoping.map { |key, value| "#{key} = #{value}" }.join(' AND ') + ' AND deleted_at IS NULL AND archived_at IS NULL'

      sql = content_types.uniq.map do |page_type|
        if page_type != 'Universe'
          # Even though we're selecting universe_id here, it's still absent from all of the result rows. No idea why.
          # Removing Universe from `content_types` and adding universe_id to the content_fields works, so maybe it's something to
          # do with UNIONing the NULL column?
          # clause = "SELECT #{polymorphic_content_fields.join(',')},universe_id FROM #{page_type.downcase.pluralize} WHERE #{where_conditions}"
          clause = "SELECT #{polymorphic_content_fields.join(',')} FROM #{page_type.downcase.pluralize} WHERE #{where_conditions}"
        else
          # clause = "SELECT #{polymorphic_content_fields.join(',')},id          FROM #{page_type.downcase.pluralize} WHERE #{where_conditions}"
          clause = "SELECT #{polymorphic_content_fields.join(',')} FROM #{page_type.downcase.pluralize} WHERE #{where_conditions}"
        end

        if universe_id.present? && page_type != 'Universe'
          clause += " AND universe_id = #{universe_id}"
        end
        clause
      end.compact.join(' UNION ALL ') + ' ORDER BY page_type, id'

      # TODO: improve this query -- it uses a tooon of memory
      result = ActiveRecord::Base.connection.execute(sql)
      @content_by_page_type ||= result.to_a.each_with_object({}) do |object, hash|
        object.keys.each do |key|
          object.except!(key) if key.is_a?(Integer)
        end

        # instantiate skips per-attribute setter dispatch, which ContentPage.new spends
        # ~35us/row on. favorite/cached_word_count are attr_accessors, so set them too.
        # Columns the union doesn't select read as nil (as with .new) instead of raising MissingAttributeError.
        ContentPage.column_names.each { |column| object[column] = nil unless object.key?(column) }
        page = ContentPage.instantiate(object)
        page.favorite = object['favorite']
        page.cached_word_count = object['cached_word_count']
        hash[object['page_type']] ||= []
        hash[object['page_type']] << page
      end
    end

    # { 'Character' => 12, 'Location' => 3, ... } in one query, without loading pages.
    def content_counts(content_types: Rails.application.config.content_type_names[:all], universe_id: nil)
      return {} if content_types.empty?

      sql = content_types.uniq.map do |page_type|
        clause = "SELECT #{ActiveRecord::Base.connection.quote(page_type)} AS page_type, COUNT(*) AS n " \
                 "FROM #{page_type.downcase.pluralize} WHERE user_id = #{id.to_i} AND deleted_at IS NULL AND archived_at IS NULL"
        clause += " AND universe_id = #{universe_id.to_i}" if universe_id.present? && page_type != 'Universe'
        clause
      end.join(' UNION ALL ')

      ActiveRecord::Base.connection.select_rows(sql).to_h { |type, n| [type, n.to_i] }
    end

    # [..., ...]
    def content_list(
      content_types: Rails.application.config.content_types[:all].map(&:name),
      page_scoping:  { user_id: self.id }
    )

      # todo we can't select for universe_id here which kind of sucks, so we need to research 1) the repercussions, 2) what to do instead
      polymorphic_content_fields = ContentPage.polymorphic_content_fields
      where_conditions = page_scoping.map { |key, value| "#{key} = #{value}" }.join(' AND ') + ' AND deleted_at IS NULL AND archived_at IS NULL'

      sql = content_types.uniq.map do |page_type|
        "SELECT #{polymorphic_content_fields.join(',')} FROM #{page_type.downcase.pluralize} WHERE #{where_conditions}"
      end.join(' UNION ALL ')

      # TODO: improve this query -- it uses a tooon of memory
      @user_content_list ||= ActiveRecord::Base.connection.execute(sql)
    end

    # {
    #   characters: [...],
    #   locations:  [...]
    # }
    def content_in_universe universe_id
      @user_content_in_universe ||= content_list(page_scoping: { user_id: self.id, universe_id: universe_id }).group_by(&:page_type)
    end

    # 5
    def content_count
      @user_content_count ||= content_list.count
    end

    # {
    #  characters: [...],
    #  locations:  [...],
    # }
    def public_content
      @user_public_content ||= begin
        content_value = {}

        Rails.application.config.content_types[:all].each do |type|
          relation = type.name.downcase.pluralize.to_sym # :characters
          pages = send(relation).is_public
          # Eager load universe and images for content types that belong to a universe (not Universe itself)
          if type.name != 'Universe'
            pages = pages.includes(:universe, :image_uploads)
          else
            pages = pages.includes(:image_uploads)
          end
          content_value[relation] = pages
        end

        content_value
      end
    end

    # 8
    def public_content_count
      @user_content_count ||= begin
        Rails.application.config.content_types[:all].map do |type|
          relation = type.name.downcase.pluralize.to_sym # :characters
          send(relation).is_public.count
        end.sum
      end
    end

    # [..., ..., ...]
    def recent_content_list(limit: 10)
      @user_recent_content_list ||= content_list
        .sort_by { |page| page['updated_at'] }
        .reverse
        .first(limit)
        .map { |page_data| ContentPage.new(page_data) }
    end
    
    # Optimized method for getting recent public content
    def recent_public_content_list(limit: 10)
      @user_recent_public_content_list ||= begin
        recent_content = []
        
        Rails.application.config.content_types[:all].each do |content_type|
          relation = content_type.name.downcase.pluralize.to_sym
          recent = send(relation)
                   .is_public
                   .order(updated_at: :desc)
                   .limit(limit)
          
          recent_content.concat(recent.to_a)
        end
        
        recent_content.sort_by(&:updated_at).reverse.first(limit)
      end
    end
  end
end
