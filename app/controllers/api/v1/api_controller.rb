module Api
  module V1
    class ApiController < ApplicationController
      # Requests carrying a personal access token aren't from a browser form, so there's no
      # CSRF to check; without a token this is the site's own JavaScript, which sends one.
      skip_forgery_protection if: :bearer_token_present?

      before_action :initialize_updates_used_tracker
      before_action { Current.request_base_url = request.base_url }
      before_action :authenticate_api_user!
      before_action :track_usage!
      before_action :require_write_scope!, unless: -> { request.get? || request.head? }

      after_action  :log_api_request

      private

      # A personal access token in `Authorization: Bearer nbk_...` wins. Without one, fall back
      # to the signed-in session, which the site's own pages (e.g. the page lookup sidebar) use.
      # Tokens are never read from query params, where they'd end up in logs.
      def authenticate_api_user!
        if bearer_token_present?
          @credential       = ApiCredential.authenticate(bearer_token)
          @api_key          = @credential&.api_key
          @current_api_user = @credential&.user

          return render_api_error(:unauthorized, 'invalid_token', 'The access token is invalid or has been revoked.') unless @current_api_user
        else
          @current_api_user = current_user
          return render_api_error(:unauthorized, 'unauthenticated', 'Send a personal access token as `Authorization: Bearer <token>`.') unless @current_api_user

          @credential = ApiCredential.session(current_user)
        end

        # Credit edits to whoever made them (page changelogs, collaborator word counts)
        Current.user = @current_api_user
      end

      def require_write_scope!
        return if @credential.nil? || @credential.session?

        return render_api_error(:forbidden, 'insufficient_scope', 'This token is read-only. Create a token with write access to make changes.') unless @credential.allows?('write')

        @credential.track_write!
      rescue ApiUsageDay::LimitReached => e
        render_rate_limited(e)
      end

      # Daily request count and limit for tokens and connected apps (not the site's own pages)
      def track_usage!
        @credential.track_request! if @credential && !@credential.session?
      rescue ApiUsageDay::LimitReached => e
        render_rate_limited(e)
      end

      def render_rate_limited(error)
        response.headers['Retry-After'] = error.retry_after.to_s
        @request_success = :error
        render json: { error: error.message, code: 'rate_limited', retry_after: error.retry_after }, status: :too_many_requests
      end

      def bearer_token
        @bearer_token ||= request.authorization.to_s[/\ABearer\s+(\S+)\z/i, 1]
      end

      def bearer_token_present?
        bearer_token.present?
      end

      # How the app shows a person: display name and avatar (nil when they use Gravatar)
      def user_json(user)
        return nil if user.nil?

        avatar = (SyncImages.absolute(Rails.application.routes.url_helpers.rails_blob_path(user.avatar, only_path: true)) if user.avatar.attached?)
        { id: user.id, name: user.display_name, avatar_url: avatar }
      rescue StandardError
        { id: user.id, name: user.display_name, avatar_url: nil }
      end

      def render_api_error(status, code, message)
        @request_success = :error
        render json: { error: message, code: code }, status: status
      end

      def initialize_updates_used_tracker
        @updates_used_this_request = 0
      end

      # Only token requests are logged; session requests are the site's own pages.
      def log_api_request
        return if @api_key.nil?

        ApiRequest.create!(
          api_key:      @api_key,
          result:       @request_success || :success,
          updates_used: @updates_used_this_request,
          ip_address:   request.remote_ip
        )
      end

      public

      # Content page list endpoints
      Rails.application.config.content_types[:all].each do |content_type|
        define_method(content_type.name.downcase.pluralize) do
          pages = @credential.apply_scope(@current_api_user.send(content_type.name.downcase.pluralize))

          render json: pages.map { |page|
            {
              id:          page.id,
              name:        page.name,
              description: page.description,
              universe:    page.try(:universe).nil? ? nil : {
                id:   page.universe_id,
                name: page.universe.name
              },
              meta: {
                created_at: page.created_at,
                updated_at: page.updated_at
              }
            }
          }
        end
      end

      # Content page show endpoints
      Rails.application.config.content_types[:all].each do |content_type|
        define_method(content_type.name.downcase) do
          page = content_type.find_by(id: params[:id].to_i)

          if page && page.readable_by?(@current_api_user) && @credential.covers?(page)
            render json: ApiContentSerializer.new(page, include_blank_fields: params.fetch(:include_blank_fields, false)).data
          else
            render_api_error(:not_found, 'not_found', 'Page not found')
          end
        end
      end

      def timeline
        timeline = Timeline.find_by(id: params[:id].to_i)
        return render_api_error(:not_found, 'not_found', 'Page not found') unless timeline&.readable_by?(@current_api_user) && @credential.covers?(timeline)

        events = timeline.timeline_events

        render json: {
          name: timeline.name,
          description: timeline.description,
          universe:    timeline.universe.nil? ? nil : {
            id:   timeline.universe.id,
            name: timeline.universe.try(:name)
          },
          meta: {
            created_at: timeline.created_at,
            updated_at: timeline.updated_at
          },
          categories: [
            id:    1,
            label: 'Events',
            icon:  Timeline.icon,
            fields: events.map { |event|
              {
                id:    event.id,
                label: event.title,
                icon:  Timeline.icon,
                type:  TimelineEvent.name,
                description: event.description,
                time_label:  event.time_label
              }
            }
          ]
        }
      end
    end
  end
end
