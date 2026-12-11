require 'zip'

# Writes a user's whole notebook as one zip: templates, every page with its raw
# field values, documents, folders, books, timelines and (optionally) image
# originals. The format is documented in docs/notebook_export_format.md; keep
# the two in sync.
#
# Built for big accounts: pages and their answers are read in batches, and the
# zip is streamed to a file, so memory use doesn't grow with the notebook.
class NotebookExportService
  FORMAT  = 'notebook.ai-export'.freeze
  VERSION = 1
  BATCH   = 500

  # Table columns that aren't answers (they're exported as top-level keys or
  # are internal bookkeeping).
  NON_ANSWER_COLUMNS = %w(
    id user_id universe_id name privacy favorite archived_at deleted_at
    created_at updated_at page_type cached_word_count columns_migrated_from_old_style
  ).freeze

  attr_reader :user, :counts, :skipped

  def initialize(user, include_images: true, progress: nil)
    @user           = user
    @include_images = include_images
    @progress       = progress
    @counts         = {}
    @skipped        = []
  end

  # Writes the zip to +path+ and returns the counts that went into the manifest.
  def write_to(path)
    Zip::OutputStream.open(path) do |zip|
      @zip = zip
      write_json 'templates.json', templates
      page_types.each { |type| write_pages(type) }
      write_documents
      write_json 'folders.json', folders
      write_books
      write_timelines
      write_images
      write_json 'manifest.json', manifest
    end
    counts
  ensure
    @zip = nil
  end

  def page_types
    Rails.application.config.content_types[:all].map(&:name)
  end

  private

  def manifest
    {
      format:          FORMAT,
      version:         VERSION,
      exported_at:     Time.current.utc.iso8601,
      user:            { id: user.id, username: user.username, name: user.name },
      page_types:      page_types,
      includes_images: @include_images,
      counts:          counts,
      skipped:         skipped
    }
  end

  # -- Templates ------------------------------------------------------------

  def templates
    categories = AttributeCategory.where(user_id: user.id)
                                  .order(:position, :created_at, :id).to_a
    fields = AttributeField.where(attribute_category_id: categories.map(&:id))
                           .order(:position, :created_at, :id)
                           .group_by(&:attribute_category_id)

    page_types.each_with_object({}) do |type, out|
      mine = categories.select { |c| c.entity_type == type.downcase }
      next if mine.empty?

      remember_legacy_links(type, mine.flat_map { |c| fields[c.id] || [] })

      out[type] = {
        categories: mine.map do |category|
          {
            id: category.id, name: category.name, label: category.label,
            icon: category.icon, description: category.description,
            hidden: !!category.hidden, position: category.position,
            fields: (fields[category.id] || []).map do |field|
              {
                id: field.id, name: field.name,
                old_column_source: field.old_column_source,
                label: field.label, field_type: field.field_type,
                description: field.description, hidden: !!field.hidden,
                position: field.position, privacy: field.privacy,
                field_options: field.field_options
              }
            end
          }
        end
      }
    end
  end

  # Older pages can keep a stock link field's pages only in its original
  # relation (e.g. Character#birthtowns) until the field is first edited. The
  # site falls back to that relation when the field has no saved value, so the
  # export does too.
  def remember_legacy_links(type, fields)
    klass = type.constantize
    @legacy_links ||= {}
    @legacy_links[type] = fields.select do |field|
      field.field_type == 'link' && field.old_column_source.present? &&
        klass.reflect_on_association(field.old_column_source.to_sym)
    end.map { |field| [field.id.to_s, field.old_column_source.to_sym] }
  end

  def fill_legacy_links(type, pages, values)
    links = (@legacy_links || {})[type] || []
    missing = links.select { |field_id, _| pages.any? { |page| values.dig(page.id, field_id).nil? } }
    return if missing.empty?

    ActiveRecord::Associations::Preloader.new.preload(pages, missing.map(&:last).uniq)
    pages.each do |page|
      missing.each do |field_id, relation|
        next unless values.dig(page.id, field_id).nil?

        codes = page.public_send(relation).map { |linked| "#{linked.class.name}-#{linked.id}" }
        (values[page.id] ||= {})[field_id] = codes.to_json if codes.any?
      end
    end
  end

  # -- Pages ----------------------------------------------------------------

  def write_pages(type)
    klass    = type.constantize
    columns  = klass.column_names - NON_ANSWER_COLUMNS
    universe = klass.column_names.include?('universe_id')
    count    = 0

    @zip.put_next_entry("pages/#{type}.jsonl")
    klass.where(user_id: user.id).find_in_batches(batch_size: BATCH) do |pages|
      ids    = pages.map(&:id)
      values = answers_for(type, ids)
      fill_legacy_links(type, pages, values)
      tags   = PageTag.where(page_type: type, page_id: ids)
                      .pluck(:page_id, :tag, :color)
                      .group_by(&:first)

      pages.each do |page|
        line = {
          type:        type,
          id:          page.id,
          name:        page.name,
          universe_id: universe ? page.universe_id : nil,
          privacy:     page.try(:privacy),
          favorite:    !!page.try(:favorite),
          archived_at: time(page.try(:archived_at)),
          created_at:  time(page.created_at),
          updated_at:  time(page.updated_at),
          values:      values[page.id] || {},
          columns:     legacy_columns(page, columns),
          tags:        (tags[page.id] || []).map { |_, tag, color| { tag: tag, color: color } }
        }
        @zip.write(line.to_json << "\n")
      end
      count += pages.size
      report
    end
    counts[type] = count
  end

  # { page_id => { field_id(string) => value } }. If a page somehow has two
  # rows for one field, the newest wins (that's the one the site shows).
  def answers_for(type, ids)
    Attribute.where(entity_type: type, entity_id: ids)
             .where.not(value: [nil, ''])
             .order(:updated_at, :id)
             .pluck(:entity_id, :attribute_field_id, :value)
             .each_with_object({}) do |(page_id, field_id, value), out|
               (out[page_id] ||= {})[field_id.to_s] = value
             end
  end

  def legacy_columns(page, columns)
    columns.each_with_object({}) do |column, out|
      value = page.read_attribute(column)
      next if value.blank?
      next unless value.is_a?(String) || value.is_a?(Numeric)

      out[column] = value
    end
  end

  # -- Documents, folders, books, timelines ---------------------------------

  def write_documents
    meta = []
    Document.where(user_id: user.id).find_in_batches(batch_size: BATCH) do |documents|
      documents.each do |document|
        path = "documents/#{document.id}.html"
        @zip.put_next_entry(path)
        @zip.write(document.body.to_s)
        meta << {
          id:                 document.id,
          title:              document.title,
          universe_id:        document.universe_id,
          folder_id:          document.folder_id,
          synopsis:           document.synopsis,
          notes:              document.notes_text,
          status:             document.read_attribute_before_type_cast(:status),
          favorite:           !!document.favorite,
          privacy:            document.privacy,
          password_protected: document.document_password_digest.present?,
          archived_at:        time(document.archived_at),
          word_count:         document.cached_word_count,
          created_at:         time(document.created_at),
          updated_at:         time(document.updated_at),
          body:               path
        }
      end
      report
    end
    write_lines 'documents.jsonl', meta
    counts['documents'] = meta.size
  end

  def folders
    list = Folder.where(user_id: user.id).order(:id).map do |folder|
      { id: folder.id, title: folder.title, context: folder.context, parent_folder_id: folder.parent_folder_id }
    end
    counts['folders'] = list.size
    list
  end

  def write_books
    books = Book.where(user_id: user.id).order(:id).to_a
    chapters = BookDocument.where(book_id: books.map(&:id))
                           .order(:position, :id)
                           .pluck(:book_id, :document_id)
                           .group_by(&:first)
    lines = books.map do |book|
      {
        id: book.id, name: book.name, subtitle: book.subtitle,
        description: book.description, blurb: book.blurb,
        status: book.read_attribute_before_type_cast(:status),
        universe_id: book.universe_id, privacy: book.privacy,
        favorite: !!book.favorite, archived_at: time(book.archived_at),
        created_at: time(book.created_at), updated_at: time(book.updated_at),
        document_ids: (chapters[book.id] || []).map(&:last)
      }
    end
    write_lines 'books.jsonl', lines
    counts['books'] = lines.size
  end

  def write_timelines
    timelines = Timeline.where(user_id: user.id).order(:id).to_a
    events = TimelineEvent.where(timeline_id: timelines.map(&:id))
                          .order(:position, :id).to_a
    entities = TimelineEventEntity.where(timeline_event_id: events.map(&:id))
                                  .order(:id)
                                  .pluck(:timeline_event_id, :entity_type, :entity_id)
                                  .group_by(&:first)
    events = events.group_by(&:timeline_id)

    lines = timelines.map do |timeline|
      {
        id: timeline.id, name: timeline.name, subtitle: timeline.subtitle,
        description: timeline.description, notes: timeline.notes,
        private_notes: timeline.private_notes, universe_id: timeline.universe_id,
        privacy: timeline.privacy, favorite: !!timeline.favorite,
        archived_at: time(timeline.archived_at),
        created_at: time(timeline.created_at), updated_at: time(timeline.updated_at),
        events: (events[timeline.id] || []).map do |event|
          {
            id: event.id, title: event.title, time_label: event.time_label,
            end_time_label: event.end_time_label, description: event.description,
            notes: event.notes, private_notes: event.private_notes,
            event_type: event.event_type, importance_level: event.importance_level,
            status: event.status, position: event.position,
            entities: (entities[event.id] || []).map { |_, type, id| "#{type}-#{id}" }
          }
        end
      }
    end
    write_lines 'timelines.jsonl', lines
    counts['timelines'] = lines.size
  end

  # -- Images ---------------------------------------------------------------

  def write_images
    meta = []

    ImageUpload.where(user_id: user.id).where.not(src_file_name: [nil, ''])
               .order(:id).find_each(batch_size: BATCH) do |upload|
      key  = "upload-#{upload.id}"
      file = image_file(key, upload.src_file_name) { |out| upload.src.copy_to_local_file(:original, out.path) }
      next if file == :skipped

      meta << image_meta(upload, key, file).merge(
        filename:     upload.src_file_name,
        content_type: upload.src_content_type,
        byte_size:    upload.src_file_size,
        privacy:      upload.privacy
      )
      report
    end

    BasilCommission.where(user_id: user.id).where.not(saved_at: nil)
                   .includes(image_attachment: :blob)
                   .order(:id).find_each(batch_size: BATCH) do |commission|
      next unless commission.image.attached?

      key  = "basil-#{commission.id}"
      blob = commission.image.blob
      file = image_file(key, blob.filename.to_s) { |out| blob.download { |chunk| out.write(chunk) } }
      next if file == :skipped

      meta << image_meta(commission, key, file).merge(
        page:         commission.entity_type && "#{commission.entity_type}-#{commission.entity_id}",
        filename:     blob.filename.to_s,
        content_type: blob.content_type,
        byte_size:    blob.byte_size,
        privacy:      'private',
        prompt:       commission.prompt
      )
      report
    end

    write_lines 'images.jsonl', meta
    counts['images'] = meta.size
  end

  def image_meta(record, key, file)
    page = record.respond_to?(:content_type) ? "#{record.content_type}-#{record.content_id}" : nil
    {
      key: key, page: page, file: file,
      width: record.width, height: record.height,
      pinned: !!record.pinned, position: record.position, notes: record.notes,
      focal_x: record.focal_x, focal_y: record.focal_y,
      crops: record.crops, cover_for: record.cover_for,
      created_at: time(record.created_at)
    }
  end

  # Copies one original into the zip. Returns its path in the zip, nil when
  # images are left out, or :skipped (and notes why) when it can't be read.
  def image_file(key, filename)
    return nil unless @include_images

    ext = File.extname(filename.to_s).downcase[/\A\.[a-z0-9]{1,5}\z/] || ''
    Tempfile.create(['notebook-export-image', ext], binmode: true) do |out|
      yield out
      out.flush
      if out.size.zero?
        skipped << { kind: 'image', key: key, reason: 'missing file' }
        return :skipped
      end

      path = "images/#{key}#{ext}"
      # Images are already compressed; storing them saves a lot of CPU.
      @zip.put_next_entry(path, nil, nil, Zip::Entry::STORED)
      out.rewind
      IO.copy_stream(out, @zip)
      path
    end
  rescue StandardError => e
    raise if e.is_a?(Zip::Error)

    skipped << { kind: 'image', key: key, reason: e.class.name }
    :skipped
  end

  # -- Helpers --------------------------------------------------------------

  def write_json(path, data)
    @zip.put_next_entry(path)
    @zip.write(JSON.pretty_generate(data))
  end

  def write_lines(path, lines)
    @zip.put_next_entry(path)
    lines.each { |line| @zip.write(line.to_json << "\n") }
  end

  def time(value)
    value&.utc&.iso8601
  end

  def report
    @progress&.call(counts)
  end
end
