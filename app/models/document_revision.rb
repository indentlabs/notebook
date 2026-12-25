class DocumentRevision < ApplicationRecord
  acts_as_paranoid

  belongs_to :document

  # Offline apps make revisions with their own uuid (see docs/mobile_sync.md, "Document revisions")
  validates :uuid, format: { with: Syncable::UUID_FORMAT }, allow_nil: true
  before_create { self.uuid ||= SecureRandom.uuid }

  # Devices that kept this revision drop it when it's deleted anywhere
  after_destroy :record_sync_tombstones

  # Revisions without their text, for lists (the text is only sent for one revision at a time)
  scope :without_text, -> { select(column_names.excluding('body', 'synopsis', 'notes_text').map { |column| "document_revisions.#{column}" }) }

  def user
    document.user
  end

  # Rows from before revisions had uuids get one the first time they're listed
  def self.ensure_uuids!(revisions)
    revisions.each do |revision|
      next if revision.uuid.present?

      revision.uuid = SecureRandom.uuid
      revision.update_column(:uuid, revision.uuid)
    end
  end

  def sync_collection
    'document_revisions'
  end

  private

  def record_sync_tombstones
    owner = Document.with_deleted.find_by(id: document_id)
    SyncTombstone.record!(user_ids: owner ? owner.sync_audience_ids : [], record: self, collection: sync_collection, reason: 'deleted')
  rescue StandardError => e
    Rails.logger.warn "Could not record a sync tombstone for DocumentRevision #{id}: #{e.class}: #{e.message}"
  end
end
