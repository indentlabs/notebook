class ContentSerializer
  attr_accessor :id, :name, :user, :universe

  attr_accessor :categories
  attr_accessor :fields
  attr_accessor :attribute_values
  attr_accessor :page_tags
  attr_accessor :documents

  attr_accessor :raw_model
  attr_accessor :class_name, :class_color, :class_text_color, :class_icon

  attr_accessor :cached_word_count
  attr_accessor :created_at, :updated_at

  attr_accessor :data
  attr_accessor :viewing_user
  # name: 'blah,
  # categories: [
  #  {
  #   name: 'category one',
  #   fields: [{
  #     id: field.name,
  #     label: field.label,
  #     value: field.attribute_values.find_by(..)
  #   }]
  # }

  def initialize(content, viewing_user: nil)
    # Callers sometimes look up the page they're serializing (and can come back empty-handed),
    # so fail loudly here instead of raising a mystery NoMethodError on nil further down.
    raise ArgumentError, "ContentSerializer was given a nil content page" if content.nil?

    # One query per table; lets not muck with joins yet
    # self.attribute_values = Attribute.where(entity_type: content.page_type, entity_id: content.id)
    # self.fields           = AttributeField.where(id: self.attribute_values.pluck(:attribute_field_id).uniq)
    self.categories       = content.class.attribute_categories(content.user)
    # Archived (hidden) fields stay out of every page view; their answers aren't
    # touched, so restoring the field in the template editor brings them back.
    # The name field is always kept, since pages are built around having one.
    category_fields       = AttributeField.where(attribute_category_id: self.categories.map(&:id))
    self.fields           = category_fields.where(hidden: [false, nil]).or(category_fields.where(field_type: 'name'))
    self.attribute_values = Attribute.where(attribute_field_id: self.fields.map(&:id), entity_type: content.page_type, entity_id: content.id)
    self.viewing_user     = viewing_user

    # Preload associations for old link columns to avoid N+1 queries during fallback serialization
    link_fields_with_old_assoc = self.fields.select { |f| f.field_type == 'link' && f.old_column_source.present? }
    if link_fields_with_old_assoc.any?
      associations_to_preload = link_fields_with_old_assoc.map(&:old_column_source).map(&:to_sym).select do |assoc|
        content.class.reflect_on_association(assoc).present?
      end
      
      if associations_to_preload.any?
        ActiveRecord::Associations::Preloader.new(records: [content], associations: associations_to_preload.uniq).call
      end
    end

    self.id               = content.id
    self.name             = content.name
    self.user             = content.user
    self.universe         = content.is_a?(Universe) ? self : content.universe

    self.raw_model        = content

    self.class_name       = content.class.name
    self.class_color      = content.class.color
    self.class_text_color = content.class.text_color
    self.class_icon       = content.class.icon

    self.page_tags        = content.page_tags.pluck(:tag) || []
    self.documents        = content.documents || []

    self.cached_word_count = content.cached_word_count
    self.created_at = content.created_at
    self.updated_at = content.updated_at

    self.data = {
      name: content.try(:name),
      description: content.try(:description),
      universe: self.universe.nil? ? nil : {
        id:   self.universe.id,
        name: self.universe.try(:name)
      },
      categories: self.categories.map { |category|
        {
          id:     category.id,
          name:   category.name,
          label:  category.label,
          icon:   category.icon,
          hidden: !!category.hidden,
          fields: self.fields.select { |field| field.attribute_category_id == category.id }.map { |field|
            # Check if this is a private field (e.g., private_notes)
            is_private_field = field.old_column_source == 'private_notes'
            # Only the content owner can see private fields
            viewer_is_owner = self.viewing_user.present? && content.user_id == self.viewing_user.id

            # Skip private fields entirely if viewer is not the owner
            next nil if is_private_field && !viewer_is_owner

            {
              internal_id:       field.id,
              id:                field.name,
              label:             field.label,
              type:              field.field_type,
              hidden:            !!field.hidden,
              position:          field.position,
              value:             value_for(field, content),
              options:           field.field_options,
              migrated_link:     field.migrated_from_legacy,
              old_column_source: field.old_column_source,
              private:           is_private_field
            }
          }.compact.sort do |a, b|
            if a[:position] && b[:position]
              a[:position] <=> b[:position]

            else
              # TODO why do we still have this?
              a_value = case a[:type]
                when 'name'     then 0
                when 'universe' then 1
                else 2 # 'text_area', 'link'
              end

              b_value = case b[:type]
                when 'name'     then 0
                when 'universe' then 1
                else 2
              end
              
              a_value <=> b_value
            end
          end
        }
      }
    }

    # Do a little number crunching
    self.data[:categories].each do |category|
      completable_fields = category[:fields].select { |field| field[:type] != 'universe' && field[:type] != 'tags' }

      completed_fields = completable_fields.select { |field| field[:value].present? }.count.to_f
      total_fields = completable_fields.count

      if total_fields.zero?
        category[:percent_complete] = nil
      else
        category[:percent_complete] = (completed_fields / total_fields * 100).round
      end
    end

    self.data
  end

  def value_for(attribute_field, content)
    case attribute_field.field_type
    when 'link'
      page_links = self.attribute_values.detect do |value|
        value.entity_type == content.class.name && value.entity_id == content.id && value.attribute_field_id == attribute_field.id
      end
      if page_links.nil?
        # Fall back on old relation value
        # We're technically doing a double lookup here (by converting response
        # to link code, then looking up again later) but since this is just stopgap
        # code to standardize links in views this should be fine for now.
        if attribute_field.old_column_source.present?
          # raise "wee"
          self.raw_model.send(attribute_field.old_column_source).map { |page| "#{page.page_type}-#{page.id}" }
        else
          []
        end

      else
        # Use new link system
        begin
          JSON.parse(page_links.value)
        rescue
          if page_links.value == ""
            []
          else
            "Error loading Attribute ID #{page_links.id}"
          end
        end
      end

    when 'tags'
      self.page_tags

    else # text_area, name, universe, etc
      #codesmell here: we shouldn't ever have multiple attribute values but for some reason we do sometimes (in collaboration?)
      self.attribute_values.order('created_at desc').detect { |value| 
        value.entity_type        == content.page_type &&
        value.entity_id          == content.id &&
        value.attribute_field_id == attribute_field.id
      }.try(:value) || ""
    end
  end
end
