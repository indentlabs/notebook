module Api
  module V1
    # The website's notification bell, for the mobile app: new followers, shares, collection
    # submissions, finished document analyses, contributor invites, ...
    #
    #   GET  /api/v1/notifications           ?page=   newest first, 50 a page (the site lists 100)
    #   POST /api/v1/notifications/:id/read  mark one read (opening it on the website does this)
    #   POST /api/v1/notifications/read_all  mark them all read
    #
    # `message` is plain text; `message_html` is the website's short markup, sanitized as the
    # site shows it. `url` is where the website sends you when you open it (absolute).
    class NotificationsController < ApiController
      PER_PAGE = 50

      # Notifications cover the whole account, so tokens limited to some universes can't read them
      before_action :require_first_party!

      def index
        page  = [params.fetch(:page, 1).to_i, 1].max
        scope = @current_api_user.notifications
        rows  = scope.order(happened_at: :desc, id: :desc).offset((page - 1) * PER_PAGE).limit(PER_PAGE + 1).to_a

        render json: {
          notifications: rows.first(PER_PAGE).map { |notification| serialize(notification) },
          unread_count:  scope.where(viewed_at: nil).count,
          page:          page,
          has_more:      rows.size > PER_PAGE
        }
      end

      def read
        notification = @current_api_user.notifications.find_by(id: params[:id])
        return render_api_error(:not_found, 'not_found', 'Notification not found') unless notification

        notification.update!(viewed_at: Time.current) unless notification.viewed_at?
        render json: { notification: serialize(notification), unread_count: unread_count }
      end

      def read_all
        @current_api_user.notifications.where(viewed_at: nil).update_all(viewed_at: Time.current)
        render json: { unread_count: 0 }
      end

      private

      def require_first_party!
        return if @credential.session? || @credential.first_party?

        render_api_error(:forbidden, 'first_party_only', 'Only the Notebook.ai app can read notifications.')
      end

      def unread_count
        @current_api_user.notifications.where(viewed_at: nil).count
      end

      def serialize(notification)
        html = notification.display_message_html.to_s
        {
          id:           notification.id,
          message:      Nokogiri::HTML.fragment(html).text.squish,
          message_html: html,
          icon:         notification.icon,
          icon_color:   notification.icon_color,
          url:          absolute_url(notification.passthrough_link),
          happened_at:  (notification.happened_at || notification.created_at)&.iso8601(3),
          viewed_at:    notification.viewed_at&.iso8601(3)
        }
      end

      def absolute_url(link)
        return nil if link.blank?
        return link if link.match?(%r{\Ahttps?://}i)

        URI.join(request.base_url, link).to_s
      rescue URI::Error
        nil
      end
    end
  end
end
