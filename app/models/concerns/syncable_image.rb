require 'active_support/concern'

# Gallery images (uploads and saved Basil images) sync to the mobile app as the `images`
# collection (see docs/mobile_sync.md). On top of Syncable, an image belongs to whoever can see
# the page, document or timeline it's on, and deleting one tells their devices to drop it.
module SyncableImage
  extend ActiveSupport::Concern

  # What an image can sit on and still sync: every page type, documents and timelines.
  # Books aren't synced yet, so their images aren't either.
  def self.owner_classes
    Rails.application.config.content_types[:all] + [Document, Timeline]
  end

  def self.owner_class(type)
    owner_classes.detect { |klass| klass.name == type.to_s }
  end

  # Include after Syncable, so these methods win over Syncable's.
  included do
    raise ArgumentError, "#{name} must include Syncable before SyncableImage" unless include?(Syncable)

    # Uploads are deleted for good; Basil images are soft-deleted, which syncs as deleted_at,
    # and Syncable records the tombstone when one is really destroyed.
    after_destroy :record_sync_tombstones_for_hard_delete, unless: -> { respond_to?(:paranoia_destroyed?) }
  end

  # The page, document or timeline this image is on
  def sync_owner
    is_a?(ImageUpload) ? content : entity
  end

  def sync_owner_type
    is_a?(ImageUpload) ? content_type : entity_type
  end

  def sync_owner_id
    is_a?(ImageUpload) ? content_id : entity_id
  end

  def sync_collection
    'images'
  end

  def sync_audience_ids
    klass = SyncableImage.owner_class(sync_owner_type)
    owner = klass&.with_deleted&.find_by(id: sync_owner_id)
    owner ? owner.sync_audience_ids : [user_id].compact
  end
end
