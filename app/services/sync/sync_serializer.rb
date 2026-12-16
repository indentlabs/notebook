# JSON shapes for synced rows (GET /api/v1/sync/pull and POST /api/v1/sync/push results).
# Rows refer to each other by uuid; integer ids are included for use with the REST API.
module SyncSerializer
  module_function

  def page(page, universe_uuid: nil)
    {
      uuid:          page.uuid,
      id:            page.id,
      type:          page.class.name,
      name:          page.name,
      universe_uuid: page.is_a?(Universe) ? nil : universe_uuid,
      universe_id:   page.is_a?(Universe) ? nil : page.try(:universe_id),
      user_id:       page.user_id,
      privacy:       page.try(:privacy),
      favorite:      page.try(:favorite) ? true : false,
      archived_at:   page.try(:archived_at),
      deleted_at:    page.deleted_at,
      created_at:    page.created_at,
      updated_at:    page.updated_at,
      version:       page.sync_version
    }
  end

  def category(category)
    {
      uuid:        category.uuid,
      id:          category.id,
      user_id:     category.user_id,
      # Stored lowercase ("character"); sent as the page type ("Character") like everywhere else
      entity_type: PageWriter.content_class(category.entity_type)&.name || category.entity_type,
      name:        category.name,
      label:       category.label,
      icon:        category.icon,
      description: category.description,
      position:    category.position,
      hidden:      category.hidden ? true : false,
      deleted_at:  category.deleted_at,
      version:     category.sync_version
    }
  end

  def field(field, category_uuid:)
    {
      uuid:          field.uuid,
      id:            field.id,
      user_id:       field.user_id,
      category_uuid: category_uuid,
      category_id:   field.attribute_category_id,
      name:          field.name,
      # The default template's key for this field ("role"), kept when the field is renamed;
      # nil for fields the user added. Lets a device match its default fields to the user's.
      source:        field.old_column_source.presence,
      label:         field.label,
      field_type:    field.field_type,
      field_options: field.field_options.presence || {},
      description:   field.description,
      privacy:       field.privacy,
      position:      field.position,
      hidden:        field.hidden ? true : false,
      deleted_at:    field.deleted_at,
      version:       field.sync_version
    }
  end

  # `value` is the stored text. Link fields hold a JSON list of page codes ("Character-12"),
  # tag fields hold tags separated by PageTag::SUBMISSION_DELIMITER, and the universe field
  # holds a universe id.
  def value(value, page_uuid:, field_uuid:)
    {
      uuid:       value.uuid,
      id:         value.id,
      page_type:  value.entity_type,
      page_uuid:  page_uuid,
      page_id:    value.entity_id,
      field_uuid: field_uuid,
      field_id:   value.attribute_field_id,
      value:      value.value,
      user_id:    value.user_id,
      deleted_at: value.deleted_at,
      updated_at: value.updated_at,
      version:    value.sync_version
    }
  end
end
