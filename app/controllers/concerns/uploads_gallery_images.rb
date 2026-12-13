# Saves files posted by a page's form (the gallery's no-JavaScript fallback)
# the same way the gallery's drop zone does: through ImageUploadService, so
# upload bandwidth is charged and gallery activity is recorded.
module UploadsGalleryImages
  extend ActiveSupport::Concern

  private

  # Returns the error message for each file that couldn't be saved.
  def upload_gallery_images(content, files)
    Array(files).compact_blank.filter_map do |file|
      result = ImageUploadService.upload(user: current_user, content: content, file: file)
      if result.success?
        GalleryActivity.record!(content, user: current_user, action: :image_added, image: result.image)
        nil
      else
        result.error
      end
    end
  end
end
