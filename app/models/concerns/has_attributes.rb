require 'active_support/concern'

module HasAttributes
  extend ActiveSupport::Concern

  # Parsed config/attributes/*.yml templates, by content name (see default_template_from_yaml)
  DEFAULT_TEMPLATES = Concurrent::Map.new

  included do
    attr_accessor :custom_attribute_values
    after_save :update_custom_attributes

    def self.create_default_attribute_categories(user)
      # Don't create any attribute categories for AttributeCategories or AttributeFields that share the ContentController
      return [] if ['attribute_category', 'attribute_field'].include?(content_name)

      # Use the new TemplateInitializationService for consistency
      template_service = TemplateInitializationService.new(user, content_name)
      
      # Only create template if it doesn't already exist (for new users)
      if template_service.template_exists?
        # Return existing categories
        user.attribute_categories.where(entity_type: content_name).order(:position)
      else
        # Create new default template
        template_service.initialize_default_template!
      end
    end

    # The default categories and fields from config/attributes/<type>.yml. The files
    # only change with a deploy, so they're parsed once per process instead of on
    # every page view (outside development, where they're re-read so edits show up).
    def self.default_template_from_yaml
      path = Rails.root.join('config', 'attributes', "#{content_name}.yml")
      return YAML.load_file(path) if Rails.env.development?

      HasAttributes::DEFAULT_TEMPLATES[content_name] ||= YAML.load_file(path).freeze
    end

    def self.attribute_categories(user, show_hidden: false)
      # TODO: this is a code smell; we should probably either be whitelisting or fixing whatever is calling
      #       this with the wrong models
      return [] if ['attribute_category', 'attribute_field'].include?(content_name)

      # A local, not a class-level ivar: the class is shared by every thread in the
      # process, so another request could swap in its user's categories before this
      # one returned. (It was reassigned on every call, so it never cached anything.)
      categories_for_this_content = begin
        # Always include  the flatfile categories (but create AR versions if they don't exist).
        # Only this type's: the user's categories for every other type aren't used here.
        categories_list  = AttributeCategory.with_deleted.where(user: user, entity_type: content_name).to_a
        full_fields_list = AttributeField.with_deleted.where(user: user, attribute_category_id: categories_list.map(&:id))
        categories = default_template_from_yaml.map do |category_name, details|
          category = categories_list.detect do |persisted_category|
            persisted_category.entity_type == self.content_name &&
            persisted_category.name        == category_name.to_s
          end
          if category.nil?
            category = AttributeCategory.new(
              entity_type: self.content_name,
              name:        category_name.to_s,
              user:        user
            )
          end

          # Default new categories to some sane defaults
          unless category.persisted?
            category.icon  = details[:icon]
            category.label = details[:label]
          end

          category.save! if user && category.new_record?
          fields_list = full_fields_list.select do |field|
            field.attribute_category_id == category.id
          end
          template_fields = details[:attributes].map do |field|
            af_field = fields_list.detect do |persisted_field|
              persisted_field.old_column_source == field[:name] &&
              persisted_field.field_type        == field[:field_type].presence || "text_area"
            end
            if af_field.nil?
              af_field = category.attribute_fields.new(
                old_column_source: field[:name],
                user:              user,
                field_type:        field[:field_type].presence || "text_area"
              )
            end
            if af_field.label.nil?
              af_field.label = field[:label]
            end
            if user && af_field.new_record?
              af_field.save!
            end
            af_field
          end if details.key?(:attributes)

          # Fields built above with attribute_fields.new are already on the association.
          # Appending to a saved category would also save every field again, which runs
          # an empty transaction (and a user lookup) per category on every page view;
          # only an unsaved category needs its fields attached this way.
          category.attribute_fields << template_fields if template_fields && category.new_record?

          if show_hidden
            category
          else
            !!category.hidden ? nil : category
          end
        end.compact

        # Every category above was looked up or built for `user`, so this asks the same
        # question as categories.first.user without loading the user again.
        if categories.any? && user.present?
          acceptable_hidden_values = show_hidden ? [true, false, nil] : [false, nil]
          user
            .attribute_categories
              .where(entity_type: self.content_name, hidden: acceptable_hidden_values)
              .eager_load(:attribute_fields)
              .order('attribute_categories.position, attribute_categories.created_at, attribute_categories.id')

            # We need to do something like this, but... not this.
            #.eager_load(attribute_fields: :attribute_values)
            #.eager_load(:attribute_fields)
        else
          categories
        end
      end

      categories_for_this_content
    end

    # Replacement method for the above that doesn't make create calls, for use after everyone is migrated
    # def self.attribute_categories(user, show_hidden: false)
    #   return [] if ['attribute_category', 'attribute_field'].include?(content_name)

    #   # This doesn't work the way I think it does
    #   #return @cached_attribute_categories_for_this_content if @cached_attribute_categories_for_this_content

    #   # Always include  the flatfile categories (but create AR versions if they don't exist)
    #   categories = YAML.load_file(Rails.root.join('config', 'attributes', "#{content_name}.yml")).map do |category_name, details|
    #     category = ::AttributeCategory.with_deleted.find_by(
    #       entity_type: self.content_name,
    #       name:        category_name.to_s,
    #       user:        user
    #     )

    #     # category.attribute_fields << details[:attributes].map do |field|
    #     #   category.attribute_fields.with_deleted.find_by(
    #     #     user:              user,
    #     #     old_column_source: field[:name],
    #     #     field_type:        field[:field_type].presence || "text_area"
    #     #   )
    #     # end if details.key?(:attributes)

    #     if show_hidden
    #       category
    #     else
    #       !!category.hidden ? nil : category
    #     end
    #   end.compact

    #   # Cache the result in case we call this function multiple times this request
    #   @cached_attribute_categories_for_this_content = begin
    #     if categories.first&.user&.present?
    #       acceptable_hidden_values = show_hidden ? [true, false, nil] : [false, nil]
    #       categories
    #         .first
    #         .user
    #         .attribute_categories
    #           .where(entity_type: self.content_name, hidden: acceptable_hidden_values)
    #           .eager_load(attribute_fields: :attribute_values)
    #           .order('attribute_categories.position, attribute_categories.created_at, attribute_categories.id')

    #         # We need to do something like this, but... not this.
    #         #.eager_load(attribute_fields: :attribute_values) # .eager_load(:attribute_fields)
    #     else
    #       categories
    #     end
    #   end

    #   @cached_attribute_categories_for_this_content
    # end

    def update_custom_attributes
      (self.custom_attribute_values || []).each do |attribute|
        field = AttributeField.includes(:attribute_category).find_by(  # THIS GETS CALLED A TON
          name: attribute[:name],
          user: self.user,
          attribute_categories: { entity_type: self.class.name.downcase }
        )
        #todo why is this commented out? is it needed?
        #next if field.nil?
        raise "unknown field for attribute: #{attribute.inspect}" if field.nil?

        d = field.attribute_values.find_or_initialize_by(  # THIS ALSO GETS CALLED A TON
          attribute_field_id: field.id,
          entity_type: self.class.name,
          entity_id: self.id,
          user: self.user
        )
        if d.value != attribute[:value] || d.new_record?
          d.value = attribute[:value]
          d.save!
        end
      end
    end

    # The overview field label that #description reads, used for batch preloading
    def self.description_attribute_label
      'Description'
    end

    # Preloads overview field values for a collection of records in a constant
    # number of queries, so per-record #overview_field_value calls (e.g. via
    # #description) don't each run their own category/field/value lookups.
    def self.preload_overview_field_values(records, label = description_attribute_label)
      records = Array(records)
      return records if records.empty? || label.nil?

      records.group_by(&:user_id).each do |user_id, user_records|
        category_ids = AttributeCategory.where(
          user_id:     user_id,
          entity_type: name.downcase
        ).pluck(:id)

        field = AttributeField.find_by(
          user_id:               user_id,
          attribute_category_id: category_ids,
          label:                 label,
          hidden:                [nil, false]
        )

        if field.nil?
          user_records.each { |record| record.cache_overview_field_value(label, nil) }
          next
        end

        values = field.attribute_values
                      .where(entity_id: user_records.map(&:id))
                      .order('created_at desc')
                      .to_a

        user_records.each do |record|
          value = values.detect { |v| v.entity_id == record.id }&.value.presence ||
                  (record.respond_to?(label.downcase) ? record.read_attribute(label.downcase) : nil)
          record.cache_overview_field_value(label, value)
        end
      end

      records
    end

    def cache_overview_field_value(label, value)
      @overview_field_value_cache ||= {}
      @overview_field_value_cache[label] = value
    end

    # All of these helpers are spooky and rife for N+1s
    def name_field
      category_ids = AttributeCategory.where(
        user_id: user_id,
        entity_type: self.class.name.downcase
      ).pluck(:id)

      # Todo these two queries should be able to be joined into one
      AttributeField.find_by(
        user_id: user_id,
        attribute_category_id: category_ids,
        field_type: 'name'
      )
    end

    def universe_field
      category_ids = AttributeCategory.where(
        user_id: user_id,
        entity_type: self.class.name.downcase
      ).pluck(:id)

      # Todo these two queries should be able to be joined into one
      AttributeField.find_by(
        user_id: user_id,
        attribute_category_id: category_ids,
        field_type: 'universe'
      )
    end

    def overview_field(label)
      category_ids = AttributeCategory.where(
        user_id: user_id,
        entity_type: self.class.name.downcase
      ).pluck(:id)

      # Todo these two queries should be able to be joined into one
      AttributeField.find_by(
        user_id: user_id,
        attribute_category_id: category_ids,
        label: label,
        hidden: [nil, false]
      )
    end

    def name_field_value
      @name_field_lookup_cache ||= {}
      cache_key = "#{self.class.name}-#{self.id.to_s}"

      if @name_field_lookup_cache.key?(cache_key)
        return @name_field_lookup_cache[cache_key]
      end

      name_field_cache = name_field
      if name_field_cache.nil?
        @name_field_lookup_cache[cache_key] = self.name
        return self.name
      end

      field_value = name_field_cache.attribute_values.detect { |v| v.entity_id == self.id }&.value.presence || self.name.presence || "Untitled #{self.class.name}"
      @name_field_lookup_cache[cache_key] = field_value

      field_value
    end

    def set_name_field_value(field_value)
      field = name_field
      value = field.attribute_values.find_or_create_by(
        user_id:     self.user_id,
        entity_type: self.class.name,
        entity_id:   self.id,
      )

      value.update(value: field_value)
    end

    def universe_field_value
      universe_field_cache = universe_field
      return nil unless self.respond_to?(:universe_id)
      return self.universe_id if universe_field_cache.nil?

      universe_id = universe_field_cache.attribute_values.detect do |v|
        v.entity_id == self.id
      end&.value.presence || self.universe_id.presence || nil

      if universe_id
        Universe.find_by(id: universe_id.to_i)
      else
        nil
      end
    end

    def overview_field_value(label)
      @overview_field_value_cache ||= {}
      return @overview_field_value_cache[label] if @overview_field_value_cache.key?(label)

      field_cache = overview_field(label)
      return @overview_field_value_cache[label] = nil if field_cache.nil?

      @overview_field_value_cache[label] = field_cache
        .attribute_values
        .order('created_at desc')
        .detect { |v| v.entity_id == self.id }&.value.presence || (self.respond_to?(label.downcase) ? self.read_attribute(label.downcase) : nil)
    end

    def get_field_value(category, field, fallback=nil)
      category = AttributeCategory.find_by(
        label:       category,
        entity_type: self.class.name.downcase,
        user_id:     self.user_id,
        hidden:      [nil, false]
      )
      return fallback if category.nil?

      field = AttributeField.find_by(
        label:                 field,
        attribute_category_id: category.id,
        user_id:               self.user_id,
        hidden:                [nil, false]
      )
      return fallback if field.nil?

      answer = Attribute.find_by(
        attribute_field_id: field.id,
        entity_type:        self.class.name,
        entity_id:          self.id,
        user_id:            self.user_id
      )
      return fallback if answer.nil?

      answer.value
    end

    def self.field_type_for(category, field)
      if field[:label] == 'Name' && category.name == 'overview'
        "name"
      elsif field[:label] == 'Universe' && category.name == 'overview'
        "universe"
      else
        "textarea"
      end
    end
  end
end
