# GET /api/v1/sync/pull: everything a user's devices can see that changed after a cursor.
# See docs/mobile_sync.md for the protocol.
#
# A device syncs the user's own pages plus every page in universes they own or contribute to,
# the templates (categories and fields) those pages use, and their field values. Documents and
# timelines (with their events) and books (with their chapter lists) follow the same rule;
# document folders are the user's own.
# Gallery images come with the page, document or timeline they're on. Writing goals and the
# words-written ledger (the last WORD_COUNT_DAYS) are the user's own. Rows are
# returned in sync_version order across all collections, soft-deleted rows included (with
# deleted_at set), along with tombstones for rows the device must drop.
#
# With `universe:`, only that universe's rows are returned, from the beginning: a device does
# this when a universe newly appears (e.g. it was just added as a contributor), since the
# universe's older rows have versions below its cursor.
class SyncFeed
  DEFAULT_LIMIT = 500
  MAX_LIMIT     = 1_000

  # A row's version is taken before its transaction commits, so a slow transaction can commit
  # a lower version after a pull has moved past it. The cursor never moves past rows changed in
  # the last few seconds; devices get those again on their next pull and apply them idempotently.
  SETTLE_WINDOW = 10.seconds

  # How far back a device gets the words-written ledger (enough for a year of streaks and goals)
  WORD_COUNT_DAYS = 400.days

  attr_reader :user, :cursor, :limit, :universe

  def initialize(user:, cursor: 0, limit: DEFAULT_LIMIT, universe: nil)
    @user     = user
    @cursor   = [cursor.to_i, 0].max
    @limit    = (limit.presence || DEFAULT_LIMIT).to_i.clamp(1, MAX_LIMIT)
    @universe = universe
  end

  def call
    ensure_templates! if cursor.zero? && universe.nil?

    rows     = []
    has_more = false
    sources.each do |collection, relation|
      SyncBackfill.fill!(relation)
      batch = relation.where(relation.klass.arel_table[:sync_version].gt(cursor)).reorder(:sync_version, :id).limit(limit + 1).to_a
      has_more ||= batch.size > limit
      rows.concat(batch.first(limit).map { |record| [collection, record] })
    end

    rows.sort_by! { |_collection, record| record.sync_version }
    if rows.size > limit
      has_more = true
      rows = rows.first(limit)
    end

    {
      changes:    serialize(rows.reject { |collection, _| collection == :tombstones }),
      tombstones: rows.select { |collection, _| collection == :tombstones }.map { |_, tombstone| tombstone.as_sync_json },
      cursor:     next_cursor(rows, has_more),
      has_more:   has_more,
      # What this server syncs, so an app can hold back changes to collections it doesn't know yet
      collections: SyncPush::COLLECTIONS
    }
  end

  def self.page_types
    Rails.application.config.content_types[:all]
  end

  private

  # [collection, relation] pairs. Every relation includes soft-deleted rows.
  def sources
    universe ? universe_sources : full_sources
  end

  def full_sources
    universes = Universe.with_deleted.where(user_id: user.id).or(Universe.with_deleted.where(id: contributed_universe_ids))
    list = [[:pages, universes]]
    add_images(list, universes)

    (self.class.page_types - [Universe]).each do |klass|
      pages = klass.with_deleted.where(user_id: user.id).or(klass.with_deleted.where(universe_id: accessible_universe_ids))
      list << [:pages, pages]
      add_images(list, pages)
    end

    list << [:categories, AttributeCategory.with_deleted.where(user_id: template_owner_ids)]
    list << [:fields,     AttributeField.with_deleted.where(user_id: template_owner_ids)]

    # Values on the user's own pages are on fields of the user's own templates
    list << [:values, Attribute.with_deleted.where(attribute_field_id: AttributeField.with_deleted.where(user_id: user.id).select(:id))]

    # Values on other people's pages in universes this user owns or contributes to
    if template_owner_ids.size > 1
      (self.class.page_types - [Universe]).each do |klass|
        others = klass.with_deleted.where(universe_id: accessible_universe_ids).where.not(user_id: user.id)
        list << [:values, Attribute.with_deleted.where(entity_type: klass.name, entity_id: others.select(:id))]
      end
    end

    documents = Document.with_deleted.where(user_id: user.id).or(Document.with_deleted.where(universe_id: accessible_universe_ids))
    timelines = Timeline.with_deleted.where(user_id: user.id).or(Timeline.with_deleted.where(universe_id: accessible_universe_ids))
    list << [:folders,         Folder.where(user_id: user.id, context: 'Document')]
    list << [:documents,       documents]
    list << [:timelines,       timelines]
    list << [:timeline_events, TimelineEvent.with_deleted.where(timeline_id: timelines.select(:id))]
    add_books(list, Book.with_deleted.where(user_id: user.id).or(Book.with_deleted.where(universe_id: accessible_universe_ids)))
    add_images(list, documents)
    add_images(list, timelines)

    list << [:writing_goals, WritingGoal.where(user_id: user.id)]
    list << [:word_counts,   WordCountUpdate.with_previous_word_count.where(user_id: user.id).where('for_date >= ?', WORD_COUNT_DAYS.ago.to_date)]

    list << [:tombstones, SyncTombstone.where(user_id: user.id)]
    list
  end

  def universe_sources
    universes = Universe.with_deleted.where(id: universe.id)
    list = [[:pages, universes]]
    add_images(list, universes)
    (self.class.page_types - [Universe]).each do |klass|
      pages = klass.with_deleted.where(universe_id: universe.id)
      list << [:pages,  pages]
      list << [:values, Attribute.with_deleted.where(entity_type: klass.name, entity_id: pages.select(:id))]
      add_images(list, pages)
    end

    documents = Document.with_deleted.where(universe_id: universe.id)
    timelines = Timeline.with_deleted.where(universe_id: universe.id)
    list << [:documents,       documents]
    list << [:timelines,       timelines]
    list << [:timeline_events, TimelineEvent.with_deleted.where(timeline_id: timelines.select(:id))]
    add_books(list, Book.with_deleted.where(universe_id: universe.id))
    add_images(list, documents)
    add_images(list, timelines)

    owners = ([universe.user_id] + Contributor.where(universe_id: universe.id).where.not(user_id: nil).pluck(:user_id)).uniq
    list << [:categories, AttributeCategory.with_deleted.where(user_id: owners)]
    list << [:fields,     AttributeField.with_deleted.where(user_id: owners)]
    list
  end

  # Books, their chapter lists and their gallery images
  def add_books(list, books)
    list << [:books,          books]
    list << [:book_documents, BookDocument.where(book_id: books.select(:id))]
    add_images(list, books)
  end

  # Gallery images on the pages, documents, timelines or books in +owners+
  def add_images(list, owners)
    SyncImages.sources_for(owners).each { |relation| list << [:images, relation] }
  end

  def contributed_universe_ids
    @contributed_universe_ids ||= Contributor.where(user_id: user.id).pluck(:universe_id).uniq
  end

  def own_universe_ids
    @own_universe_ids ||= Universe.with_deleted.where(user_id: user.id).pluck(:id)
  end

  def accessible_universe_ids
    @accessible_universe_ids ||= (own_universe_ids + contributed_universe_ids).uniq
  end

  # Whose templates the device needs: the user's, and those of everyone whose pages it can see
  def template_owner_ids
    @template_owner_ids ||= (
      [user.id] +
      Universe.with_deleted.where(id: contributed_universe_ids).pluck(:user_id) +
      Contributor.where(universe_id: accessible_universe_ids).where.not(user_id: nil).pluck(:user_id)
    ).compact.uniq
  end

  # Templates are created the first time a page type is viewed. A new device needs them as
  # rows, so create them for every page type the user has turned on.
  def ensure_templates!
    enabled = user.user_content_type_activators.pluck(:content_type)
    self.class.page_types.each do |klass|
      next unless klass == Universe || enabled.include?(klass.name)

      klass.attribute_categories(user)
    end
  end

  def next_cursor(rows, has_more)
    return cursor if rows.empty?

    last_version = rows.last.last.sync_version
    cutoff       = SETTLE_WINDOW.ago
    recent       = rows.map(&:last).select { |record| (record.try(:updated_at) || record.created_at) >= cutoff }
    return last_version if recent.empty?

    settled = [recent.map(&:sync_version).min - 1, cursor].max
    # A full page of only very recent rows: move on anyway rather than return the same page forever
    has_more && settled <= cursor ? last_version : settled
  end

  def serialize(rows)
    grouped = rows.group_by(&:first).transform_values { |pairs| pairs.map(&:last) }
    pages      = Array(grouped[:pages])
    categories = Array(grouped[:categories])
    fields     = Array(grouped[:fields])
    values     = Array(grouped[:values])

    universe_uuids = SyncBackfill.uuids_for(Universe, pages.map { |page| page.is_a?(Universe) ? nil : page.universe_id })
    category_uuids = SyncBackfill.uuids_for(AttributeCategory, fields.map(&:attribute_category_id))
    field_uuids    = SyncBackfill.uuids_for(AttributeField, values.map(&:attribute_field_id))
    page_uuids     = values.group_by(&:entity_type).each_with_object({}) do |(type, type_values), map|
      klass = PageWriter.content_class(type)
      next unless klass

      SyncBackfill.uuids_for(klass, type_values.map(&:entity_id)).each { |id, uuid| map[[type, id]] = uuid }
    end

    {
      pages:      pages.map { |page| SyncSerializer.page(page, universe_uuid: universe_uuids[page.try(:universe_id)]) },
      categories: categories.map { |category| SyncSerializer.category(category) },
      fields:     fields.map { |field| SyncSerializer.field(field, category_uuid: category_uuids[field.attribute_category_id]) },
      values:     values.map { |value| SyncSerializer.value(value, page_uuid: page_uuids[[value.entity_type, value.entity_id]], field_uuid: field_uuids[value.attribute_field_id]) },
      folders:         SyncWriting.serialize_folders(Array(grouped[:folders])),
      documents:       SyncWriting.serialize_documents(Array(grouped[:documents])),
      timelines:       SyncWriting.serialize_timelines(Array(grouped[:timelines])),
      timeline_events: SyncWriting.serialize_timeline_events(Array(grouped[:timeline_events])),
      books:           SyncWriting.serialize_books(Array(grouped[:books])),
      book_documents:  SyncWriting.serialize_book_documents(Array(grouped[:book_documents])),
      images:          SyncImages.serialize(Array(grouped[:images])),
      writing_goals:   Array(grouped[:writing_goals]).map { |goal| SyncSerializer.writing_goal(goal) },
      word_counts:     SyncSerializer.word_counts(Array(grouped[:word_counts]))
    }
  end
end
