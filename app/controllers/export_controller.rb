class ExportController < ApplicationController
  before_action :authenticate_user!
  before_action :whitelist_pluralized_model, only: [:csv]

  skip_before_action :cache_most_used_page_information, only: [:outline, :notebook_json]
  skip_before_action :cache_forums_unread_counts,       only: [:outline, :notebook_json]

  def index
    @sidenav_expansion = 'my account'
    @full_export = current_user.notebook_exports.recent_first.first
  end

  # Starts a full-notebook zip export in the background (see
  # docs/notebook_export_format.md). Only one runs at a time per user.
  def create_full
    latest = current_user.notebook_exports.recent_first.first
    if latest&.in_progress? && !latest.stale?
      redirect_to notebook_export_path, notice: "Your export is already being prepared."
      return
    end

    export = current_user.notebook_exports.create!(include_images: params[:include_images] != '0')
    current_user.notebook_exports.where.not(id: export.id).destroy_all
    NotebookExportJob.perform_later(export.id)
    redirect_to notebook_export_path, notice: "We're preparing your export. We'll let you know when it's ready to download."
  end

  def download_full
    export = current_user.notebook_exports.recent_first.first
    unless export&.ready?
      redirect_to notebook_export_path, notice: "That export isn't available anymore. You can start a new one below."
      return
    end

    redirect_to rails_blob_path(export.archive, disposition: 'attachment')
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
    # todo change this and (ALL `.build.class` to `.klass`)
    ar_class = ar_relation.build.class
    attribute_categories = ar_class.attribute_categories(current_user)

    CSV.generate(headers: true) do |csv|
      csv << attribute_categories.flat_map(&:attribute_fields).map(&:label)

      ar_relation.each do |content|
        csv << attribute_categories.flat_map(&:attribute_fields).map do |attr|
          begin
            value = content.send(attr.name)
          rescue
            # TODO: Since this is gonna be the default for every field now, we should probably hit them all with a single query
            # and then pluck them out of a results hash as needed here. This causes a ton of slow queries.
            value = Attribute.where(user: current_user, attribute_field: attr, entity: content).first
            value = value.value if value
          end

          if value.is_a?(ActiveRecord::Associations::CollectionProxy)
            value = value.map(&:name).to_sentence
          elsif attr.name.end_with?('_id') && value.present?
            universe = Universe.where(id: value.to_i).first
            value = universe.name if universe
          end

          value
        end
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
    attribute_categories = ar_class.attribute_categories(current_user)

    ar_relation.map do |content|
      content_repr = {}

      attribute_categories.flat_map(&:attribute_fields).each do |attr|
        begin
          value = content.send(attr.name)
        rescue
          value = Attribute.find_by(user: current_user, attribute_field: attr, entity_id: content.id, entity_type: ar_class.name)
          value = value.value if value
        end
        next if value.nil? || value.blank?

        if value.is_a?(ActiveRecord::Associations::CollectionProxy)
          value = value.map(&:name).to_sentence
        elsif attr.name.end_with?('_id') && value.present?
          universe = Universe.where(id: value.to_i)
          value = universe.name if universe
        end

        content_repr[attr.label] = value
      end

      content_repr
    end
  end

  def content_to_outline
    content_types = current_user.content.except('Document').except('Timeline').keys

    text = ""
    content_types.each do |content_type|
      ar_class = content_type.constantize
      attribute_categories = ar_class.attribute_categories(current_user)

      text << "\n#{content_type.upcase}\n"
      current_user.send(content_type.downcase.pluralize).each do |content|
        text << "  #{content.name}\n"

        attribute_categories.flat_map(&:attribute_fields).each do |attr|
          begin
            value = content.send(attr.name)
          rescue
            value = Attribute.where(user: current_user, attribute_field: attr, entity: content).first
            value = value.value if value
          end
          next if value.nil? || value.blank? || (value.respond_to?(:empty) && value.empty?)

          if value.is_a?(ActiveRecord::Associations::CollectionProxy)
            value = value.map(&:name).to_sentence
          elsif attr.name.end_with?('_id') && value.present?
            universe = Universe.where(id: value.to_i).first
            value = universe.name if universe
          end

          text << "    #{attr.label}: #{value.to_s.split("\n").join("\n      ")}\n"
        end

        text << "\n"
      end
    end

    text
  end
end
