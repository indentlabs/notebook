# frozen_string_literal: true

# Thredded configuration

# hack for thread bug in PMs until I figure out the real solution
Thredded::CollectionToStringsWithCacheRenderer.render_threads = 1

# ==> User Configuration
# The name of the class your app uses for your users.
# By default the engine will use 'User' but if you have another name
# for your user class - change it here.
Thredded.user_class = 'User'

# User name column, used in @mention syntax and *must* be unique.
# This is the column used to search for users' names if/when someone is @ mentioned.
Thredded.user_name_column = :username

# User display name method, by default thredded uses the user_name_column defined above
# You may want to use :to_s or some more elaborate method
Thredded.user_display_name_method = :forum_username

# The path (or URL) you will use to link to your users' profiles.
# When linking to a user, Thredded will use this lambda to spit out
# the path or url to your user. This lambda is evaluated in the view context.
Thredded.user_path = lambda do |user|
  return nil unless user.is_a?(User)
  return nil if user.private_profile?

  user_path = :"#{Thredded.user_class_name.underscore}_path"
  main_app.respond_to?(user_path) ? main_app.send(user_path, user) : "/users/#{user.to_param}"
end

# This method is used by Thredded controllers and views to fetch the currently signed-in user
Thredded.current_user_method = :"current_#{Thredded.user_class_name.underscore}"

# User avatar URL. rb-gravatar gem is used by default:
Thredded.avatar_url = ->(user) { user.image_url }

# ==> Database Configuration
# By default, thredded uses integers for record ID route constraints.
# For integer based IDs (default):
# Thredded.routes_id_constraint = /[1-9]\d*/
# For UUID based IDs (example):
# Thredded.routes_id_constraint = /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/

# ==> Permissions Configuration
# By default, thredded uses a simple permission model, where all the users can post to all message boards,
# and admins and moderators are determined by a flag on the users table.

# The name of the moderator flag column on the users table.
Thredded.moderator_column = :forum_moderator
# The name of the admin flag column on the users table.
Thredded.admin_column = :forum_administrator

# Whether posts and topics pending moderation are visible to regular users.
Thredded.content_visible_while_pending_moderation = true

# Whether users that are following a topic are listed on topic page.
Thredded.show_topic_followers = true

# This model can be customized further by overriding a handful of methods on the User model.
# For more information, see app/models/thredded/user_extender.rb.

# ==> Ordering configuration

# How to calculate the position of messageboards in a list:
# :position            (default) set the position manually (new messageboards go to the bottom, by creation timestamp)
# :last_post_at_desc   most recent post first
# :topics_count_desc   most topics first
Thredded.messageboards_order = :last_post_at_desc

# ==> Email Configuration
# Email "From:" field will use the following
Thredded.email_from = 'hello@notebook.ai'

# Emails going out will prefix the "Subject:" with the following string
Thredded.email_outgoing_prefix = '[Notebook.ai] '
#
# The parent mailer for all Thredded mailers
# Thredded.parent_mailer = 'ActionMailer::Base'

# ==> View Configuration
# Set the layout for rendering the thredded views.
Thredded.layout = 'layouts/forum'

# ==> URLs
# How Thredded generates URL slugs from text.

# Default:
# Thredded.slugifier = ->(input) { input.parameterize }

# If your forum is in a language other than English, you might want to use the babosa gem instead
# Thredded.slugifier = ->(input) { Babosa::Identifier.new(input).normalize.transliterate(:russian).to_s }

# ==> Post Content Formatting
# Customize the way Thredded handles post formatting.

# Change the default html-pipeline filters used by thredded.
# E.g. to replace default emoji filter with your own:
# Thredded::ContentFormatter.after_markup_filters[
#   Thredded::ContentFormatter.after_markup_filters.index(HTML::Pipeline::EmojiFilter)] = MyEmojiFilter

# Change the HTML sanitization settings used by Thredded.
# See the Sanitize docs for more information on the underlying library: https://github.com/rgrove/sanitize/#readme
# E.g. to allow a custom element <custom-element>:
# Thredded::ContentFormatter.whitelist[:elements] += %w(custom-element)

# ==> User autocompletion (Private messages and @-mentions)
# Thredded.autocomplete_min_length = 2 lower to 1 if have 1-letter names -- increase if you want

# ==> Error Handling
# By default Thredded just renders a flash alert on errors such as Topic not found, or Login required.
# Below is an example of overriding the default behavior on LoginRequired:
#
# Rails.application.config.to_prepare do
#   Thredded::ApplicationController.module_eval do
#     rescue_from Thredded::Errors::LoginRequired do |exception|
#       @message = exception.message
#       render template: 'sessions/new', status: :forbidden
#     end
#   end
# end

