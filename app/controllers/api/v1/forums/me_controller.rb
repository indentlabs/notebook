module Api
  module V1
    module Forums
      # This person on the forums (docs/forum_api.md, "You").
      #
      #   GET   /api/v1/forum/me                 unread counts, whether they can post, settings
      #   PATCH /api/v1/forum/settings           notification and follow settings
      #   GET   /api/v1/forum/guidelines         the community guidelines
      #   POST  /api/v1/forum/guidelines/accept  agree to them (needed once before posting from the app)
      class MeController < BaseController
        before_action :require_signed_in!, except: %i[show guidelines]

        def show
          return render json: { signed_in: false, guidelines_version: ForumGuidelines::VERSION } unless signed_in?

          user = @current_api_user
          render json: {
            signed_in:            true,
            user:                 presenter.author(user),
            can_post:             user.can_publish?,
            cant_post_reason:     (User::CONFIRM_EMAIL_TO_PUBLISH_MESSAGE unless user.can_publish?),
            guidelines_accepted:  user.forum_guidelines_accepted_at.present?,
            guidelines_version:   ForumGuidelines::VERSION,
            moderator:            !!(user.forum_moderator? || user.thredded_admin?),
            moderation_url:       ((user.forum_moderator? || user.thredded_admin?) ? presenter.absolute('/forum/admin/moderation') : nil),
            unread: {
              topics:   Thredded::Topic.unread_followed_by(user).count,
              messages: Thredded::PrivateTopic.for_user(user).unread(user).count
            },
            settings: settings_json(user)
          }
        end

        def update_settings
          user       = @current_api_user
          preference = user.thredded_user_preference
          preference.follow_topics_on_mention = cast(params[:follow_on_mention]) if params.key?(:follow_on_mention)
          preference.auto_follow_topics       = cast(params[:auto_follow_topics]) if params.key?(:auto_follow_topics)
          preference.save! if preference.new_record? || preference.changed?

          set_notifier(Thredded::NotificationsForFollowedTopics, user, cast(params[:push_replies])) if params.key?(:push_replies)
          set_notifier(Thredded::NotificationsForPrivateTopics, user, cast(params[:push_messages])) if params.key?(:push_messages)

          render json: { settings: settings_json(user.reload) }
        end

        def guidelines
          render json: { guidelines: ForumGuidelines.as_json_for_api, accepted: signed_in? && @current_api_user.forum_guidelines_accepted_at.present? }
        end

        def accept_guidelines
          @current_api_user.update_column(:forum_guidelines_accepted_at, Time.current) if @current_api_user.forum_guidelines_accepted_at.nil?
          render json: { accepted: true, version: ForumGuidelines::VERSION }
        end

        private

        def push_key
          ForumPushNotifier.new.key
        end

        def settings_json(user)
          preference = user.thredded_user_preference
          {
            follow_on_mention:  preference.follow_topics_on_mention,
            auto_follow_topics: preference.auto_follow_topics,
            push_replies:       notifier_enabled?(Thredded::NotificationsForFollowedTopics, user),
            push_messages:      notifier_enabled?(Thredded::NotificationsForPrivateTopics, user)
          }
        end

        def notifier_enabled?(klass, user)
          row = klass.find_by(user_id: user.id, notifier_key: push_key)
          row.nil? ? true : row.enabled
        end

        def set_notifier(klass, user, enabled)
          row = klass.find_or_initialize_by(user_id: user.id, notifier_key: push_key)
          row.enabled = enabled
          row.save!
        end

        def cast(value)
          ActiveModel::Type::Boolean.new.cast(value) ? true : false
        end
      end
    end
  end
end
