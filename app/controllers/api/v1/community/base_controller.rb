module Api
  module V1
    module Community
      # Shared setup for the community API (docs/community_api.md): public profiles, the Stream
      # and page collections. It uses the website's own models, so the site's rules (who can
      # share, block lists, collection submissions, notifications) apply to the app too.
      #
      # - Reading public things works signed out, as on the website.
      # - Changes need the signed-in user, from the official app or the site itself. Personal
      #   access tokens and third-party apps can read but never change anything here.
      class BaseController < ApiController
        skip_before_action :track_usage!, if: -> { @credential&.first_party? }
        before_action :require_first_party_for_changes!, unless: -> { request.get? || request.head? }

        rescue_from ActiveRecord::RecordNotFound do
          render_api_error(:not_found, 'not_found', "That isn't there anymore.")
        end

        rescue_from ActiveRecord::RecordInvalid do |error|
          render_api_error(:unprocessable_entity, 'invalid', error.record.errors.full_messages.to_sentence.presence || "That couldn't be saved.")
        end

        private

        # Signed-out readers can read what's public
        def authenticate_api_user!
          return super if bearer_token_present? || current_user.present? || !(request.get? || request.head?)

          @current_api_user = nil
          @credential       = nil
        end

        def signed_in?
          @current_api_user.present?
        end

        def require_signed_in!
          return if signed_in?

          render_api_error(:unauthorized, 'sign_in_required', 'Sign in to your Notebook.ai account to do that.')
        end

        def require_first_party_for_changes!
          return if @credential.nil? || @credential.session? || @credential.first_party?

          render_api_error(:forbidden, 'first_party_only', 'Only the Notebook.ai app can do that.')
        end

        # Sharing, commenting and publishing to collections need a confirmed email, as on the website
        def require_can_publish!
          return if performed? || @current_api_user.can_publish?

          render_api_error(:forbidden, 'confirm_email_required', User::CONFIRM_EMAIL_TO_PUBLISH_MESSAGE)
        end

        def presenter
          @presenter ||= CommunityApiPresenter.new(viewer: @current_api_user, base_url: request.base_url)
        end

        def page_param
          [params[:page].to_i, 1].max
        end

        def blocked_ids
          return [] unless signed_in?

          @blocked_ids ||= (@current_api_user.blocked_users.pluck(:id) + @current_api_user.blocked_by_users.pluck(:id)).uniq
        end

        # A page named by code: "Character-12" (server id) or "Character-<uuid>" (a page synced
        # from the app), or by `page_type` + `page_id` / `page_uuid`.
        def find_page_param(allowed_types)
          code = params[:page].to_s
          type, ref = code.present? ? code.split('-', 2) : [params[:page_type].to_s, (params[:page_uuid].presence || params[:page_id]).to_s]
          return nil unless allowed_types.include?(type)

          klass = type.constantize
          if Syncable.valid_uuid?(ref)
            klass.column_names.include?('uuid') ? klass.find_by(uuid: ref.downcase) : nil
          elsif ref.to_s.match?(/\A\d+\z/)
            klass.find_by(id: ref.to_i)
          end
        end
      end
    end
  end
end
