module Api
  module V1
    # A document's revision history for the mobile app, as on the website's revision history page
    # (DocumentRevisionsController). Revisions aren't pulled by sync, since a document can have
    # thousands; the app lists them here and opens one at a time. Revisions the app makes offline
    # go up through sync push (collection "document_revisions"; see docs/mobile_sync.md).
    #
    #   GET    /api/v1/documents/:document_id/revisions?page=1   newest first, without their text
    #   GET    /api/v1/documents/:document_id/revisions/:id      one revision, with its text
    #   DELETE /api/v1/documents/:document_id/revisions/:id
    #
    # :document_id and :id are uuids or integer ids. Like the website, revisions stay with the
    # people who can edit the document, even when the document itself is public.
    class DocumentRevisionsController < ApiController
      PER_PAGE = 60

      before_action :set_document
      before_action :set_revision, only: %i[show destroy]

      def index
        revisions = @document.document_revisions.without_text
          .order(created_at: :desc, id: :desc)
          .paginate(page: params[:page], per_page: PER_PAGE)
        list = revisions.to_a
        DocumentRevision.ensure_uuids!(list)

        # The last revision on a page is compared with the first one on the next page
        before_page = if (oldest = list.last)
          @document.document_revisions.without_text
            .where('created_at < ? OR (created_at = ? AND id < ?)', oldest.created_at, oldest.created_at, oldest.id)
            .order(created_at: :desc, id: :desc).first
        end
        DocumentRevision.ensure_uuids!([before_page].compact)

        render json: {
          document: {
            uuid:              @document.uuid,
            id:                @document.id,
            cached_word_count: @document.cached_word_count,
            updated_at:        @document.updated_at&.iso8601(3)
          },
          revisions:            SyncWriting.serialize_revisions(list),
          revision_before_page: SyncWriting.serialize_revisions([before_page].compact).first,
          first_backup_at:      @document.document_revisions.minimum(:updated_at)&.iso8601(3),
          current_page:         revisions.current_page,
          total_pages:          revisions.total_pages,
          total_entries:        revisions.total_entries
        }
      end

      def show
        DocumentRevision.ensure_uuids!([@revision])
        render json: { revision: SyncWriting.serialize_revisions([@revision], with_text: true).first }
      end

      def destroy
        @revision.destroy
        render json: { revision: SyncWriting.serialize_revisions([DocumentRevision.with_deleted.find(@revision.id)]).first }
      end

      private

      def set_document
        @document = find_by_uuid_or_id(Document, params[:document_id])
        return if @document&.updatable_by?(@current_api_user) && @credential.covers?(@document)

        render_api_error(:not_found, 'not_found', 'Document not found')
      end

      def set_revision
        @revision = find_by_uuid_or_id(@document.document_revisions, params[:id])
        render_api_error(:not_found, 'not_found', 'Revision not found') unless @revision
      end

      def find_by_uuid_or_id(scope, key)
        Syncable.valid_uuid?(key) ? scope.find_by(uuid: key.to_s.downcase) : scope.find_by(id: key.to_i)
      end
    end
  end
end
