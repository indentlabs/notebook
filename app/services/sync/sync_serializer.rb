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

  # Writing: documents, their folders, timelines and timeline events. Tags are a list of tag
  # names; linked pages are a list of page codes ("Character-12"), like link field values.

  def document(document, universe_uuid:, folder_uuid:, tags:, linked_pages:)
    {
      uuid:              document.uuid,
      id:                document.id,
      user_id:           document.user_id,
      title:             document.title,
      body:              document.body,
      synopsis:          document.synopsis,
      notes_text:        document.notes_text,
      universe_uuid:     universe_uuid,
      universe_id:       document.universe_id,
      folder_uuid:       folder_uuid,
      folder_id:         document.folder_id,
      privacy:           document.privacy,
      status:            document.status,
      favorite:          document.favorite ? true : false,
      cached_word_count: document.cached_word_count,
      tags:              tags,
      linked_pages:      linked_pages,
      archived_at:       document.archived_at,
      deleted_at:        document.deleted_at,
      created_at:        document.created_at,
      updated_at:        document.updated_at,
      version:           document.sync_version
    }
  end

  def folder(folder, parent_folder_uuid:)
    {
      uuid:               folder.uuid,
      id:                 folder.id,
      user_id:            folder.user_id,
      title:              folder.title,
      context:            folder.context,
      parent_folder_uuid: parent_folder_uuid,
      parent_folder_id:   folder.parent_folder_id,
      deleted_at:         nil,
      created_at:         folder.created_at,
      updated_at:         folder.updated_at,
      version:            folder.sync_version
    }
  end

  def timeline(timeline, universe_uuid:, tags:)
    {
      uuid:          timeline.uuid,
      id:            timeline.id,
      user_id:       timeline.user_id,
      name:          timeline.name,
      subtitle:      timeline.subtitle,
      description:   timeline.description,
      notes:         timeline.notes,
      private_notes: timeline.private_notes,
      universe_uuid: universe_uuid,
      universe_id:   timeline.universe_id,
      privacy:       timeline.privacy,
      favorite:      timeline.favorite ? true : false,
      tags:          tags,
      archived_at:   timeline.archived_at,
      deleted_at:    timeline.deleted_at,
      created_at:    timeline.created_at,
      updated_at:    timeline.updated_at,
      version:       timeline.sync_version
    }
  end

  def book(book, universe_uuid:, tags:)
    {
      uuid:              book.uuid,
      id:                book.id,
      user_id:           book.user_id,
      name:              book.name,
      subtitle:          book.subtitle,
      description:       book.description,
      blurb:             book.blurb,
      status:            book.status,
      universe_uuid:     universe_uuid,
      universe_id:       book.universe_id,
      privacy:           book.privacy,
      favorite:          book.favorite ? true : false,
      tags:              tags,
      cached_word_count: book.cached_word_count,
      archived_at:       book.archived_at,
      deleted_at:        book.deleted_at,
      created_at:        book.created_at,
      updated_at:        book.updated_at,
      version:           book.sync_version
    }
  end

  # A chapter in a book: which document, and where. Removing a chapter deletes the row (a tombstone).
  def book_document(book_document, book_uuid:, document_uuid:)
    {
      uuid:          book_document.uuid,
      id:            book_document.id,
      book_uuid:     book_uuid,
      book_id:       book_document.book_id,
      document_uuid: document_uuid,
      document_id:   book_document.document_id,
      position:      book_document.position,
      deleted_at:    nil,
      created_at:    book_document.created_at,
      updated_at:    book_document.updated_at,
      version:       book_document.sync_version
    }
  end

  def timeline_event(event, timeline_uuid:, tags:, linked_pages:)
    {
      uuid:             event.uuid,
      id:               event.id,
      timeline_uuid:    timeline_uuid,
      timeline_id:      event.timeline_id,
      title:            event.title,
      time_label:       event.time_label,
      end_time_label:   event.end_time_label,
      description:      event.description,
      notes:            event.notes,
      private_notes:    event.private_notes,
      event_type:       event.event_type,
      importance_level: event.importance_level,
      status:           event.status,
      position:         event.position,
      tags:             tags,
      linked_pages:     linked_pages,
      deleted_at:       event.deleted_at,
      created_at:       event.created_at,
      updated_at:       event.updated_at,
      version:          event.sync_version
    }
  end

  # Writing goals and the words-written ledger: the person's own rows only.

  def writing_goal(goal)
    {
      uuid:              goal.uuid,
      id:                goal.id,
      user_id:           goal.user_id,
      title:             goal.title,
      target_word_count: goal.target_word_count,
      start_date:        goal.start_date&.iso8601,
      end_date:          goal.end_date&.iso8601,
      active:            goal.active ? true : false,
      completed_at:      goal.completed_at,
      archived:          goal.archived ? true : false,
      deleted_at:        nil,
      created_at:        goal.created_at,
      updated_at:        goal.updated_at,
      version:           goal.sync_version
    }
  end

  # One row per tracked thing (page, document, timeline event, book) per day the person changed it,
  # plus manual adjustments (entity_type "ManualAdjustment", no entity_uuid). Words written that day
  # are word_count - starting_count (at least 0); a manual adjustment's word_count is the words
  # added (or removed, if negative) and its starting_count is 0.
  def word_counts(rows)
    return [] if rows.empty?

    entity_uuids = rows.reject(&:is_manual_adjustment?).group_by(&:entity_type).each_with_object({}) do |(type, typed), map|
      klass = type.safe_constantize
      next unless klass.is_a?(Class) && klass < ActiveRecord::Base && klass.column_names.include?('uuid')

      SyncBackfill.uuids_for(klass, typed.map(&:entity_id)).each { |id, uuid| map[[type, id]] = uuid }
    end

    rows.map do |row|
      {
        uuid:           row.uuid,
        id:             row.id,
        user_id:        row.user_id,
        entity_type:    row.entity_type,
        entity_uuid:    row.is_manual_adjustment? ? nil : entity_uuids[[row.entity_type, row.entity_id]],
        entity_id:      row.is_manual_adjustment? ? nil : row.entity_id,
        for_date:       row.for_date&.iso8601,
        word_count:     row.word_count.to_i,
        starting_count: row.starting_count,
        deleted_at:     nil,
        created_at:     row.created_at,
        updated_at:     row.updated_at,
        version:        row.sync_version
      }
    end
  end
end