# ==> View hooks
#
# Customize the UI before/after/replacing individual components.
# See the full list of view hooks and their arguments by running:
#
#     $ grep view_hooks -R --include '*.html.erb' "$(bundle show thredded)"
#
# Rails.application.config.to_prepare do
#   Thredded.view_hooks.post_form.content_text_area.config.before do |form:, **args|
#     # This is called in the Thredded view context, so all Thredded helpers and URLs are accessible here directly.
#     'hi'
#   end
# end

# ==> Topic following
#
# By default, a user will be subscribed to a topic they've created. Uncomment this to not subscribe them:
#
# Thredded.auto_follow_when_creating_topic = false
#
# By default, a user will be subscribed to (follow) a topic they post in. Uncomment this to not subscribe them:
#
# Thredded.auto_follow_when_posting_in_topic = false
#
# By default, a user will be subscribed to the topic they get @-mentioned in.
# Individual users can disable this in the Notification Settings.
# To change the default for all users, simply change the default value of the `follow_topics_on_mention` column
# of the `thredded_user_preferences` and `thredded_user_messageboard_preferences` tables.

# ==> Notifiers
#
# Change how users can choose to be notified, by adding notifiers here, or removing the initializer altogether
#
# default:
# Thredded.notifiers = [Thredded::EmailNotifier.new]
#
# none:
# Push notifications to the mobile app (lib/forum_push_notifier.rb). No emails yet.
require Rails.root.join('lib', 'forum_push_notifier').to_s
Thredded.notifiers = [ForumPushNotifier.new]
#
# add in (must install separate gem (under development) as well):
# Thredded.notifiers = [Thredded::EmailNotifier.new, Thredded::PushoverNotifier.new(ENV['PUSHOVER_APP_ID'])]

module AllowUsersToDeleteOwnTopics
  def destroy?
    super || @topic.user_id == @user.id
  end
end

# Blocking someone (UserBlocking) also covers private messages: people who blocked you can't be
# added to a new conversation by you, and you can't reply in a conversation with someone who
# blocked you. The website hides messages from people you blocked (private_posts/_private_post).
module BlockedUsersCantReplyToPrivateTopics
  def create?
    super && !PrivateMessageBlocks.blocked_in?(@post.postable, @user)
  end
end

module PrivateMessageBlocks
  # Whether anyone else in the conversation has blocked this user
  def self.blocked_in?(private_topic, user)
    return false if user.nil? || user.thredded_anonymous?

    other_ids = private_topic.users.map(&:id) - [user.id]
    UserBlocking.where(user_id: other_ids, blocked_user_id: user.id).exists?
  end

  # The people in a new conversation who have blocked its starter
  def self.blockers_of(user, among:)
    return [] if user.nil?

    blocker_ids = UserBlocking.where(user_id: among.map(&:id), blocked_user_id: user.id).pluck(:user_id)
    among.select { |u| blocker_ids.include?(u.id) }
  end
end

module NoNewPrivateTopicsWithBlockers
  extend ActiveSupport::Concern

  included do
    validate :no_participant_blocked_the_starter, on: :create
  end

  private

  def no_participant_blocked_the_starter
    blockers = PrivateMessageBlocks.blockers_of(user, among: users.to_a - [user])
    return if blockers.empty?

    errors.add(:base, "You can't send a message to #{blockers.map(&:display_name).to_sentence}.")
  end
end

module AllowAdminModeration
  def read?
    super || @user.thredded_admin?
  end
end

# Topics are soft-deleted (acts_as_paranoid), and older data has posts whose
# topic no longer loads. Those posts aren't reachable anywhere on the forum,
# but the moderation lists query posts directly and would 500 on them.
module SkipPostsWithoutTopicsInModeration
  private

  def preload_posts_for_moderation(posts)
    super(posts.where(postable_id: Thredded::Topic.select(:id)))
  end
end

# Thredded's authorize_creating turns a denied create into Thredded::Errors::<Model>CreateDenied,
# but only defines that error for topics, private topics and messageboards. Denied replies looked
# up an error class that doesn't exist and 500ed instead of showing the forbidden page.
module Thredded
  module Errors
    class PostCreateDenied < Thredded::Error
      def message
        'You are not allowed to reply to this topic.'
      end
    end

    class PrivatePostCreateDenied < Thredded::Error
      def message
        'You are not allowed to reply to this conversation.'
      end
    end
  end
end

