# Saves files posted by a page's form (the gallery's no-JavaScript fallback)
# the same way the gallery's drop zone does: through ImageUploadService, so
# upload bandwidth is charged and gallery activity is recorded.
module UploadsGalleryImages
  extend ActiveSupport::Concern

  private

  # Files posted through a form's nested image_uploads_attributes fields.
  # Those params are never passed to the model: images are only created
  # through ImageUploadService.
  def nested_gallery_files(model_params)
    nested = model_params.respond_to?(:dig) ? model_params.dig(:image_uploads_attributes) : nil
    return [] unless nested.respond_to?(:values)

    nested.values.filter_map { |attrs| attrs[:src] if attrs.respond_to?(:[]) }.compact_blank
  end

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
