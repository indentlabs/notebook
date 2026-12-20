class ImageUpload < ApplicationRecord
  include Authority::Abilities
  include HasImageFraming
  include HasCoverRoles
  include Syncable
  include SyncableImage

  belongs_to :user, optional: true
  belongs_to :content, polymorphic: true

  # Inherit user_id from parent content when created through nested attributes
  before_validation :inherit_user_id, on: :create
  
  def inherit_user_id
    self.user_id ||= content&.user_id
  end

  # Add scopes for image ordering
  scope :pinned, -> { where(pinned: true) }
  scope :ordered, -> { order(:position) }

  # Largest single file we'll store. The gallery shrinks big photos in the
  # browser before uploading, so this only stops oversized files sent by
  # other means from reaching ImageMagick and storage.
  MAX_FILE_SIZE_BYTES = 25_000_000

  # This is the old way we uploaded files -- now we're transitioning to ActiveStorage's has_one_attached
  # The large WebP used by the lightbox and the editor instead of the original.
  XLARGE_STYLE  = ImagePresets.webp_style('1600x1600>', convert_options: '-quality 85 -strip').freeze

  has_attached_file :src,
    **(Rails.env.production? ? { path: 'content/uploads/:style/:filename', s3_headers: { 'Cache-Control' => 'public, max-age=31536000' } } : {}),
    styles: {
      # Legacy JPEG/PNG sizes, still used as fallbacks and by RSS readers
      thumb:  '100x100>',
      small:  '190x190#',
      medium: '300x300>',
      large:  '600x600>',
      hero:   '800x800>',
      xlarge: XLARGE_STYLE,
      # Shape derivatives cut by the gallery editor's framing (lib/paperclip_processors/cropper.rb)
      **ImagePresets.paperclip_styles
    },
    filename_cleaner: -> (filename) {
      [
        SecureRandom.uuid,
        File.extname(filename).downcase
      ].join
    },
    s3_protocol: 'https'
  # has_one_attached :upload

  # Remember the original's pixel size so crops can be validated and the
  # editor can lay out the image before it has loaded.
  before_post_process :capture_dimensions
  before_save :mark_crops_generated, if: :will_save_change_to_src_file_name?
  after_commit :regenerate_crops_later, on: :update, if: :framing_changed?

  def capture_dimensions
    file = src.queued_for_write[:original]
    return true if file.nil?

    geometry = Paperclip::Geometry.from_file(file)
    geometry.auto_orient # match what browsers (and the editor) display
    self.width  = geometry.width.to_i
    self.height = geometry.height.to_i
    true
  rescue Paperclip::Errors::NotIdentifiedByImageMagickError, Paperclip::Errors::CommandNotFoundError, Errno::ENOENT
    true
  end

  # Paperclip cuts the shape styles synchronously when a file is stored, so
  # a freshly uploaded image already has its derivatives.
  def mark_crops_generated
    self.crops_generated_at = Time.current if src_file_name.present?
  end

  def regenerate_crops_later
    GenerateImageCropsJob.perform_later('ImageUpload', id)
  end

  validates_attachment_content_type :src,
    content_type: /\Aimage\/.*\Z/,
    message: "must be an image file (like a jpg, png, gif, or webp)"
  validates_attachment_size :src,
    less_than: MAX_FILE_SIZE_BYTES,
    message: "is too large (the limit is #{MAX_FILE_SIZE_BYTES / 1_000_000} MB per image)"

  # Upload bandwidth is charged and credited here, rather than by whichever
  # controller or service stored the file, so that no way of creating or
  # deleting an image can do one half without the other. Both halves use
  # bandwidth_kb, so deleting an image gives back exactly what it cost.
  before_create :charge_upload_bandwidth
  after_destroy :credit_upload_bandwidth

  before_destroy :delete_s3_image

  # Point content IDs to generalized content_id for cocoon
  alias_attribute 'character_id', :content_id
  #alias_attribute ...

  # Use acts_as_list for ordering images
  acts_as_list scope: [:content_type, :content_id]

  # Note: Pin unpinning logic is handled in the controller to prevent database locking issues

  def delete_s3_image
    # todo: put this in a task for faster delete response times
    src.destroy
  end

  # What this image counts against its uploader's upload bandwidth, in whole
  # kilobytes (rounded up, as the quota column is an integer).
  def bandwidth_kb
    return 0 if src_file_size.to_i <= 0

    (src_file_size / 1000.0).ceil
  end

  private

  def bandwidth_payer_id
    user_id || content&.user_id
  end

  # Runs inside the save transaction, so the charge is undone if storing the
  # file fails afterwards. The balance check and the charge are one UPDATE,
  # so simultaneous uploads can't both spend the same remaining bandwidth.
  def charge_upload_bandwidth
    kb = bandwidth_kb
    return if kb.zero?

    charged = User.where(id: bandwidth_payer_id)
                  .where('upload_bandwidth_kb >= ?', kb)
                  .update_all(['upload_bandwidth_kb = upload_bandwidth_kb - ?', kb])
    return if charged == 1

    errors.add(:src, "couldn't be uploaded because you don't have enough upload bandwidth left")
    throw :abort
  end

  def credit_upload_bandwidth
    kb = bandwidth_kb
    return if kb.zero? || bandwidth_payer_id.nil?

    User.where(id: bandwidth_payer_id)
        .update_all(['upload_bandwidth_kb = upload_bandwidth_kb + ?', kb])
  end
end