# Accounts that haven't confirmed their email address can read the forums and reply to private
# conversations they've been added to, but can't start new ones (see User#can_publish?).
module RequireConfirmedEmailToStartPrivateTopics
  def create?
    super && @user.can_publish?
  end
end

# Thredded's PrivateTopicsController#create never checks PrivateTopicPolicy#create?, so the policy
# above alone would only hide the form. Check it before creating, the same way #new does.
module AuthorizePrivateTopicCreation
  def create
    authorize_creating Thredded::PrivateTopicForm.new(user: thredded_current_user).private_topic
    super
  end
end

Rails.application.config.to_prepare do
  Thredded::PrivateTopicPolicy.prepend RequireConfirmedEmailToStartPrivateTopics
  Thredded::PrivateTopicsController.prepend AuthorizePrivateTopicCreation
  Thredded::TopicPolicy.prepend AllowUsersToDeleteOwnTopics
  Thredded::ModerationController.prepend SkipPostsWithoutTopicsInModeration
  Thredded::PrivateTopicPolicy.prepend AllowAdminModeration
  Thredded::PrivatePostPolicy.prepend BlockedUsersCantReplyToPrivateTopics
  Thredded::PrivateTopic.include NoNewPrivateTopicsWithBlockers unless Thredded::PrivateTopic < NoNewPrivateTopicsWithBlockers

  Onebox::Engine::AllowlistedGenericOnebox.allowed_domains << "notebook.ai"
  Onebox::Engine::AllowlistedGenericOnebox.allowed_domains << "papercut-server.herokuapp.com"
end

Rails.application.config.to_prepare do
  Thredded::ApplicationController.module_eval do
    # Same as Thredded's own handler for these, but tells unconfirmed accounts why they can't post
    rescue_from Pundit::NotAuthorizedError,
                Thredded::Errors::TopicCreateDenied,
                Thredded::Errors::PrivateTopicCreateDenied,
                Thredded::Errors::PostCreateDenied,
                Thredded::Errors::PrivatePostCreateDenied do |exception|
      @error   = exception
      @message = if thredded_signed_in? && !thredded_current_user.can_publish?
                   User::CONFIRM_EMAIL_TO_PUBLISH_MESSAGE
                 elsif exception.is_a?(Pundit::NotAuthorizedError)
                   t('thredded.errors.not_authorized')
                 else
                   exception.message
                 end
      render template: 'thredded/error_pages/forbidden', status: :forbidden
    end

    before_action :set_navbar_color
    before_action :set_navbar_actions
    before_action :set_sidenav_expansion

    def set_navbar_color
      if content_type = related_content_type
        @navbar_color = content_type.to_s.constantize.hex_color
      end
    end

    def set_navbar_actions
      return unless user_signed_in?
      content_type = related_content_type
      return if content_type.nil?

      content_type = content_type.to_s.constantize
      @navbar_actions = [
        {
          label: "Your #{view_context.pluralize current_user_page_count(content_type.name), content_type.name.downcase}",
          href: main_app.polymorphic_path(content_type)
        },
        {
          label: "New #{content_type.name.downcase}",
          href: main_app.new_polymorphic_path(content_type)
        }
      ]

      discussions_link = ForumsLinkbuilderService.worldbuilding_url(content_type)
      if discussions_link.present?
        @navbar_actions << {
          label: 'Discussions',
          href: discussions_link,
          class: ForumsLinkbuilderService.is_discussions_page?(request.env['REQUEST_PATH'] || request.fullpath) ? 'active' : nil
        }
      end

      @navbar_actions << {
        label: 'Customize template',
        href: main_app.attribute_customization_path(content_type.name.downcase),
        class: 'right'
      }
    end

    def set_sidenav_expansion
      if related_content_type.present?
        @sidenav_expansion = 'worldbuilding'
      else
        @sidenav_expansion = 'community'
      end
    end

    private

    def related_content_type
      current_path = request.env['REQUEST_PATH'] || request.fullpath
      match = ForumsLinkbuilderService.content_to_url_map.detect { |key, base_url| current_path.start_with?(base_url) }

      if match
        return match[0] # class
      else
        return nil
      end
    end

  end
end

require 'extensions/thredded/topic'
require 'extensions/thredded/post'

Rails.application.config.to_prepare do
  begin
    if ActiveRecord::Base.connection.table_exists?(:thredded_topics)
      Thredded::Topic.include(Extensions::Thredded::Topic)
    end
  rescue ActiveRecord::NoDatabaseError
  end

  begin
    if ActiveRecord::Base.connection.table_exists?(:thredded_posts)
      Thredded::Post.include(Extensions::Thredded::Post)
    end
  rescue ActiveRecord::NoDatabaseError
  end
end
