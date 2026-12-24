module Api
  module V1
    # Uploads a gallery image's file for the mobile app (see docs/mobile_sync.md, "Images").
    #
    #   POST /api/v1/images   multipart: uuid, owner_type, owner_uuid (or owner_id), file[, privacy]
    #
    # The image's details then sync as a row of the `images` collection. Uploading goes through
    # the website's ImageUploadService, so HEIC conversion, the size limit and upload bandwidth
    # work the same as on the website. Repeating an upload with the same uuid returns the image
    # already stored, so a device can retry after a dropped connection.
    class ImagesController < ApiController
      def create
        uuid = params[:uuid].to_s.downcase
        return render_api_error(:unprocessable_entity, 'invalid', 'uuid must be a UUID.') unless Syncable.valid_uuid?(uuid)

        if (existing = ImageUpload.find_by(uuid: uuid))
          return render_api_error(:not_found, 'image_not_found', 'No such image.') unless ContentImageAuthorization.can_manage?(@current_api_user, existing.content)

          return render json: image_json(existing), status: :ok
        end

        owner = find_owner
        return render_api_error(:not_found, 'owner_not_found', 'No such page.') if owner.nil?
        unless ContentImageAuthorization.can_manage?(@current_api_user, owner) && @credential.covers?(owner)
          return render_api_error(:forbidden, 'forbidden', "You don't have permission to add images to this page.")
        end

        file = params[:file]
        return render_api_error(:unprocessable_entity, 'invalid', 'Send the image as a multipart `file`.') unless file.respond_to?(:original_filename)
        return render_api_error(:unprocessable_entity, 'not_an_image', 'That file is not an image.') unless image_file?(file)
        if file.size >= ImageUpload::MAX_FILE_SIZE_BYTES
          return render_api_error(:unprocessable_entity, 'too_large', "Images can be at most #{ImageUpload::MAX_FILE_SIZE_BYTES / 1_000_000} MB.")
        end
        if @current_api_user.upload_bandwidth_kb < (file.size / 1000.0).ceil
          return render json: { error: "You don't have enough upload space left for this image.", code: 'out_of_bandwidth',
                                remaining_kb: @current_api_user.upload_bandwidth_kb }, status: :unprocessable_entity
        end

        result = ImageUploadService.upload(user: @current_api_user, content: owner, file: file, privacy: params[:privacy].presence || 'public', uuid: uuid)
        unless result.success?
          code = result.error.to_s.include?('upload bandwidth') ? 'out_of_bandwidth' : 'invalid'
          return render json: { error: ActionView::Base.full_sanitizer.sanitize(result.error.to_s), code: code,
                                remaining_kb: @current_api_user.reload.upload_bandwidth_kb }, status: :unprocessable_entity
        end

        @updates_used_this_request += 1
        GalleryActivity.record!(owner, user: @current_api_user, action: :image_added, image: result.image)
        render json: image_json(result.image), status: :created
      rescue ActiveRecord::RecordNotUnique
        # The same upload arrived twice at once; the first one stands
        existing = ImageUpload.find_by(uuid: uuid)
        existing ? render(json: image_json(existing), status: :ok) : raise
      end

      private

      def find_owner
        klass = SyncableImage.owner_class(params[:owner_type])
        return nil unless klass

        owner = if params[:owner_uuid].present?
          klass.find_by(uuid: params[:owner_uuid].to_s.downcase)
        elsif params[:owner_id].present?
          klass.find_by(id: params[:owner_id].to_i)
        end
        owner if owner&.readable_by?(@current_api_user)
      end

      def image_file?(file)
        type = file.content_type.to_s.downcase
        name = file.original_filename.to_s.downcase
        type.start_with?('image/') || ImageUploadService::HEIC_EXTENSIONS.any? { |ext| name.end_with?(ext) }
      end

      def image_json(image)
        {
          image:        SyncImages.serialize([image.reload]).first,
          remaining_kb: @current_api_user.reload.upload_bandwidth_kb
        }
      end
    end
  end
end
