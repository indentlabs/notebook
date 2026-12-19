# Syncs the writing side of a notebook with the mobile app: documents, document folders,
# timelines and timeline events, books and their chapters (see docs/mobile_sync.md). Tags and linked pages travel as
# lists on their row, so this batch-loads them for serializing and writes them back on push.
module SyncWriting
  module_function

  # The page types a document or timeline event can link to
  def linkable_class(type)
    PageWriter.content_class(type) || ([Timeline, Document].detect { |klass| klass.name == type.to_s })
  end

  def serialize_documents(documents)
    return [] if documents.empty?

    universe_uuids = SyncBackfill.uuids_for(Universe, documents.map(&:universe_id))
    folder_uuids   = SyncBackfill.uuids_for(Folder, documents.map(&:folder_id))
    tags           = tags_for(Document, documents.map(&:id))
    links          = document_links(documents.map(&:id))

    documents.map do |document|
      SyncSerializer.document(
        document,
        universe_uuid: universe_uuids[document.universe_id],
        folder_uuid:   folder_uuids[document.folder_id],
        tags:          tags.fetch(document.id, []),
        linked_pages:  links.fetch(document.id, [])
      )
    end
  end

  # Document revisions, without their text unless with_text (lists never send it: a document
  # can have thousands of revisions). saved_at is when the text was written; kept_at is when
  # the revision was made, which orders the history.
  def serialize_revisions(revisions, with_text: false)
    return [] if revisions.empty?

    document_uuids = SyncBackfill.uuids_for(Document, revisions.map(&:document_id))
    revisions.map do |revision|
      row = {
        uuid:              revision.uuid,
        id:                revision.id,
        document_uuid:     document_uuids[revision.document_id],
        document_id:       revision.document_id,
        title:             revision.title,
        cached_word_count: revision.cached_word_count,
        saved_at:          revision.updated_at&.iso8601(3),
        kept_at:           revision.created_at&.iso8601(3),
        deleted_at:        revision.deleted_at&.iso8601(3),
        version:           nil
      }
      row.merge!(body: revision.body, synopsis: revision.synopsis, notes_text: revision.notes_text) if with_text
      row
    end
  end

  def serialize_books(books)
    return [] if books.empty?

    universe_uuids = SyncBackfill.uuids_for(Universe, books.map(&:universe_id))
    tags           = tags_for(Book, books.map(&:id))
    books.map { |book| SyncSerializer.book(book, universe_uuid: universe_uuids[book.universe_id], tags: tags.fetch(book.id, [])) }
  end

  def serialize_book_documents(book_documents)
    return [] if book_documents.empty?

    book_uuids     = SyncBackfill.uuids_for(Book, book_documents.map(&:book_id))
    document_uuids = SyncBackfill.uuids_for(Document, book_documents.map(&:document_id))
    book_documents.map do |row|
      SyncSerializer.book_document(row, book_uuid: book_uuids[row.book_id], document_uuid: document_uuids[row.document_id])
    end
  end

  def serialize_folders(folders)
    parent_uuids = SyncBackfill.uuids_for(Folder, folders.map(&:parent_folder_id))
    folders.map { |folder| SyncSerializer.folder(folder, parent_folder_uuid: parent_uuids[folder.parent_folder_id]) }
  end

  def serialize_timelines(timelines)
    return [] if timelines.empty?

    universe_uuids = SyncBackfill.uuids_for(Universe, timelines.map(&:universe_id))
    tags           = tags_for(Timeline, timelines.map(&:id))
    timelines.map do |timeline|
      SyncSerializer.timeline(timeline, universe_uuid: universe_uuids[timeline.universe_id], tags: tags.fetch(timeline.id, []))
    end
  end

  def serialize_timeline_events(events)
    return [] if events.empty?

    timeline_uuids = SyncBackfill.uuids_for(Timeline, events.map(&:timeline_id))
    tags           = tags_for(TimelineEvent, events.map(&:id))
    links          = event_links(events.map(&:id))
    events.map do |event|
      SyncSerializer.timeline_event(
        event,
        timeline_uuid: timeline_uuids[event.timeline_id],
        tags:          tags.fetch(event.id, []),
        linked_pages:  links.fetch(event.id, [])
      )
    end
  end

  # { id => [tag, ...] }
  def tags_for(klass, ids)
    PageTag.where(page_type: klass.name, page_id: ids).order(:id).pluck(:page_id, :tag)
           .each_with_object(Hash.new { |h, k| h[k] = [] }) { |(id, tag), map| map[id] << tag unless map[id].include?(tag) }
  end

  # { document id => ["Character-12", ...] }: pages linked to a document, by hand or by an analysis
  def document_links(document_ids)
    DocumentEntity.joins(:document_analysis)
                  .where(document_analyses: { document_id: document_ids })
                  .where.not(entity_id: nil).where.not(entity_type: nil)
                  .order(:id)
                  .pluck('document_analyses.document_id', :entity_type, :entity_id)
                  .each_with_object(Hash.new { |h, k| h[k] = [] }) do |(document_id, type, id), map|
                    code = "#{type}-#{id}"
                    map[document_id] << code unless map[document_id].include?(code)
                  end
  end

  # { event id => ["Character-12", ...] }
  def event_links(event_ids)
    TimelineEventEntity.where(timeline_event_id: event_ids).order(:id)
                       .pluck(:timeline_event_id, :entity_type, :entity_id)
                       .each_with_object(Hash.new { |h, k| h[k] = [] }) do |(event_id, type, id), map|
                         code = "#{type}-#{id}"
                         map[event_id] << code unless map[event_id].include?(code)
                       end
  end

  # --- writing back (SyncPush) ---

  # Makes the row's tags exactly `tags`. The tags belong to `user`, as on the website.
  def write_tags!(record, tags, user)
    tags    = Array(tags).map { |tag| tag.to_s.strip }.compact_blank.uniq
    current = record.page_tags.pluck(:tag)

    (tags - current).each do |tag|
      record.page_tags.create!(tag: tag, slug: PageTagService.slug_for(tag), user: user)
    end
    record.page_tags.where(tag: current - tags).destroy_all
  end

  # Page codes ("Character-12", or "Character-<uuid>" for a page made offline) -> [[type, id], ...]
  # for pages the user can read. Raises SyncPush::Rejected for a page that doesn't exist.
  def resolve_links(codes, user)
    Array(codes).map do |code|
      type, ref = code.to_s.strip.split('-', 2)
      klass = linkable_class(type)
      raise SyncPush::Rejected.new('invalid', "Can't link to #{code}: unknown page type.") unless klass

      page = Syncable.valid_uuid?(ref) ? klass.find_by(uuid: ref.downcase) : klass.find_by(id: ref.to_i)
      raise SyncPush::Rejected.new('link_not_found', "Can't link to #{code}: no such page.") unless page
      raise SyncPush::Rejected.new('forbidden', "You don't have permission to link #{code}.") unless page.readable_by?(user)

      [klass.name, page.id]
    end.uniq
  end

  def write_document_links!(document, codes, user)
    wanted   = resolve_links(codes, user)
    entities = DocumentEntity.joins(:document_analysis).where(document_analyses: { document_id: document.id }).where.not(entity_id: nil)
    current  = entities.pluck(:entity_type, :entity_id).uniq

    entities.select { |entity| !wanted.include?([entity.entity_type, entity.entity_id]) }.each(&:destroy!)
    missing = wanted - current
    return if missing.empty?

    # Pages linked by hand live on a placeholder analysis, as on the website
    analysis = Documents::Analysis::DocumentAnalysisService.create_placeholder_analysis(document)
    missing.each do |type, id|
      analysis.document_entities.create!(entity_type: type, entity_id: id, text: type.constantize.find(id).name)
    end
  end

  def write_event_links!(event, codes, user)
    wanted  = resolve_links(codes, user)
    current = event.timeline_event_entities.pluck(:entity_type, :entity_id).uniq

    event.timeline_event_entities.select { |entity| !wanted.include?([entity.entity_type, entity.entity_id]) }.each(&:destroy!)
    (wanted - current).each { |type, id| event.timeline_event_entities.create!(entity_type: type, entity_id: id) }
  end
end
