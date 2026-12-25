class BookDocument < ApplicationRecord
  acts_as_list scope: :book_id

  belongs_to :book, touch: true
  belongs_to :document

  validates :document_id, uniqueness: { scope: :book_id, message: 'is already in this book' }

  # A book's chapter list syncs to the mobile app (see docs/mobile_sync.md, "Books"). Removing a
  # chapter deletes the row, so devices get a tombstone.
  include Syncable
  sync_list_siblings :book_id
  after_destroy :record_sync_tombstones_for_hard_delete
end
