# Stores one uploaded image against a content page and turns the outcome into
# a user-facing result. The uploader's bandwidth is charged by ImageUpload
# itself when the image is saved.
#
#   result = ImageUploadService.upload(user: current_user, content: character, file: params[:src])
#   result.success?  # => true / false
#   result.image     # => the persisted ImageUpload on success
#   result.error     # => a user-facing sentence on failure
class ImageUploadService
  Result = Struct.new(:image, :error, :charged_kb, keyword_init: true) do
    def success?
      error.nil? && image.present? && image.persisted?
    end
  end

  # +uuid+ is the id a device gave the image offline (see docs/mobile_sync.md).
  def self.upload(user:, content:, file:, privacy: 'public', uuid: nil)
    new(user: user, content: content, file: file, privacy: privacy, uuid: uuid).call
  end

  def initialize(user:, content:, file:, privacy: 'public', uuid: nil)
    @user    = user
    @content = content
    @file    = file
    @uuid    = uuid
    @privacy = %w[public private].include?(privacy.to_s) ? privacy.to_s : 'public'
  end

  # Browsers cannot display HEIC/HEIF (what iPhones shoot), so those are
  # converted to JPEG before storage; every derivative is cut from the JPEG.
  HEIC_TYPES      = %w[image/heic image/heif image/heic-sequence image/heif-sequence].freeze
  HEIC_EXTENSIONS = %w[.heic .heif .hif].freeze

  NOT_ENOUGH_BANDWIDTH = "couldn't be uploaded because you don't have enough upload bandwidth left. " \
                         "Upgrade to Premium or delete some existing images for more"

  def call
    return Result.new(error: 'No file was sent.') if @file.blank?

    if heic?(@file)
      converted = convert_heic_to_jpeg(@file)
      return Result.new(error: "#{filename} couldn't be converted from HEIC. Try exporting it as JPEG first.", charged_kb: 0) if converted.nil?

      @file = converted
    end

    size_kb = file_size_kb

    # A quick check for a friendlier message. The authoritative check (and the
    # charge itself) happens in ImageUpload's before_create callback.
    if @user.upload_bandwidth_kb < size_kb
      return Result.new(error: "#{filename} #{NOT_ENOUGH_BANDWIDTH}", charged_kb: 0)
    end

    image = ImageUpload.create(
      user:         @user,
      content_type: @content.class.name,
      content_id:   @content.id,
      src:          @file,
      privacy:      @privacy,
      uuid:         @uuid
    )

    if image.persisted?
      Result.new(image: image, charged_kb: image.bandwidth_kb)
    else
      reason = image.errors[:src].first.presence || "couldn't be uploaded"
      reason = NOT_ENOUGH_BANDWIDTH if reason.include?('upload bandwidth')
      Result.new(error: "#{filename} #{reason.chomp('.')}.", charged_kb: 0)
    end
  ensure
    # The charge is made with a direct UPDATE, so drop any stale balance.
    @user.reload if @user&.persisted?
  end

  private

  def heic?(file)
    type = file.try(:content_type).to_s.downcase
    name = file.try(:original_filename).to_s.downcase
    HEIC_TYPES.include?(type) || HEIC_EXTENSIONS.any? { |ext| name.end_with?(ext) }
  end

  def convert_heic_to_jpeg(file)
    source_path = file.respond_to?(:tempfile) ? file.tempfile.path : file.path
    image = MiniMagick::Image.open(source_path)
    image.format('jpg')
    image.auto_orient

    basename = File.basename(file.try(:original_filename).to_s, '.*').presence || 'photo'
    ActionDispatch::Http::UploadedFile.new(
      tempfile: File.open(image.path, 'rb'),
      filename: "#{basename}.jpg",
      type:     'image/jpeg'
    )
  rescue MiniMagick::Error, MiniMagick::Invalid, Errno::ENOENT => e
    Rails.logger.warn("HEIC conversion failed for #{file.try(:original_filename)}: #{e.class}: #{e.message}")
    nil
  end

  def filename
    ERB::Util.html_escape(@file.try(:original_filename).presence || 'Your image')
  end

  def file_size_kb
    bytes = if @file.respond_to?(:size) && @file.size
      @file.size
    elsif @file.respond_to?(:tempfile)
      File.size(@file.tempfile.path)
    else
      File.size(@file.path)
    end

    # Same rounding as ImageUpload#bandwidth_kb.
    (bytes / 1000.0).ceil
  end
end
