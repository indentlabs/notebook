module Api
  module V1
    module Community
      # The Stream, as on the website (docs/community_api.md, "The Stream"): pages people share,
      # with comments.
      #
      #   GET    /api/v1/community/stream            ?scope=following|world &search= &before=<share id>  25 at a time
      #   GET    /api/v1/community/shares/:id        a share with its comments
      #   POST   /api/v1/community/shares            { page: "Character-12" or "Character-<uuid>", message }
      #   PATCH  /api/v1/community/shares/:id        { message }  (the sharer)
      #   DELETE /api/v1/community/shares/:id        (the sharer)
      #   POST   /api/v1/community/shares/:id/follow get notified about new comments
      #   DELETE /api/v1/community/shares/:id/follow
      #   POST   /api/v1/community/shares/:id/report
      #   POST   /api/v1/community/shares/:id/comments   { message }
      #   PATCH  /api/v1/community/comments/:id          { message }  (the commenter)
      #   DELETE /api/v1/community/comments/:id          (the commenter or the sharer)
      class StreamController < BaseController
        PER_PAGE = 25
        SHAREABLE_PAGE_TYPES = ContentPageSharesController::SHAREABLE_PAGE_TYPES

        before_action :require_signed_in!, except: %i[index show]
        before_action :set_share, only: %i[show update destroy follow unfollow report comment]
        before_action :set_comment, only: %i[update_comment destroy_comment]

        def index
          scope = params[:scope].to_s == 'world' ? 'world' : 'following'
          return require_signed_in! if scope == 'following' && !signed_in?

          feed = ContentPageShare.all
          feed = feed.where(user_id: @current_api_user.followed_users.pluck(:id) + [@current_api_user.id]) if scope == 'following'
          feed = feed.where.not(user_id: blocked_ids) if blocked_ids.any?
          if params[:search].present?
            term = "%#{ActiveRecord::Base.sanitize_sql_like(params[:search].to_s.downcase)}%"
            feed = feed.joins(:user).where('LOWER(content_page_shares.message) LIKE :term OR LOWER(users.name) LIKE :term', term: term)
          end
          feed = feed.where('content_page_shares.id < ?', params[:before].to_i) if params[:before].present?

          rows = feed.includes(:content_page, :secondary_content_page, :user, share_comments: :user)
                     .order('content_page_shares.id DESC').limit(PER_PAGE + 1).to_a
          shown = rows.first(PER_PAGE)
          render json: {
            scope:    scope,
            shares:   shown.select(&:content_page).map { |share| presenter.share(share) },
            has_more: rows.size > PER_PAGE,
            before:   (shown.last&.id if rows.size > PER_PAGE)
          }
        end

        def show
          render json: { share: presenter.share(@share) }
        end

        def create
          require_can_publish!
          return if performed?

          page = find_page_param(SHAREABLE_PAGE_TYPES)
          return render_api_error(:not_found, 'page_not_found', 'No such page.') if page.nil?
          unless page.user_id == @current_api_user.id || PermissionService.content_is_publicly_visible?(content: page)
            return render_api_error(:forbidden, 'forbidden', "You don't have permission to share that page.")
          end

          share = ContentPageShare.new(user: @current_api_user, content_page: page, message: params[:message].to_s, shared_at: DateTime.current)
          return render_api_error(:unprocessable_entity, 'invalid', share.errors.full_messages.to_sentence) unless share.save

          owner = page.user
          # Sharing your own page publishes it, as on the website
          page.update(privacy: 'public') if owner == @current_api_user
          notify_owner(share, page) if owner != @current_api_user && owner.notification_updates?

          render json: { share: presenter.share(share.reload) }, status: :created
        end

        def update
          return forbidden unless can_manage_share?

          @share.update!(message: params[:message].to_s) if params.key?(:message)
          render json: { share: presenter.share(@share.reload) }
        end

        def destroy
          return forbidden unless can_manage_share?

          @share.destroy
          render json: { deleted: true }
        end

        def follow
          @share.content_page_share_followings.find_or_create_by(user_id: @current_api_user.id)
          render json: { share: presenter.share(@share.reload) }
        end

        def unfollow
          @share.content_page_share_followings.where(user_id: @current_api_user.id).destroy_all
          render json: { share: presenter.share(@share.reload) }
        end

        def report
          @share.content_page_share_reports.create(user_id: @current_api_user.id)
          render json: { reported: true }
        end

        def comment
          require_can_publish!
          return if performed?
          return forbidden if blocked_ids.include?(@share.user_id)

          comment = ShareComment.new(content_page_share: @share, user: @current_api_user, message: params[:message].to_s)
          return render_api_error(:unprocessable_entity, 'invalid', 'Write a comment first.') if comment.message.blank?
          return render_api_error(:unprocessable_entity, 'invalid', comment.errors.full_messages.to_sentence) unless comment.save

          # Commenters hear about later comments, as on the website
          @share.subscribe(@current_api_user)
          ContentPageShareNotificationJob.perform_later(comment.id)
          render json: { comment: presenter.comment(comment, @share), share: presenter.share(@share.reload) }, status: :created
        end

        def update_comment
          return forbidden unless @comment.user_id == @current_api_user.id
          return render_api_error(:unprocessable_entity, 'invalid', 'Write a comment first.') if params[:message].to_s.blank?

          @comment.update!(message: params[:message].to_s)
          render json: { comment: presenter.comment(@comment) }
        end

        def destroy_comment
          share = @comment.content_page_share
          allowed = [@comment.user_id, share&.user_id].include?(@current_api_user.id) || @current_api_user.site_administrator?
          return forbidden unless allowed

          @comment.destroy
          render json: { deleted: true }
        end

        private

        def set_share
          @share = ContentPageShare.find(params[:id])
          render_api_error(:not_found, 'not_found', "That isn't there anymore.") if blocked_ids.include?(@share.user_id) && action_name == 'show'
        end

        def set_comment
          @comment = ShareComment.find(params[:id])
        end

        def can_manage_share?
          @share.user_id == @current_api_user.id || @current_api_user.site_administrator?
        end

        def forbidden
          render_api_error(:forbidden, 'forbidden', "You can't do that.")
        end

        def notify_owner(share, page)
          color = page.class.respond_to?(:color) ? page.class.color : 'bg-blue-500'
          page.user.notifications.create(
            message_html:     "🎉 <strong>#{ERB::Util.h(@current_api_user.display_name)}</strong> shared your <span class='#{color} text-white px-1 rounded'>#{ERB::Util.h(share.content_page_type_label)}</span> <strong>#{ERB::Util.h(page.try(:name) || page.try(:title))}</strong> with the community!",
            icon:             'campaign',
            icon_color:       'green',
            happened_at:      DateTime.current,
            passthrough_link: Rails.application.routes.url_helpers.user_content_page_share_path(share.user, share),
            reference_code:   'content-shared-by-other'
          )
        end
      end
    end
  end
end
