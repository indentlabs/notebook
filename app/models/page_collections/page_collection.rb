class PageCollection < ApplicationRecord
  acts_as_paranoid
  
  belongs_to :user

  include RequiresConfirmedEmailToPublish

  has_many :page_collection_submissions, dependent: :destroy

  has_many :page_collection_followings, dependent: :destroy
  has_many :followers, through: :page_collection_followings, source: :user

  has_many :page_collection_reports, dependent: :destroy

  has_one_attached :header_image, dependent: :destroy
  validates :header_image, attached: false,
    content_type: {
      in: ['image/png', 'image/jpeg', 'image/gif'],
      message: 'must be a PNG, JPG, JPEG, or GIF'
    },
    dimension: { 
      width: { max: 2000 },
      height: { max: 2000 }, 
      message: 'must be smaller than 2000x2000 pixels'
    },
    size: { 
      less_than: 1024.kilobytes, 
      message: "can't be larger than 1MB"
    }
  
  validates :title, presence: true

  include Authority::Abilities
  self.authorizer_name = 'CollectionAuthorizer'

  def pending_submissions
    collectable_submissions.where(accepted_at: nil).order('submitted_at ASC')
  end

  def accepted_submissions
    collectable_submissions.where.not(accepted_at: nil).order('accepted_at DESC')
  end

  # Documents can't be submitted anymore, but older submissions could have slipped one in
  def collectable_submissions
    page_collection_submissions.where.not(content_type: Document.name)
  end

  def contributors
    User.where(id: accepted_submissions.pluck(:user_id) - [user.id])
  end

  def editor_picks_ordered
    accepted_submissions.editor_picks.order(:editor_pick_position).limit(6)
  end

  # The collection's own header: the cover_image URL column, else the
  # uploaded header image, else the generic placeholder.
  #
  # cover_image is a legacy column that nothing writes any more. Read it only
  # here; its name shadows the gallery API (HasImageUploads#cover_image).
  def header_image_url
    return cover_image if cover_image.present?
    return header_image if header_image.attached?

    ActionController::Base.helpers.asset_path("card-headers/#{self.class.name.downcase.pluralize}.webp")
  end

  # Whether header_image_url is the collection's own image rather than the
  # placeholder.
  def custom_header_image?
    cover_image.present? || header_image.attached?
  end

  def name
    title
  end

  def followed_by?(user)
    return false if user.nil?
    
    user.page_collection_followings.find_by(page_collection_id: self.id).present?
  end

  serialize :page_types, coder: LegacyYamlColumn.new(Array)

  def self.color
    'brown bg-brown-800'
  end

  def text_color
    PageCollection.text_color
  end

  def self.text_color
    'text-brown-800 brown-text'
  end

  def self.hex_color
    '#795548'
  end

  def self.icon
    'auto_stories'
  end

  def page_type
    'Collection'
  end
end
