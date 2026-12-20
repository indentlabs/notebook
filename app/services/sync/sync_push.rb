# POST /api/v1/sync/push: applies a device's queued offline changes, in order.
# See docs/mobile_sync.md for the protocol.
#
# Each mutation is
#
#   { id: "<device-made id>", collection: "pages" | "values" | "categories" | "fields" |
#     "folders" | "documents" | "document_revisions" | "timelines" | "timeline_events" |
#     "books" | "book_documents" | "images" | "writing_goals" | "word_counts",
#     op: "upsert" | "delete", uuid: "<row uuid>", base_version: <version the device last saw>,
#     edited_at: "<when the change was made on the device>", count_words: false (optional),
#     data: { ... } }
#
# edited_at dates the words a change adds (never later than now); count_words: false leaves them
# uncounted, for changes whose words the device already sent as word_counts rows.
#
# and gets back a result with a status:
#
#   applied   - saved; `record` is the row as it is now
#   conflict  - saved, but someone else changed the same value since base_version; the value
#               they wrote is in `overwritten_value` (and in the page's changelog)
#   rejected  - not saved; `code` and `message` say why, and `record` is the server's row when
#               there is one (e.g. the page was deleted elsewhere: delete wins)
#
# Mutations are idempotent by id: a retried push gets the first answer back.
class SyncPush
  MAX_MUTATIONS = 100
  COLLECTIONS   = %w[pages values categories fields folders documents document_revisions timelines timeline_events books book_documents images writing_goals word_counts].freeze
  CREATABLE_FIELD_TYPES = %w[text_area link].freeze

  class Rejected < StandardError
    attr_reader :code, :record

    def initialize(code, message, record: nil)
      super(message)
      @code   = code
      @record = record
    end
  end

  attr_reader :credential, :user, :applied_count

  def initialize(credential:)
    @credential    = credential
    @user          = credential.user
    @applied_count = 0
  end

  def call(mutations)
    Array(mutations).first(MAX_MUTATIONS).map { |mutation| apply(mutation) }
  end

  def apply(raw)
    mutation    = (raw.respond_to?(:to_unsafe_h) ? raw.to_unsafe_h : raw.to_h).with_indifferent_access
    mutation_id = mutation[:id].to_s
    return rejected(mutation_id, Rejected.new('invalid_mutation', 'Every mutation needs an id of at most 64 characters.')) if mutation_id.blank? || mutation_id.length > 64

    prior = SyncMutation.find_by(user_id: user.id, mutation_id: mutation_id)
    return prior.result.merge('duplicate' => true) if prior

    result = begin
      # Word counts are recorded in after_commit callbacks, so Current covers the commit too
      Current.set(edited_at: sync_time(mutation[:edited_at]), skip_word_counts: ActiveModel::Type::Boolean.new.cast(mutation[:count_words]) == false) do
        ActiveRecord::Base.transaction(requires_new: true) { dispatch(mutation) }
      end
    rescue Rejected => e
      return rejected(mutation_id, e)
    rescue PageWriter::Forbidden => e
      return rejected(mutation_id, Rejected.new('forbidden', e.message))
    rescue PageWriter::InvalidField => e
      return rejected(mutation_id, Rejected.new('invalid_field', e.message))
    rescue ActiveRecord::RecordInvalid => e
      return rejected(mutation_id, Rejected.new('invalid', e.record.errors.full_messages.to_sentence))
    end

    result = { id: mutation_id }.merge(result).as_json
    @applied_count += 1
    begin
      SyncMutation.create!(user: user, mutation_id: mutation_id, result: result)
    rescue ActiveRecord::RecordNotUnique
      # The same mutation was applied by a concurrent push; the first answer stands
      return SyncMutation.find_by(user_id: user.id, mutation_id: mutation_id).result.merge('duplicate' => true)
    end
    result
  end

  private

  def dispatch(mutation)
    collection = mutation[:collection].to_s
    op         = mutation[:op].to_s
    uuid       = mutation[:uuid].to_s.downcase
    data       = resolve_mention_tokens((mutation[:data] || {}).to_h.with_indifferent_access)

    raise Rejected.new('invalid_mutation', "Unknown collection \"#{collection}\". Use one of: #{COLLECTIONS.join(', ')}.") unless COLLECTIONS.include?(collection)
    raise Rejected.new('invalid_mutation', 'op must be "upsert" or "delete".') unless %w[upsert delete].include?(op)
    raise Rejected.new('invalid_mutation', 'uuid must be a UUID.') unless Syncable.valid_uuid?(uuid)

    base_version = mutation[:base_version].presence&.to_i
    send("#{op}_#{collection.singularize}", uuid, data, base_version)
  end

  # @-links in text are the website's [[Character-12]] tokens. A device that links a page it made
  # offline writes the page's uuid instead ([[Character-<uuid>]]); swap those for ids here so the
  # website (ContentFormatterService) shows them. Tokens for pages the server doesn't have yet are
  # left as they are, and ContentFormatterService still resolves them by uuid later.
  MENTION_UUID_TOKEN = /\[\[([A-Za-z]+)-([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})\]\]/

  def resolve_mention_tokens(data)
    data.each do |key, value|
      data[key] = resolve_mentions_in(value) if value.is_a?(String) && value.include?('[[')
    end
  end

  def resolve_mentions_in(text)
    text.gsub(MENTION_UUID_TOKEN) do |token|
      klass = PageWriter.content_class(Regexp.last_match(1))
      page  = klass && klass.column_names.include?('uuid') && klass.with_deleted.find_by(uuid: Regexp.last_match(2).downcase)
      page ? "[[#{klass.name}-#{page.id}]]" : token
    end
  end

  # A device restores something from the trash by pushing it with `deleted_at: null`, as the
  # website's "Recently deleted" page does. Only the owner can, and only with a client that may
  # delete. Rows the website deleted for good (deleted_at in 1970) stay deleted.
  def restoring?(record, data)
    record.deleted? && data.key?(:deleted_at) && data[:deleted_at].nil?
  end

  def restore!(record, owner:)
    raise Rejected.new('forbidden', 'Things can only be restored on the website or in the Notebook.ai app.') unless credential.can_delete?
    raise PageWriter::Forbidden, 'Only the owner can restore this.' unless owner
    raise Rejected.new('deleted', 'This was deleted for good.', record: record) if record.deleted_at < Time.utc(1971)

    record.deleted_at = nil
    record.save!(validate: false)
  end

  # --- pages (every page type, including universes) ---

  def upsert_page(uuid, data, _base_version)
    klass = page_class!(data[:type])
    page  = klass.with_deleted.find_by(uuid: uuid)
    return applied(create_page!(klass, uuid, data)) if page.nil?

    check_page_readable!(page)
    restore!(page, owner: user.can_delete?(page)) if restoring?(page, data)
    raise Rejected.new('deleted', 'This page was deleted.', record: page) if page.deleted?
    raise PageWriter::Forbidden, "You don't have permission to edit that." unless page.updatable_by?(user)

    writer = PageWriter.new(page, user: user, scope: credential.universe_scope)
    values = {}

    if data.key?(:name) && data[:name].to_s != page.name.to_s
      writer.name_field ? values[writer.name_field.id] = data[:name].to_s : page.update!(name: data[:name].to_s)
    end

    if klass != Universe && (data.key?(:universe_uuid) || data.key?(:universe_id))
      universe_id = resolve_universe_id(data)
      if universe_id != page.universe_id
        raise PageWriter::Forbidden, "This page's template has no universe field." unless writer.universe_field

        values[writer.universe_field.id] = universe_id || 0
      end
    end

    writer.write!(values) if values.any?
    apply_page_flags!(page, data)
    applied(page.reload)
  end

  def create_page!(klass, uuid, data)
    page = PageWriter.create!(
      content_class: klass,
      user:          user,
      name:          data[:name],
      universe_id:   klass == Universe ? nil : resolve_universe_id(data),
      scope:         credential.universe_scope,
      uuid:          uuid
    )
    apply_page_flags!(page, data)
    page.reload
  end

  def apply_page_flags!(page, data)
    updates = {}
    updates[:favorite]    = ActiveModel::Type::Boolean.new.cast(data[:favorite]) || false if data.key?(:favorite) && page.has_attribute?(:favorite)
    updates[:archived_at] = (ActiveModel::Type::Boolean.new.cast(data[:archived]) ? (page.archived_at || Time.current) : nil) if data.key?(:archived) && page.has_attribute?(:archived_at)
    if data.key?(:privacy) && page.has_attribute?(:privacy)
      raise PageWriter::Forbidden, "Only the page's owner can change its privacy." unless page.user_id == user.id
      raise Rejected.new('invalid', 'privacy must be "private" or "public".') unless %w[private public].include?(data[:privacy].to_s)

      updates[:privacy] = data[:privacy].to_s
    end
    page.update!(updates) if updates.any?
  end

  def delete_page(uuid, data, _base_version)
    klass = page_class!(data[:type])
    page  = klass.with_deleted.find_by(uuid: uuid)
    return { status: 'applied', uuid: uuid } if page.nil?

    check_page_readable!(page)
    raise Rejected.new('forbidden', 'Pages can only be deleted on the website or in the Notebook.ai app.') unless credential.can_delete?
    raise PageWriter::Forbidden, "Only the page's owner can delete it." unless user.can_delete?(page)

    page.destroy unless page.deleted?
    applied(klass.with_deleted.find(page.id))
  end

  # --- field values ---

  def upsert_value(uuid, data, base_version, clearing: false)
    page = find_page!(data[:page_type], data[:page_uuid])
    raise Rejected.new('page_deleted', 'The page was deleted.', record: page) if page.deleted?
    raise PageWriter::Forbidden, "You don't have permission to edit that." unless page.updatable_by?(user)

    field = AttributeField.with_deleted.find_by(uuid: data[:field_uuid].to_s.downcase)
    raise Rejected.new('field_not_found', 'No such field.') if field.nil?
    raise Rejected.new('field_deleted', 'That field was deleted from the template.', record: field) if field.deleted?
    unless field.user_id == page.user_id && AttributeCategory.with_deleted.where(id: field.attribute_category_id, entity_type: page.class.content_name).exists?
      raise Rejected.new('field_not_on_template', "That field isn't on this page's template.")
    end

    existing = Attribute.find_by(entity_type: page.class.name, entity_id: page.id, attribute_field_id: field.id)
    previous_value   = existing&.value
    previous_version = existing&.sync_version

    value  = clearing ? '' : resolve_value(field, data[:value])
    writer = PageWriter.new(page, user: user, scope: credential.universe_scope)
    attribute = if writer.fields.include?(field)
      writer.write_field!(field, value, value_uuid: uuid)
    else
      # A hidden field (or one in a hidden category): keep the value, as the website does
      writer.save_value!(field, value.is_a?(Array) ? value.to_json : value.to_s, value_uuid: uuid)
    end
    attribute = fresh(attribute)

    result = applied(attribute)
    result[:client_uuid] = uuid if attribute.uuid != uuid
    if base_version && existing && previous_version.to_i > base_version && previous_value != attribute.value
      result[:status]            = 'conflict'
      result[:overwritten_value] = previous_value
    end
    result
  end

  # Values aren't deleted, only cleared
  def delete_value(uuid, data, base_version)
    upsert_value(uuid, data, base_version, clearing: true)
  end

  # Link values may name pages by uuid ("Character-<uuid>"), since a device can link to a page
  # it created offline; the universe field may hold a universe uuid.
  def resolve_value(field, value)
    case field.field_type
    when 'link'
      Array(value).map do |code|
        type, id = code.to_s.strip.split('-', 2)
        next code.to_s.strip unless Syncable.valid_uuid?(id)

        klass  = PageWriter.content_class(type)
        linked = klass&.find_by(uuid: id.downcase)
        raise Rejected.new('link_not_found', "Can't link to #{code}: no such page.") unless linked

        "#{klass.name}-#{linked.id}"
      end
    when 'universe'
      next_value = value.to_s
      if Syncable.valid_uuid?(next_value)
        Universe.find_by(uuid: next_value.downcase)&.id || raise(Rejected.new('universe_not_found', 'No such universe.'))
      else
        next_value
      end
    else
      value.is_a?(Array) && field.field_type == 'tags' ? value : value.to_s
    end
  end

  # --- templates: categories and fields ---

  def upsert_category(uuid, data, _base_version)
    category = AttributeCategory.with_deleted.find_by(uuid: uuid)

    if category.nil?
      entity_class = PageWriter.content_class(data[:entity_type])
      raise Rejected.new('invalid', 'entity_type must be a page type, like "Character".') unless entity_class && entity_class.name.casecmp?(data[:entity_type].to_s)
      raise Rejected.new('invalid', 'A category needs a label.') if data[:label].blank?

      category = AttributeCategory.create!(
        user:        user,
        entity_type: entity_class.content_name,
        label:       data[:label].to_s,
        icon:        data[:icon].presence,
        description: data[:description].presence,
        hidden:      ActiveModel::Type::Boolean.new.cast(data[:hidden]) || false,
        uuid:        uuid
      )
    else
      raise PageWriter::Forbidden, 'You can only change your own templates.' unless category.user_id == user.id
      raise Rejected.new('deleted', 'This category was deleted.', record: category) if category.deleted?

      updates = data.slice(:label, :icon, :description).transform_values(&:to_s)
      updates[:hidden] = ActiveModel::Type::Boolean.new.cast(data[:hidden]) || false if data.key?(:hidden)
      category.update!(updates) if updates.any?
    end

    category.insert_at(data[:position].to_i) if data[:position].present? && data[:position].to_i != category.position
    applied(category.reload)
  end

  def delete_category(uuid, _data, _base_version)
    category = AttributeCategory.with_deleted.find_by(uuid: uuid)
    return { status: 'applied', uuid: uuid } if category.nil?
    raise PageWriter::Forbidden, 'You can only change your own templates.' unless category.user_id == user.id
    raise Rejected.new('forbidden', 'Template categories can only be deleted on the website or in the Notebook.ai app.') unless credential.can_delete?

    if category.attribute_fields.where(field_type: AttributeField::UNDELETEABLE_FIELD_TYPES).exists?
      raise Rejected.new('forbidden', "This category holds the page's name, universe or tags field, so it can't be deleted. Hide it instead.")
    end

    category.destroy unless category.deleted?
    applied(AttributeCategory.with_deleted.find(category.id))
  end

  def upsert_field(uuid, data, _base_version)
    field = AttributeField.with_deleted.find_by(uuid: uuid)
    category = data[:category_uuid].present? ? AttributeCategory.find_by(uuid: data[:category_uuid].to_s.downcase) : nil
    if data[:category_uuid].present? && (category.nil? || category.user_id != user.id)
      raise Rejected.new('category_not_found', 'No such category in your templates.')
    end

    if field.nil?
      raise Rejected.new('invalid', 'A new field needs a category_uuid.') if category.nil?
      raise Rejected.new('invalid', 'A field needs a label.') if data[:label].blank?

      field_type = data[:field_type].presence || 'text_area'
      raise Rejected.new('invalid', "field_type must be one of: #{CREATABLE_FIELD_TYPES.join(', ')}.") unless CREATABLE_FIELD_TYPES.include?(field_type)

      field = AttributeField.create!(
        user:                 user,
        attribute_category:   category,
        label:                data[:label].to_s,
        field_type:           field_type,
        field_options:        field_options_param(data),
        description:          data[:description].presence,
        hidden:               ActiveModel::Type::Boolean.new.cast(data[:hidden]) || false,
        migrated_from_legacy: true,
        uuid:                 uuid
      )
    else
      raise PageWriter::Forbidden, 'You can only change your own templates.' unless field.user_id == user.id
      raise Rejected.new('deleted', 'This field was deleted.', record: field) if field.deleted?

      updates = data.slice(:label, :description).transform_values(&:to_s)
      updates[:hidden]                = ActiveModel::Type::Boolean.new.cast(data[:hidden]) || false if data.key?(:hidden)
      updates[:field_options]         = field_options_param(data, field.field_options) if data.key?(:field_options)
      updates[:attribute_category_id] = category.id if category && category.entity_type == field.attribute_category&.entity_type
      updates[:migrated_from_legacy]  = true
      field.update!(updates)
    end

    field.insert_at(data[:position].to_i) if data[:position].present? && data[:position].to_i != field.position
    applied(field.reload)
  end

  def delete_field(uuid, _data, _base_version)
    field = AttributeField.with_deleted.find_by(uuid: uuid)
    return { status: 'applied', uuid: uuid } if field.nil?
    raise PageWriter::Forbidden, 'You can only change your own templates.' unless field.user_id == user.id
    raise Rejected.new('forbidden', 'Template fields can only be deleted on the website or in the Notebook.ai app.') unless credential.can_delete?
    raise Rejected.new('forbidden', "The #{field.field_type} field can't be deleted. Hide it instead.") if AttributeField::UNDELETEABLE_FIELD_TYPES.include?(field.field_type)

    unless field.deleted?
      category = field.attribute_category
      field.destroy
      # As on the website, a category left with no fields goes too
      category.destroy if category && category.attribute_fields.empty?
    end
    applied(AttributeField.with_deleted.find(field.id))
  end

  # The options the website's template editor sets: linkable_types (link fields), input_size
  # (text fields: small / medium / large) and display_style (link fields: tags / list / cards).
  # A push changes only the options it names; the others are kept.
  FIELD_OPTION_VALUES = {
    'input_size'    => %w[small medium large],
    'display_style' => %w[tags list cards]
  }.freeze

  def field_options_param(data, current = {})
    options = data[:field_options].respond_to?(:to_h) ? data[:field_options].to_h.transform_keys(&:to_s) : {}
    merged  = (current.is_a?(Hash) ? current : {}).transform_keys(&:to_s)
    if options.key?('linkable_types')
      merged['linkable_types'] = Array(options['linkable_types']).map(&:to_s).select { |type| PageWriter.content_class(type)&.name == type }
    end
    FIELD_OPTION_VALUES.each do |key, allowed|
      next unless options.key?(key)

      value = options[key].to_s
      raise Rejected.new('invalid', "#{key} must be one of: #{allowed.join(', ')}.") unless value.blank? || allowed.include?(value)

      value.blank? ? merged.delete(key) : merged[key] = value
    end
    merged
  end

  # --- writing: folders, documents, timelines, timeline events ---

  def upsert_folder(uuid, data, _base_version)
    folder = Folder.find_by(uuid: uuid)
    if folder
      raise PageWriter::Forbidden, 'You can only change your own folders.' unless folder.user_id == user.id
    else
      folder = Folder.new(user: user, uuid: uuid, context: 'Document')
    end

    folder.title = data[:title].to_s if data.key?(:title)
    if data.key?(:parent_folder_uuid) || data.key?(:parent_folder_id)
      parent = find_folder(data[:parent_folder_uuid], data[:parent_folder_id])
      raise Rejected.new('invalid', "A folder can't go inside itself.") if parent && folder_ancestor?(folder, parent)

      folder.parent_folder_id = parent&.id
    end
    folder.save!
    applied(folder.reload)
  end

  # Folders have no trash, so this deletes for good. Like the website, what was in the folder
  # moves up to its parent.
  def delete_folder(uuid, _data, _base_version)
    folder = Folder.find_by(uuid: uuid)
    return { status: 'applied', uuid: uuid } if folder.nil?
    raise PageWriter::Forbidden, 'You can only change your own folders.' unless folder.user_id == user.id

    moved = Document.with_deleted.where(folder_id: folder.id).pluck(:id)
    Document.with_deleted.where(id: moved).update_all(folder_id: folder.parent_folder_id)
    SyncVersion.bump_all!(Document.with_deleted.where(id: moved))
    Folder.where(parent_folder_id: folder.id).find_each { |child| child.update!(parent_folder_id: folder.parent_folder_id) }
    folder.destroy!
    { status: 'applied', uuid: uuid }
  end

  def upsert_document(uuid, data, _base_version)
    document = Document.with_deleted.find_by(uuid: uuid)
    if document.nil?
      document = Document.new(user: user, uuid: uuid)
    else
      check_readable!(document)
      restore!(document, owner: document.user_id == user.id) if restoring?(document, data)
      raise Rejected.new('deleted', 'This document was deleted.', record: document) if document.deleted?
      raise PageWriter::Forbidden, "You don't have permission to edit that." unless document.updatable_by?(user)
    end

    # Restoring a revision on a device: keep the text it replaces (as the website's restore does),
    # and don't count the restored words as written today
    restoring   = data[:restored_from_revision].present? && document.persisted? && data.key?(:body)
    words_before = WordCountService.count(document.body) if restoring
    document.keep_current_version! if restoring

    %i[title body synopsis notes_text].each { |key| document[key] = data[key] if data.key?(key) }
    document.cached_word_count = WordCountService.count(document.body) if restoring
    document.status   = data[:status].to_s if data.key?(:status) && Document.statuses.key?(data[:status].to_s)
    document.favorite = ActiveModel::Type::Boolean.new.cast(data[:favorite]) || false if data.key?(:favorite)
    document.archived_at = (ActiveModel::Type::Boolean.new.cast(data[:archived]) ? (document.archived_at || Time.current) : nil) if data.key?(:archived)
    if data.key?(:folder_uuid) || data.key?(:folder_id)
      folder = find_folder(data[:folder_uuid], data[:folder_id])
      document.folder_id = folder&.id
    end
    assign_universe!(document, data)
    if data.key?(:privacy)
      privacy = data[:privacy].to_s
      raise Rejected.new('invalid', 'privacy must be "private" or "public". Set a password with PATCH /api/v1/documents/:id/password.') unless %w[private public].include?(privacy)

      if document.password_protected?
        document.remove_password_protection(privacy) || raise(ActiveRecord::RecordInvalid, document)
      else
        document.privacy = privacy
      end
    end

    # A dated change counts its words when it commits (Document#record_synced_edit!): restored words don't count
    Current.skip_word_counts = true if restoring && Current.edited_at
    document.save!
    document.discount_restored_words!(document.cached_word_count - words_before, word_count_now: document.cached_word_count) if restoring && !Current.edited_at
    SyncWriting.write_tags!(document, data[:tags], user) if data.key?(:tags)
    SyncWriting.write_document_links!(document, data[:linked_pages], user) if data.key?(:linked_pages)
    applied(fresh(document))
  end

  def delete_document(uuid, _data, _base_version)
    document = Document.with_deleted.find_by(uuid: uuid)
    return { status: 'applied', uuid: uuid } if document.nil?

    check_readable!(document)
    raise Rejected.new('forbidden', 'Documents can only be deleted on the website or in the Notebook.ai app.') unless credential.can_delete?
    raise PageWriter::Forbidden, "Only the document's owner can delete it." unless document.user_id == user.id

    document.destroy unless document.deleted?
    applied(Document.with_deleted.find(document.id))
  end

  # --- document revisions (made offline by the app; never pulled, never changed once made) ---

  def upsert_document_revision(uuid, data, _base_version)
    existing = DocumentRevision.with_deleted.find_by(uuid: uuid)
    if existing
      document = Document.with_deleted.find_by(id: existing.document_id)
      raise Rejected.new('document_not_found', 'No such document.') unless document && document.updatable_by?(user)
      raise Rejected.new('deleted', 'This revision was deleted.', record: existing) if existing.deleted?

      return applied_revision(existing)
    end

    document = find_document(data[:document_uuid], data[:document_id])
    raise Rejected.new('document_not_found', 'No such document.') if document.nil?

    check_readable!(document)
    raise Rejected.new('deleted', 'This document was deleted.') if document.deleted?
    raise PageWriter::Forbidden, "You don't have permission to edit that." unless document.updatable_by?(user)
    raise Rejected.new('invalid', 'A revision needs its body.') unless data.key?(:body)

    kept_at  = sync_time(data[:kept_at]) || Time.current
    saved_at = sync_time(data[:saved_at]) || kept_at
    version  = { title: data[:title], body: data[:body].to_s, synopsis: data[:synopsis], notes_text: data[:notes_text] }

    # History never holds the same text twice in a row
    previous = document.document_revisions.where('created_at <= ?', kept_at).order(created_at: :desc, id: :desc).first
    return { status: 'applied', uuid: uuid, duplicate_of: previous.uuid } if previous && Document.same_text?(previous, version)

    revision = document.document_revisions.create!(
      version.merge(uuid: uuid, universe_id: document.universe_id, cached_word_count: WordCountService.count(version[:body]),
                    created_at: kept_at, updated_at: saved_at)
    )
    applied_revision(revision)
  end

  def delete_document_revision(uuid, _data, _base_version)
    revision = DocumentRevision.with_deleted.find_by(uuid: uuid)
    return { status: 'applied', uuid: uuid } if revision.nil?

    document = Document.with_deleted.find_by(id: revision.document_id)
    raise Rejected.new('forbidden', "You don't have permission to delete that.") unless document&.updatable_by?(user)

    revision.destroy unless revision.deleted?
    applied_revision(DocumentRevision.with_deleted.find(revision.id))
  end

  def upsert_timeline(uuid, data, _base_version)
    timeline = Timeline.with_deleted.find_by(uuid: uuid)
    if timeline.nil?
      raise PageWriter::Forbidden, 'Creating timelines needs a Premium account.' unless user.can_create?(Timeline)

      # The app sends the new timeline's first event itself
      timeline = Timeline.new(user: user, uuid: uuid, skip_first_event: true)
    else
      check_readable!(timeline)
      restore!(timeline, owner: timeline.user_id == user.id) if restoring?(timeline, data)
      raise Rejected.new('deleted', 'This timeline was deleted.', record: timeline) if timeline.deleted?
      raise PageWriter::Forbidden, "You don't have permission to edit that." unless timeline.updatable_by?(user)
    end

    %i[name subtitle description notes private_notes].each { |key| timeline[key] = data[key] if data.key?(key) }
    timeline.favorite    = ActiveModel::Type::Boolean.new.cast(data[:favorite]) || false if data.key?(:favorite)
    timeline.archived_at = (ActiveModel::Type::Boolean.new.cast(data[:archived]) ? (timeline.archived_at || Time.current) : nil) if data.key?(:archived)
    assign_universe!(timeline, data)
    if data.key?(:privacy)
      raise PageWriter::Forbidden, "Only the timeline's owner can change its privacy." unless timeline.user_id == user.id
      raise Rejected.new('invalid', 'privacy must be "private" or "public".') unless %w[private public].include?(data[:privacy].to_s)

      timeline.privacy = data[:privacy].to_s
    end

    timeline.save!
    SyncWriting.write_tags!(timeline, data[:tags], user) if data.key?(:tags)
    applied(timeline.reload)
  end

  def delete_timeline(uuid, _data, _base_version)
    timeline = Timeline.with_deleted.find_by(uuid: uuid)
    return { status: 'applied', uuid: uuid } if timeline.nil?

    check_readable!(timeline)
    raise Rejected.new('forbidden', 'Timelines can only be deleted on the website or in the Notebook.ai app.') unless credential.can_delete?
    raise PageWriter::Forbidden, "Only the timeline's owner can delete it." unless timeline.user_id == user.id

    timeline.destroy unless timeline.deleted?
    applied(Timeline.with_deleted.find(timeline.id))
  end

  def upsert_timeline_event(uuid, data, _base_version)
    event = TimelineEvent.with_deleted.find_by(uuid: uuid)
    if event.nil?
      timeline = find_timeline!(data[:timeline_uuid], data[:timeline_id])
      event = timeline.timeline_events.build(uuid: uuid)
    else
      timeline = Timeline.with_deleted.find_by(id: event.timeline_id)
      check_readable!(timeline)
      restore!(event, owner: timeline.updatable_by?(user)) if restoring?(event, data) && !timeline.deleted?
      raise Rejected.new('deleted', 'This event was deleted.', record: event) if event.deleted?
    end
    raise Rejected.new('deleted', 'The timeline was deleted.', record: timeline) if timeline.deleted?
    raise PageWriter::Forbidden, "You don't have permission to edit that." unless timeline.updatable_by?(user)

    %i[title time_label end_time_label description notes private_notes].each { |key| event[key] = data[key] if data.key?(key) }
    event.event_type       = data[:event_type].to_s if data.key?(:event_type)
    event.importance_level = data[:importance_level].to_s if data[:importance_level].present?
    event.status           = data[:status].to_s if data[:status].present?
    event.save!
    event.insert_at(data[:position].to_i) if data[:position].present? && data[:position].to_i != event.position

    SyncWriting.write_tags!(event, data[:tags], user) if data.key?(:tags)
    SyncWriting.write_event_links!(event, data[:linked_pages], user) if data.key?(:linked_pages)
    applied(fresh(event))
  end

  # Moves the event to the trash, as on the website
  def delete_timeline_event(uuid, _data, _base_version)
    event = TimelineEvent.with_deleted.find_by(uuid: uuid)
    return { status: 'applied', uuid: uuid } if event.nil?

    timeline = Timeline.with_deleted.find_by(id: event.timeline_id)
    check_readable!(timeline)
    raise PageWriter::Forbidden, "You don't have permission to edit that." unless timeline.updatable_by?(user)

    event.destroy unless event.deleted?
    applied(TimelineEvent.with_deleted.find(event.id))
  end

  # --- books and their chapters ---
  #
  # Like the website's book pages, only a book's owner changes it or its chapters; collaborators
  # on its universe see it.

  def upsert_book(uuid, data, _base_version)
    book = Book.with_deleted.find_by(uuid: uuid)
    if book.nil?
      raise PageWriter::Forbidden, "You can't create books." unless BookAuthorizer.creatable_by?(user)

      book = Book.new(user: user, uuid: uuid)
    else
      check_readable!(book)
      restore!(book, owner: book.user_id == user.id) if restoring?(book, data)
      raise Rejected.new('deleted', 'This book was deleted.', record: book) if book.deleted?
      raise PageWriter::Forbidden, "Only the book's owner can change it." unless book.user_id == user.id
    end

    %i[name subtitle description blurb].each { |key| book[key] = data[key] if data.key?(key) }
    book.name = 'Untitled book' if book.name.blank?
    if data.key?(:status)
      raise Rejected.new('invalid', "status must be one of: #{Book.statuses.keys.join(', ')}.") unless Book.statuses.key?(data[:status].to_s)

      book.status = data[:status].to_s
    end
    book.favorite    = ActiveModel::Type::Boolean.new.cast(data[:favorite]) || false if data.key?(:favorite)
    book.archived_at = (ActiveModel::Type::Boolean.new.cast(data[:archived]) ? (book.archived_at || Time.current) : nil) if data.key?(:archived)
    assign_universe!(book, data)
    if data.key?(:privacy)
      raise Rejected.new('invalid', 'privacy must be "private" or "public".') unless %w[private public].include?(data[:privacy].to_s)

      book.privacy = data[:privacy].to_s
    end

    book.save!
    SyncWriting.write_tags!(book, data[:tags], user) if data.key?(:tags)
    applied(fresh(book))
  end

  def delete_book(uuid, _data, _base_version)
    book = Book.with_deleted.find_by(uuid: uuid)
    return { status: 'applied', uuid: uuid } if book.nil?

    check_readable!(book)
    raise Rejected.new('forbidden', 'Books can only be deleted on the website or in the Notebook.ai app.') unless credential.can_delete?
    raise PageWriter::Forbidden, "Only the book's owner can delete it." unless book.user_id == user.id

    book.destroy unless book.deleted?
    applied(Book.with_deleted.find(book.id))
  end

  # Adds a document to a book as a chapter, or moves a chapter (position, 1-based)
  def upsert_book_document(uuid, data, _base_version)
    row = BookDocument.find_by(uuid: uuid)
    if row.nil?
      book = find_book!(data[:book_uuid], data[:book_id])
      raise Rejected.new('deleted', 'The book was deleted.', record: book) if book.deleted?
      raise PageWriter::Forbidden, "Only the book's owner can change its chapters." unless book.user_id == user.id

      document = find_document(data[:document_uuid], data[:document_id])
      raise Rejected.new('document_not_found', 'No such document.') unless document && !document.deleted?
      raise PageWriter::Forbidden, 'You can only add your own documents to a book.' unless document.user_id == user.id

      existing = book.book_documents.find_by(document_id: document.id)
      raise Rejected.new('duplicate', 'That document is already in this book.', record: existing) if existing

      row = book.book_documents.create!(uuid: uuid, document: document)
    else
      book = Book.with_deleted.find_by(id: row.book_id)
      check_readable!(book)
      raise Rejected.new('deleted', 'The book was deleted.', record: book) if book.deleted?
      raise PageWriter::Forbidden, "Only the book's owner can change its chapters." unless book.user_id == user.id
    end

    row.insert_at(data[:position].to_i) if data[:position].present? && data[:position].to_i.positive? && data[:position].to_i != row.position
    applied(row.reload)
  end

  # Takes a chapter out of its book (the document itself stays)
  def delete_book_document(uuid, _data, _base_version)
    row = BookDocument.find_by(uuid: uuid)
    return { status: 'applied', uuid: uuid } if row.nil?

    book = Book.with_deleted.find_by(id: row.book_id)
    check_readable!(book) if book
    raise PageWriter::Forbidden, "Only the book's owner can change its chapters." unless book.nil? || book.user_id == user.id

    row.destroy
    { status: 'applied', uuid: uuid }
  end

  def find_book!(book_uuid, book_id)
    book = book_uuid.present? ? Book.with_deleted.find_by(uuid: book_uuid.to_s.downcase) : Book.with_deleted.find_by(id: book_id.to_i)
    raise Rejected.new('page_not_found', 'No such book.') unless book

    check_readable!(book)
    book
  end

  # --- writing goals and the words-written ledger (always the person's own) ---

  GOAL_FIELDS = %i[title target_word_count start_date end_date].freeze

  def upsert_writing_goal(uuid, data, _base_version)
    goal = WritingGoal.find_by(uuid: uuid)
    if goal.nil?
      goal = user.writing_goals.build(uuid: uuid)
    elsif goal.user_id != user.id
      raise Rejected.new('not_found', 'No such writing goal.')
    end

    GOAL_FIELDS.each { |key| goal[key] = data[key] if data.key?(key) }
    goal.active   = ActiveModel::Type::Boolean.new.cast(data[:active]) ? true : false if data.key?(:active)
    goal.archived = ActiveModel::Type::Boolean.new.cast(data[:archived]) ? true : false if data.key?(:archived)
    goal.completed_at = sync_time(data[:completed_at]) if data.key?(:completed_at)
    goal.save!
    applied(goal.reload)
  end

  # Goals have no trash on the website: deleting one is permanent (devices get a tombstone)
  def delete_writing_goal(uuid, _data, _base_version)
    goal = WritingGoal.find_by(uuid: uuid)
    return { status: 'applied', uuid: uuid } if goal.nil?
    raise Rejected.new('not_found', 'No such writing goal.') unless goal.user_id == user.id

    goal.destroy!
    { status: 'applied', uuid: uuid }
  end

  # Without entity_uuid: a manual adjustment (words added or removed by hand on for_date), as on the
  # website's word count log. With entity_uuid: words the app counted before the account was linked,
  # for a page, document, timeline event or book on for_date; merged with any row the server already
  # has for that day, keeping whichever credits more.
  def upsert_word_count(uuid, data, _base_version)
    row = WordCountUpdate.find_by(uuid: uuid)
    if row
      raise Rejected.new('not_found', 'No such word count.') unless row.user_id == user.id

      row.for_date   = parse_sync_date!(data[:for_date]) if data.key?(:for_date)
      row.word_count = data[:word_count].to_i if data.key?(:word_count)
      row.save!
      return applied(fresh(row))
    end

    for_date = parse_sync_date!(data[:for_date])
    return import_word_count(uuid, data, for_date) if data[:entity_uuid].present?

    row = user.word_count_updates.build(uuid: uuid, entity_type: WordCountUpdate::MANUAL_ADJUSTMENT, for_date: for_date, word_count: data[:word_count].to_i)
    attempts = 0
    begin
      # Each adjustment has its own random entity_id, so several fit on one day (see WordCountUpdatesController)
      row.entity_id = SecureRandom.random_number(2_000_000_000) + 1
      ActiveRecord::Base.transaction(requires_new: true) { row.save! }
    rescue ActiveRecord::RecordNotUnique
      attempts += 1
      retry if attempts < 3
      raise
    end
    applied(row.reload)
  end

  def import_word_count(uuid, data, for_date)
    klass = word_count_entity_class(data[:entity_type])
    raise Rejected.new('invalid', "entity_type must be a page type, Document, TimelineEvent or Book.") unless klass

    entity = klass.respond_to?(:with_deleted) ? klass.with_deleted.find_by(uuid: data[:entity_uuid].to_s.downcase) : klass.find_by(uuid: data[:entity_uuid].to_s.downcase)
    raise Rejected.new('page_not_found', 'No such page.') if entity.nil?

    readable = entity.is_a?(TimelineEvent) ? Timeline.with_deleted.find_by(id: entity.timeline_id) : entity
    raise Rejected.new('page_not_found', 'No such page.') if readable.nil?

    PageWriter.content_class(readable.class.name) == readable.class ? check_page_readable!(readable) : check_readable!(readable)

    words    = data[:word_count].to_i - data[:starting_count].to_i
    existing = WordCountUpdate.find_by(entity: entity, user_id: user.id, for_date: for_date)
    if existing
      if words > existing.counted_words
        existing.update!(starting_word_count: existing.word_count.to_i - words)
      end
      result = applied(existing.reload)
      result[:client_uuid] = uuid
      return result
    end

    row = WordCountUpdate.create!(uuid: uuid, user: user, entity: entity, for_date: for_date,
                                  starting_word_count: data[:starting_count].to_i, word_count: data[:word_count].to_i)
    applied(row)
  end

  def delete_word_count(uuid, _data, _base_version)
    row = WordCountUpdate.find_by(uuid: uuid)
    return { status: 'applied', uuid: uuid } if row.nil?
    raise Rejected.new('not_found', 'No such word count.') unless row.user_id == user.id

    row.destroy!
    { status: 'applied', uuid: uuid }
  end

  def word_count_entity_class(type)
    PageWriter.content_class(type).then { |klass| klass if klass&.name == type.to_s } ||
      [Document, TimelineEvent, Book].detect { |klass| klass.name == type.to_s }
  end

  def parse_sync_date!(value)
    Date.iso8601(value.to_s)
  rescue ArgumentError
    raise Rejected.new('invalid', 'for_date must be a date like 2026-12-20.')
  end

  # --- images (gallery uploads and saved Basil images) ---
  #
  # A new image is created by uploading its file (POST /api/v1/images), not by push. Push
  # changes its order, covers, framing, notes and privacy, or deletes it.

  def upsert_image(uuid, data, _base_version)
    image = find_image!(uuid)
    raise Rejected.new('deleted', 'This image was deleted.', record: image) if image.try(:deleted_at).present?

    owner = image_owner!(image)
    image.notes   = data[:notes].to_s if data.key?(:notes)
    image.privacy = (%w[public private].include?(data[:privacy].to_s) ? data[:privacy].to_s : 'public') if data.key?(:privacy) && image.is_a?(ImageUpload)
    image.focal_x = data[:focal_x] if data.key?(:focal_x)
    image.focal_y = data[:focal_y] if data.key?(:focal_y)
    image.crops   = SyncImages.merged_crops(image, data[:crops]) if data[:crops].is_a?(Hash)
    image.save!
    changes = GalleryActivity.changes_from(image)
    GalleryActivity.record!(owner, user: user, action: :image_updated, image: image, changes: changes) if changes.any?

    apply_image_covers!(image, owner, data)
    SyncImages.move!(image, data[:position]) if data[:position].present? && data[:position].to_i != image.reload.position

    applied(image.reload)
  end

  def delete_image(uuid, _data, _base_version)
    image = ImageUpload.find_by(uuid: uuid) || BasilCommission.with_deleted.find_by(uuid: uuid)
    return { status: 'applied', uuid: uuid } if image.nil? || image.try(:deleted_at).present?

    raise Rejected.new('forbidden', 'Images can only be deleted on the website or in the Notebook.ai app.') unless credential.can_delete?

    owner = image_owner!(image)
    image.destroy!
    GalleryActivity.record!(owner, user: user, action: :image_removed, image: image)
    SyncImages.bump_gallery!(owner)

    # Uploads are gone for good (devices get a tombstone); Basil images are soft-deleted
    image.is_a?(BasilCommission) ? applied(BasilCommission.with_deleted.find(image.id)) : { status: 'applied', uuid: uuid }
  end

  def find_image!(uuid)
    image = ImageUpload.find_by(uuid: uuid) || BasilCommission.with_deleted.where.not(saved_at: nil).find_by(uuid: uuid)
    raise Rejected.new('image_not_found', 'No such image. Upload its file first with POST /api/v1/images.') unless image

    image
  end

  # The page the image is on, after checking the user may manage its gallery
  def image_owner!(image)
    owner = image.sync_owner
    raise Rejected.new('page_not_found', 'No such page.') unless owner && SyncableImage.owner_class(owner.class.name)

    check_readable!(owner)
    raise Rejected.new('deleted', 'The page this image is on was deleted.', record: image) if owner.try(:deleted?)
    raise PageWriter::Forbidden, "You don't have permission to change this page's images." unless ContentImageAuthorization.can_manage?(user, owner)
    raise PageWriter::Forbidden, "This connection can't change that page." if owner.respond_to?(:universe_id) && !credential.covers?(owner)

    owner
  end

  # `pinned` (the default cover) and `cover_for` (the cover for particular shapes) work like
  # the website's cover buttons: taking a role clears it from the page's other images.
  def apply_image_covers!(image, owner, data)
    changed = false

    if data.key?(:pinned) && ActiveModel::Type::Boolean.new.cast(data[:pinned]) != (image.pinned == true)
      ContentCoverService.toggle!(image)
      changed = true
    end

    if data.key?(:cover_for)
      wanted = Array(data[:cover_for]).map(&:to_s).select { |key| ImagePresets.valid?(key) }.uniq
      current = image.reload.cover_for
      ((wanted - current) + (current - wanted)).each do |preset|
        ContentCoverService.toggle!(image, preset: preset)
        changed = true
      end
    end

    return unless changed

    GalleryActivity.record!(owner, user: user, action: :cover_changed, image: image, changes: { 'cover' => [nil, 'changed'] })
  end

  def find_folder(folder_uuid, folder_id)
    return nil if folder_uuid.blank? && folder_id.blank?

    folder = folder_uuid.present? ? Folder.find_by(uuid: folder_uuid.to_s.downcase) : Folder.find_by(id: folder_id.to_i)
    raise Rejected.new('folder_not_found', 'No such folder.') unless folder && folder.user_id == user.id

    folder
  end

  def folder_ancestor?(folder, candidate)
    seen = Set.new
    while candidate && seen.add?(candidate.id)
      return true if folder.persisted? && candidate.id == folder.id

      candidate = candidate.parent_folder
    end
    false
  end

  def find_document(document_uuid, document_id)
    if document_uuid.present?
      Document.with_deleted.find_by(uuid: document_uuid.to_s.downcase)
    elsif document_id.present?
      Document.with_deleted.find_by(id: document_id.to_i)
    end
  end

  # A time a device sent, never in the future
  def sync_time(value)
    time = Time.zone.parse(value.to_s) if value.present?
    time && [time, Time.current].min
  rescue ArgumentError
    nil
  end

  def find_timeline!(timeline_uuid, timeline_id)
    timeline = timeline_uuid.present? ? Timeline.with_deleted.find_by(uuid: timeline_uuid.to_s.downcase) : Timeline.with_deleted.find_by(id: timeline_id.to_i)
    raise Rejected.new('page_not_found', 'No such timeline.') unless timeline

    check_readable!(timeline)
    timeline
  end

  # Documents and timelines keep their universe in a column (no universe field)
  def assign_universe!(record, data)
    return unless data.key?(:universe_uuid) || data.key?(:universe_id)

    universe_id = resolve_universe_id(data)
    return if universe_id == record.universe_id

    if record.persisted? && record.user_id != user.id
      raise PageWriter::Forbidden, "Only the owner can move this to another universe."
    end
    raise PageWriter::Forbidden, "You can only use your own universes and ones you contribute to." unless record.can_move_to_universe?(universe_id)
    raise PageWriter::Forbidden, "This connection can't use that universe." unless credential.covers_universe_id?(universe_id)

    record.universe_id = universe_id
  end

  def check_readable!(record)
    return if record.user_id == user.id
    return if !record.deleted? && record.readable_by?(user)
    return if record.deleted? && universe_accessible?(record)

    raise Rejected.new('page_not_found', 'No such page.')
  end

  # --- helpers ---

  def page_class!(type)
    klass = PageWriter.content_class(type)
    raise Rejected.new('invalid', "Unknown page type \"#{type}\".") unless klass && klass.name == type.to_s

    klass
  end

  def find_page!(type, uuid)
    klass = page_class!(type)
    page  = klass.with_deleted.find_by(uuid: uuid.to_s.downcase)
    raise Rejected.new('page_not_found', "No #{type} with uuid #{uuid}.") if page.nil?

    check_page_readable!(page)
    page
  end

  def check_page_readable!(page)
    return if page.user_id == user.id && credential.covers?(page)
    return if !page.deleted? && page.readable_by?(user) && credential.covers?(page)
    return if page.deleted? && universe_accessible?(page)

    raise Rejected.new('page_not_found', 'No such page.')
  end

  def universe_accessible?(page)
    universe_id = page.is_a?(Universe) ? page.id : page.try(:universe_id)
    universe_id.present? && (Universe.with_deleted.where(id: universe_id, user_id: user.id).exists? || Contributor.where(universe_id: universe_id, user_id: user.id).exists?)
  end

  def resolve_universe_id(data)
    if data[:universe_uuid].present?
      universe = Universe.find_by(uuid: data[:universe_uuid].to_s.downcase)
      raise Rejected.new('universe_not_found', 'No such universe.') unless universe

      universe.id
    elsif data[:universe_id].present?
      data[:universe_id].to_i
    end
  end

  # A fresh copy of a saved row, for the result. Not reload: that clears the row's saved changes,
  # which its after_commit callbacks (word counts, revisions) still need when the mutation commits.
  def fresh(record)
    (record.class.respond_to?(:with_deleted) ? record.class.with_deleted : record.class.unscoped).find(record.id)
  end

  def applied(record)
    { status: 'applied', uuid: record.uuid, version: record.sync_version, record: serialize(record) }
  end

  def applied_revision(revision)
    { status: 'applied', uuid: revision.uuid, version: nil, record: SyncWriting.serialize_revisions([revision]).first }
  end

  def rejected(mutation_id, error)
    {
      id:      mutation_id,
      status:  'rejected',
      code:    error.code,
      message: error.message,
      record:  error.record && serialize(error.record)
    }.compact.as_json
  end

  def serialize(record)
    case record
    when Document      then SyncWriting.serialize_documents([record]).first
    when DocumentRevision then SyncWriting.serialize_revisions([record]).first
    when Folder        then SyncWriting.serialize_folders([record]).first
    when Timeline      then SyncWriting.serialize_timelines([record]).first
    when TimelineEvent then SyncWriting.serialize_timeline_events([record]).first
    when Book          then SyncWriting.serialize_books([record]).first
    when BookDocument  then SyncWriting.serialize_book_documents([record]).first
    when ImageUpload, BasilCommission then SyncImages.serialize([record]).first
    when WritingGoal   then SyncSerializer.writing_goal(record)
    when WordCountUpdate then SyncSerializer.word_counts([record]).first
    when AttributeCategory then SyncSerializer.category(record)
    when AttributeField
      SyncSerializer.field(record, category_uuid: SyncBackfill.uuids_for(AttributeCategory, [record.attribute_category_id])[record.attribute_category_id])
    when Attribute
      page_uuid  = SyncBackfill.uuids_for(record.entity_type.constantize, [record.entity_id])[record.entity_id]
      field_uuid = SyncBackfill.uuids_for(AttributeField, [record.attribute_field_id])[record.attribute_field_id]
      SyncSerializer.value(record, page_uuid: page_uuid, field_uuid: field_uuid)
    else
      universe_id = record.is_a?(Universe) ? nil : record.try(:universe_id)
      SyncSerializer.page(record, universe_uuid: SyncBackfill.uuids_for(Universe, [universe_id])[universe_id])
    end
  end
end
