module Api
  module V1
    # Password protection for documents, from the mobile app: the same rules as the website's
    # privacy menu (DocumentPasswordsController). See docs/mobile_sync.md, "Document passwords".
    #
    #   PATCH  /api/v1/documents/:document_id/password  {password}  protect it, or change the password
    #   DELETE /api/v1/documents/:document_id/password  {privacy}   remove it ("private" or "public")
    #
    # :document_id is a uuid or an integer id. Only the document's owner can do this, and only from
    # the official app, since it decides who can read the document. The password never goes
    # through sync: the app sends it here when online, and the new privacy reaches every device
    # through pull like any other change. The response carries the document as sync sends it.
    class DocumentPasswordsController < ApiController
      before_action :require_first_party!
      before_action :set_document

      def update
        password = params[:password].to_s
        if @document.protect_with_password(password)
          render_document
        else
          message = @document.errors[:document_password].first
          render_api_error(:unprocessable_entity, 'invalid_password', message ? "Password #{message}." : @document.errors.full_messages.to_sentence)
        end
      end

      def destroy
        privacy = params[:privacy].to_s
        unless %w[private public].include?(privacy)
          return render_api_error(:unprocessable_entity, 'invalid', 'privacy must be "private" or "public".')
        end

        if !@document.password_protected?
          render_document
        elsif @document.remove_password_protection(privacy)
          render_document
        else
          render_api_error(:unprocessable_entity, 'invalid', @document.errors.full_messages.to_sentence)
        end
      end

      private

      def render_document
        render json: { privacy: @document.privacy, document: SyncWriting.serialize_documents([@document.reload]).first }
      end

      def require_first_party!
        return if @credential.session? || @credential.first_party?

        render_api_error(:forbidden, 'first_party_only', 'Only the Notebook.ai app can change document passwords.')
      end

      def set_document
        key = params[:document_id]
        @document = Syncable.valid_uuid?(key) ? Document.find_by(uuid: key.to_s.downcase) : Document.find_by(id: key.to_i)
        return if @document&.updatable_by?(@current_api_user) && @credential.covers?(@document)

        render_api_error(:not_found, 'not_found', 'Document not found')
      end
    end
  end
end
