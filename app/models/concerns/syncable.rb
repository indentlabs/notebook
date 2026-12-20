require 'active_support/concern'

# Rows the mobile app syncs offline (see docs/mobile_sync.md). Gives each row a `uuid` (a
# device may supply its own when it creates the row offline) and bumps `sync_version` on
# every insert, update, soft delete and restore.
#
# Writes that skip callbacks (update_all, update_column, delete_all) don't bump the version,
# so devices won't see them until the row changes again. Use SyncVersion.bump_all! after
# bulk updates to synced rows.
module Syncable
  extend ActiveSupport::Concern

  COLUMNS = %w[uuid sync_version].freeze
  UUID_FORMAT = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/

  included do
    before_save :assign_sync_columns
    after_destroy :bump_sync_version_after_soft_delete
    after_restore :bump_sync_version_without_callbacks if respond_to?(:after_restore)
    after_real_destroy :record_sync_tombstones_for_hard_delete if respond_to?(:after_real_destroy)
    after_update :record_sync_tombstones_for_move, if: -> { has_attribute?(:universe_id) && saved_change_to_universe_id? }

    validates :uuid, format: { with: UUID_FORMAT }, allow_nil: true
  end

  class_methods do
    # acts_as_list renumbers the other rows in a list with update_all, which skips callbacks.
    # Give those rows new versions too, so devices see the new order.
    def sync_list_siblings(*scope_columns)
      after_save    { bump_sync_list_siblings(scope_columns) if saved_change_to_position? || scope_columns.any? { |column| saved_change_to_attribute?(column) } }
      after_destroy { bump_sync_list_siblings(scope_columns) }
    end
  end

  def self.valid_uuid?(value)
    value.to_s.match?(UUID_FORMAT)
  end

  # Writes a new version without running callbacks. Works on soft-deleted rows too, which
  # update_columns refuses.
  def bump_sync_version_without_callbacks
    return if id.nil?

    version = SyncVersion.next
    self.class.unscoped.where(id: id).update_all(sync_version: version)
    self[:sync_version] = version
    clear_attribute_change(:sync_version)
  end

  # The collection a device files this row under
  def sync_collection
    case self
    when AttributeCategory then 'categories'
    when AttributeField    then 'fields'
    when Attribute         then 'values'
    when Document          then 'documents'
    when Timeline          then 'timelines'
    when TimelineEvent     then 'timeline_events'
    when Book              then 'books'
    when BookDocument      then 'book_documents'
    when Folder            then 'folders'
    when WritingGoal       then 'writing_goals'
    when WordCountUpdate   then 'word_counts'
    else                        'pages'
    end
  end

  # Users whose devices may hold this row
  def sync_audience_ids
    case self
    when Attribute
      entity = entity_type.safe_constantize&.with_deleted&.find_by(id: entity_id)
      entity ? entity.sync_audience_ids : [user_id]
    when AttributeCategory, AttributeField, Folder, WritingGoal, WordCountUpdate
      [user_id]
    when TimelineEvent
      timeline = Timeline.with_deleted.find_by(id: timeline_id)
      timeline ? timeline.sync_audience_ids : []
    when BookDocument
      book = Book.with_deleted.find_by(id: book_id)
      book ? book.sync_audience_ids : []
    when Universe
      [user_id] + SyncTombstone.universe_viewer_ids(id)
    else
      [user_id] + SyncTombstone.universe_viewer_ids(try(:universe_id))
    end.compact.uniq
  end

  # Tells devices to drop this row for good
  def record_sync_tombstones_for_hard_delete
    SyncTombstone.record!(user_ids: sync_audience_ids, record: self, collection: sync_collection, reason: 'deleted')
  end

  private

  def bump_sync_list_siblings(scope_columns)
    scopes = [scope_columns.index_with { |column| self[column] }]
    scope_columns.each do |column|
      next unless saved_change_to_attribute?(column)

      scopes << scope_columns.index_with { |c| c == column ? attribute_before_last_save(c) : self[c] }
    end

    scopes.uniq.each do |conditions|
      siblings = self.class.unscoped.where(conditions).where.not(id: id)
      siblings = siblings.where(deleted_at: nil) if self.class.column_names.include?('deleted_at')
      SyncVersion.bump_all!(siblings)
    end
  end

  # Contributors of the old universe who can't see the new one lose this page
  def record_sync_tombstones_for_move
    old_universe_id, new_universe_id = saved_change_to_universe_id
    losing = SyncTombstone.universe_viewer_ids(old_universe_id) - SyncTombstone.universe_viewer_ids(new_universe_id) - [user_id]
    SyncTombstone.record!(user_ids: losing, record: self, collection: sync_collection, reason: 'moved') if losing.any?
  end

  def assign_sync_columns
    self.uuid = uuid.blank? ? SecureRandom.uuid : uuid.downcase
    self.sync_version = SyncVersion.next if new_record? || has_changes_to_save?
  end

  # Paranoia's soft delete writes deleted_at with update_columns, which skips save callbacks
  def bump_sync_version_after_soft_delete
    # really_destroy! runs these callbacks too, on a frozen record; its tombstone covers it
    bump_sync_version_without_callbacks if paranoia_soft_deleted? && !frozen?
  end

  def paranoia_soft_deleted?
    respond_to?(:paranoia_destroyed?) && paranoia_destroyed?
  end
end
