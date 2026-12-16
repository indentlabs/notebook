class Folder < ApplicationRecord
  include Syncable
  # Folders have no trash: deleting one is permanent, so devices get a tombstone
  after_destroy :record_sync_tombstones_for_hard_delete

  has_many :documents

  belongs_to :parent_folder, optional: true, class_name: Folder.name, foreign_key: :parent_folder_id
  belongs_to :user

  before_validation :set_default_title

  private

  def set_default_title
    self.title = "Unnamed Folder" if title.blank?
  end

  public

  def child_folders
    Folder.where(user: self.user, context: self.context, parent_folder_id: self.id)
  end

  def self.color
    'bg-blue-600'
  end

  def self.hex_color
    '#0000ff'
  end

  def self.text_color
    'text-blue-600'
  end

  def self.icon
    'folder'
  end

  def to_param
    self.id.to_s + '-' + PageTagService.slug_for(self.title)
  end
end
