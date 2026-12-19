class ExportController < ApplicationController
  EXPORT_BATCH_SIZE = 500

  before_action :authenticate_user!
  before_action :whitelist_pluralized_model, only: [:csv]

  skip_before_action :cache_most_used_page_information, only: [:outline, :notebook_json]
  skip_before_action :cache_forums_unread_counts,       only: [:outline, :notebook_json]

  def index
    @sidenav_expansion = 'my account'
  end

  def csv # params[:model] needed
    send_data to_csv(current_user.send(@pluralized_model)), filename: "#{@pluralized_model}-#{Date.today}.csv"
  end

  def outline
    export = ExportService.text_outline_export(current_user.universes.pluck(:id))
    send_data export, filename: "notebook-#{Date.today}.txt"
  end

  def markdown
    export = ExportService.text_markdown_export(current_user.universes.pluck(:id))
    send_data export, filename: "notebook-#{Date.today}.md"
  end

  def notebook_json
    json_dump = ExportService.json_export(current_user.universes.pluck(:id))
    send_data json_dump, filename: "notebook-#{Date.today}.json"
  end

  def notebook_xml
    xml_dump = attributed_content_export.to_xml
    send_data xml_dump, filename: "notebook-#{Date.today}.xml"
  end
  
  def notebook_yml
    yaml_dump = attributed_content_export.to_yaml
    send_data yaml_dump, filename: "notebook-#{Date.today}.yml"
  end

  def pdf
    #todo
  end

  def html
    #todo
  end

  def scrivener
    #todo
  end

  private

  def whitelist_pluralized_model
    @pluralized_model = params[:model]
    valid_models_to_export = Rails.application.config.content_types[:all].map { |p| p.name.downcase.pluralize }

    unless valid_models_to_export.include?(@pluralized_model)
      redirect_to root_path, notice: "You don't have permission to do that!"
      return false
    end
  end

  def to_csv ar_relation
    ar_class = ar_relation.klass
    fields   = ar_class.attribute_categories(current_user).flat_map(&:attribute_fields)

    CSV.generate(headers: true) do |csv|
      csv << fields.map(&:label)

      each_page_with_values(ar_class, ar_relation, fields) do |_content, values|
        csv << values.map { |_field, value| value }
      end
    end
  end

  # Every page type that has attribute fields (so not documents, timelines or
  # books), with each page's fields filled in.
  def attributed_content_export
    current_user.content.except('Document', 'Timeline', 'Book').map do |category, content|
      { "#{category}": fill_relations(category.constantize, content) }
    end
  end

  def fill_relations(ar_class, ar_relation)
    fields = ar_class.attribute_categories(current_user).flat_map(&:attribute_fields)

    pages = []
    each_page_with_values(ar_class, ar_relation, fields) do |_content, values|
      pages << values.each_with_object({}) do |(field, value), content_repr|
        content_repr[field.label] = value unless value.blank?
      end
    end
    pages
  end

  def content_to_outline
    content_types = current_user.content.except('Document').except('Timeline').keys

    text = ""
    content_types.each do |content_type|
      ar_class = content_type.constantize
      fields   = ar_class.attribute_categories(current_user).flat_map(&:attribute_fields)

      text << "\n#{content_type.upcase}\n"
      each_page_with_values(ar_class, current_user.send(content_type.downcase.pluralize), fields) do |content, values|
        text << "  #{content.name}\n"

        values.each do |field, value|
          next if value.blank?

          text << "    #{field.label}: #{value.to_s.split("\n").join("\n      ")}\n"
        end

        text << "\n"
      end
    end

    text
  end

  # Yields each page with [field, value] pairs for the given fields. Values are
  # the stored Attributes, looked up a batch of pages at a time rather than one
  # query per field.
  def each_page_with_values(ar_class, pages, fields)
    field_ids = fields.map(&:id)

    pages.each_slice(EXPORT_BATCH_SIZE) do |batch|
      # Oldest first, so the newest value wins if a page somehow has two
      stored = Attribute.where(
        user:               current_user,
        attribute_field_id: field_ids,
        entity_type:        ar_class.name,
        entity_id:          batch.map(&:id)
      ).order(:created_at, :id).index_by { |value| [value.attribute_field_id, value.entity_id] }

      batch.each do |content|
        values = fields.map do |field|
          [field, export_value(content, field, stored[[field.id, content.id]])]
        end
        yield content, values
      end
    end
  end

  def export_value(content, field, stored_value)
    value = if stored_value
      stored_value.value
    elsif field.name_field?
      content.name
    elsif field.universe_field?
      content.try(:universe_id)
    elsif AttributeField.page_column?(content, field.name)
      AttributeField.page_column_value(content, field.name)
    else
      legacy_link_names(content, field.name)
    end

    if value.present? && (field.universe_field? || field.name == 'universe_id')
      value = export_universe_names.fetch(value.to_i, value)
    end

    value
  end

  # Names of the universes this person can see, for universe fields
  def export_universe_names
    @export_universe_names ||= Universe
      .where(id: current_user.my_universe_ids + current_user.contributable_universe_ids)
      .pluck(:id, :name).to_h
  end

  # Old-style links, kept as associations on the page (character.races).
  # Only collections of other pages count, by their association name.
  def legacy_link_names(content, field_name)
    reflection = content.class.reflect_on_association(field_name)
    return unless reflection&.collection?

    linked_class = reflection.klass rescue nil
    return unless Rails.application.config.content_types[:all].include?(linked_class)

    content.public_send(reflection.name).map(&:name).to_sentence
  end
end
