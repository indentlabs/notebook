module Api
  module V1
    module Forums
      # Shared setup for the forum API (docs/forum_api.md). It wraps Thredded's own models,
      # policies and forms, so the website's rules (who can post, locked topics, automoderation,
      # blocking) apply to the app too.
      #
      # - Reading is public, as on the website: GET requests work without a token.
      # - Changes need the signed-in user, from the official app or the site itself. Personal
      #   access tokens and third-party apps can read the forums but never post.
      # - The official app's forum requests don't count toward the daily API limit for tokens.
      class BaseController < ApiController
        skip_before_action :track_usage!, if: -> { @credential&.first_party? }
        before_action :require_first_party_for_changes!, unless: -> { request.get? || request.head? }

        rescue_from ActiveRecord::RecordNotFound do
          render_api_error(:not_found, 'not_found', "That isn't on the forums anymore.")
        end

        private

        # Signed-out readers get Thredded's null user instead of a 401
        def authenticate_api_user!
          return super if bearer_token_present? || current_user.present? || !(request.get? || request.head?)

          @current_api_user = nil
          @credential       = nil
        end

        def forum_user
          @forum_user ||= @current_api_user || Thredded::NullUser.new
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

          render_api_error(:forbidden, 'first_party_only', 'Only the Notebook.ai app can post on the forums.')
        end

        # Posting needs a confirmed email (as on the website) and, in the app, agreeing to the
        # community guidelines once.
        def require_can_post!
          return if performed?
          return render_api_error(:forbidden, 'confirm_email_required', User::CONFIRM_EMAIL_TO_PUBLISH_MESSAGE) unless @current_api_user.can_publish?
          return if @credential&.session? || @current_api_user.forum_guidelines_accepted_at.present?

          render_api_error(:forbidden, 'guidelines_required', 'Please read and agree to the community guidelines before posting.')
        end

        def presenter
          @presenter ||= ForumApiPresenter.new(viewer: forum_user, view_context: view_context, base_url: forum_base_url)
        end

        def forum_base_url
          ENV['FORUM_LINK_BASE_URL'].presence || request.base_url
        end

        def page_param
          [params[:page].to_i, 1].max
        end

        def validation_error(record_or_form)
          message = record_or_form.errors.full_messages.to_sentence.presence || 'That could not be saved.'
          render_api_error(:unprocessable_entity, 'invalid', message)
        end

        def blocked_user_ids
          @blocked_user_ids ||= signed_in? ? @current_api_user.blocked_user_ids_set : Set.new
        end
      end
    end
  end
end
